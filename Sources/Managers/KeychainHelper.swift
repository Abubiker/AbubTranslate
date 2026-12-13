import Foundation
import Security

/// Простая обёртка над Keychain для хранения API ключей.
/// UserDefaults для секретов не подходит.
enum KeychainHelper {
    private static let service = "com.opensource.abubtranslate.keys"

    #if DEBUG
    private static let testLock = NSLock()
    /// In-memory хранилище для юнит-тестов (в т.ч. на CI без разблокированного Keychain).
    /// Когда не `nil`, save/load/delete работают в памяти вместо Security.framework.
    private nonisolated(unsafe) static var _testStorage: [String: String]?

    static func useInMemoryStorageForTests(_ enabled: Bool) {
        testLock.lock()
        _testStorage = enabled ? [:] : nil
        testLock.unlock()
    }
    #endif

    /// Без kSecUseDataProtectionKeychain — сознательно. Приложение не несёт
    /// entitlements-файла с keychain-access-group, а SecItemAdd с этим
    /// флагом на неподписанном такой группой процессе падает
    /// errSecMissingEntitlement (-34018), проверено вручную. Раньше save()
    /// писал без флага, а load() читал с ним — SecItemAdd тихо успевал,
    /// SecItemCopyMatching в другой связке ничего не находил: Save выглядел
    /// рабочим, токен пропадал молча. Симметрия — по проверенному рабочему
    /// пути, не по формально более новому API.
    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    @discardableResult
    static func save(_ value: String, for key: String) -> OSStatus {
        #if DEBUG
        testLock.lock()
        if _testStorage != nil {
            if value.isEmpty {
                _testStorage?.removeValue(forKey: key)
            } else {
                _testStorage?[key] = value
            }
            testLock.unlock()
            return errSecSuccess
        }
        testLock.unlock()
        #endif
        guard !value.isEmpty else {
            return SecItemDelete(baseQuery(for: key) as CFDictionary)
        }

        let query = baseQuery(for: key)
        let data = Data(value.utf8)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return errSecSuccess
        }
        if updateStatus != errSecItemNotFound {
            NSLog("Keychain update failed \(key): \(updateStatus)")
            return updateStatus
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            NSLog("Keychain save failed \(key): \(addStatus)")
        }
        return addStatus
    }

    static func load(for key: String) -> String? {
        #if DEBUG
        testLock.lock()
        if let storage = _testStorage {
            let value = storage[key]
            testLock.unlock()
            return value
        }
        testLock.unlock()
        #endif
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(for key: String) {
        #if DEBUG
        testLock.lock()
        if _testStorage != nil {
            _testStorage?.removeValue(forKey: key)
            testLock.unlock()
            return
        }
        testLock.unlock()
        #endif
        SecItemDelete(baseQuery(for: key) as CFDictionary)
    }

    // MARK: - Typed keys

    static var azureKey: String? {
        get { load(for: "azure_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "azure_key") }
            else { delete(for: "azure_key") }
        }
    }

    /// Не секрет (просто "westeurope" и т.п.), но хранится тут же для
    /// единообразия — тот же паттерн, что уже был у libre_url.
    static var azureRegion: String? {
        get { load(for: "azure_region") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "azure_region") }
            else { delete(for: "azure_region") }
        }
    }

    static var googleKey: String? {
        get { load(for: "google_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "google_key") }
            else { delete(for: "google_key") }
        }
    }

    static var deepLKey: String? {
        get { load(for: "deepl_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "deepl_key") }
            else { delete(for: "deepl_key") }
        }
    }

    static var openAIKey: String? {
        get { load(for: "openai_api_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "openai_api_key") }
            else { delete(for: "openai_api_key") }
        }
    }

    static var yandexKey: String? {
        get { load(for: "yandex_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "yandex_key") }
            else { delete(for: "yandex_key") }
        }
    }

    static var libreTranslateKey: String? {
        get { load(for: "libre_api_key") }
        set {
            if let v = newValue, !v.isEmpty { save(v, for: "libre_api_key") }
            else { delete(for: "libre_api_key") }
        }
    }

    /// Миграция старых UserDefaults ключей в Keychain (если были).
    static func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "keychain.migrated.v1") else { return }
        defaults.removeObject(forKey: "hfToken")
        // HuggingFace убран из приложения — подчищаем то, что могло
        // остаться в Keychain от предыдущих версий: без провайдера этот
        // ключ мёртвый груз.
        delete(for: "hf_token")
        // Старое имя URL-поля LibreTranslate из первой версии: теперь адрес
        // живёт в UserDefaults "libretranslate_base_url". Ключи yandex_key/
        // libre_api_key больше не чистим — провайдеры вернулись в приложение.
        defaults.removeObject(forKey: "libreTranslateURL")
        delete(for: "libre_url")
        defaults.set(true, forKey: "keychain.migrated.v1")
    }
}
