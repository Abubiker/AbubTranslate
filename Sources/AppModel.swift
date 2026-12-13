import SwiftUI
import Translation

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Status: Equatable {
        case idle
        case working
        /// Языковой пакет ещё не скачан — система тянет его в фоне.
        case preparing
        /// Системный движок не умеет пару — ушли в облачный запасной.
        case workingCloud
        case done
        case failed(String)
        /// Оригинал уже на целевом языке. `suggestion` — что предложить кнопкой.
        case sameLanguage(detected: Locale.Language, suggestion: Locale.Language?)
    }

    var sourceText = ""
    var translatedText = ""
    var status: Status = .idle
    var detectedLanguage: Locale.Language?
    var translationConfig: TranslationSession.Configuration?

    /// Языки, которые реально умеет движок на этой машине.
    /// Пока не загрузились — `fallbackLanguageCodes`.
    var availableLanguageCodes: [String] = AppModel.fallbackLanguageCodes

    /// Коллбеки показа панели и окна настроек — подставляет AppDelegate.
    var showPanel: (() -> Void)?
    var showSettings: (() -> Void)?
    var hidePanel: (() -> Void)?

    /// Картинка в буфере — предпосылка OCR-подсказки. Бейдж на иконке
    /// рисует AppDelegate, логика решения живёт здесь.
    var hasClipboardImage = false {
        didSet { if hasClipboardImage != oldValue { onClipboardImageChanged?(hasClipboardImage) } }
    }
    var onClipboardImageChanged: ((Bool) -> Void)?
    /// Онбординг засчитывается первым успешным выделением, прочитанным
    /// с хоткея — интерактивный шаг «попробуй прямо сейчас».
    var onboardingSelectionOK = false

    var pendingText = ""
    var translationTask: Task<Void, Never>?
    var ocrTask: Task<Void, Never>?
    var preparingWatchdog: Task<Void, Never>?
    var autoTranslateTask: Task<Void, Never>?
    private var sourceRetranslateTask: Task<Void, Never>?
    /// Последний уже переведённый оригинал — чтобы правка текста не гоняла
    /// один и тот же запрос повторно.
    var lastTranslatedSource = ""
    let speech = SpeechManager()
    private let clipboard = ClipboardManager()
    private let selection = SelectionReader()
    let hotKeys = HotKeyManager()

    var isWorking: Bool {
        status == .working || status == .preparing || status == .workingCloud
    }

    /// Последний перевод пришёл из облака, а не с устройства.
    var lastUsedCloud = false
    var lastProviderName: String?
    var lastUsedCache = false
    /// Провал `.appleOnly` именно из-за неподдерживаемой пары — в панели
    /// уместно предложить «MyMemory для этой пары», а не просто констатировать.
    var canOfferFallbackEngine = false
    /// Растёт при смене движка из панели: настройки синхронизируют черновик
    /// по изменению токена (engineMode — computed поверх UserDefaults,
    /// @Observable его не видит).
    var engineDraftSyncToken = 0
    /// Сколько длился последний боевой перевод — чип «OpenAI · 2.1s».
    var lastElapsed: Duration?
    var translateStarted: ContinuousClock.Instant?
    var pendingCacheKey: String?
    var isSpeaking: Bool { speech.isSpeaking }
    var canSpeak: Bool { !translatedText.isEmpty || speech.lastSpokenText != nil }

    private init() {
        KeychainHelper.migrateIfNeeded()
        migrateLegacyTargetLanguage()
        migrateEngineModeIfNeeded()
        targetLanguageCode = Self.loadStoredTargetLanguageCode()
        sourceLanguageCode = Self.loadStoredSourceLanguageCode()
        engineMode = Self.loadStoredEngineMode()
        currentTargetCode = targetLanguageCode
        // Резолвнутый при первом запуске язык надо сразу записать:
        // appLocalizedString читает "appLocale" из UserDefaults напрямую,
        // без записи все не-UI строки (ошибки облака) говорили бы по-английски.
        if UserDefaults.standard.string(forKey: "appLocale") == nil {
            UserDefaults.standard.set(appLocaleRaw, forKey: "appLocale")
        }
        Task { await loadAvailableLanguages() }
    }

    // MARK: - Языковая пара

    /// Список на случай, если LanguageAvailability ещё не ответил.
    static let fallbackLanguageCodes = [
        "ru", "en", "uk", "de", "fr", "es", "it", "pt",
        "zh", "ja", "ko", "ar", "tr", "pl", "nl", "cs",
    ]

    private static func loadStoredTargetLanguageCode() -> String {
        if let stored = UserDefaults.standard.string(forKey: "targetLanguageV2"), !stored.isEmpty {
            return stored
        }
        return systemLanguageCode
    }

    /// Язык перевода. Хранимое @Observable-свойство: смена цели сразу обновляет все View.
    var targetLanguageCode: String = AppModel.loadStoredTargetLanguageCode() {
        didSet {
            guard oldValue != targetLanguageCode else { return }
            UserDefaults.standard.set(targetLanguageCode, forKey: "targetLanguageV2")
        }
    }

    /// Язык macOS, если движок его знает, иначе английский.
    static var systemLanguageCode: String {
        guard let code = Locale.current.language.languageCode?.identifier else { return "en" }
        return fallbackLanguageCodes.contains(code) ? code : "en"
    }

    private static func loadStoredSourceLanguageCode() -> String? {
        let raw = UserDefaults.standard.string(forKey: "sourceLanguage")
        if raw == nil || raw == "auto" || raw?.isEmpty == true { return nil }
        return raw
    }

    /// Язык-источник: nil = авто-определение (NLLanguageRecognizer), иначе фиксированный код.
    /// Хранимое @Observable-свойство: выбор в PanelView/SettingsView синхронизируется автоматически.
    var sourceLanguageCode: String? = AppModel.loadStoredSourceLanguageCode() {
        didSet {
            guard oldValue != sourceLanguageCode else { return }
            if let v = sourceLanguageCode, !v.isEmpty, v != "auto" {
                UserDefaults.standard.set(v, forKey: "sourceLanguage")
            } else {
                UserDefaults.standard.removeObject(forKey: "sourceLanguage")
            }
        }
    }

    /// Вызывается из SettingsView при смене источника — инвалидирует кэш и перезапускает перевод вне сеттера.
    func setSourceLanguageAndRetranslate(_ code: String?) {
        let old = sourceLanguageCode
        sourceLanguageCode = code
        guard old != code else { return }
        lastTranslatedSource = ""
        sourceRetranslateTask?.cancel()
        guard !sourceText.isEmpty else { return }
        sourceRetranslateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            self.translate(text: self.sourceText)
        }
    }

    var sourceLanguage: Locale.Language? {
        guard let code = sourceLanguageCode else { return nil }
        return Locale.Language(identifier: code)
    }

    // Динамический список языков для текущего движка (для меню A/B). Кэшируем сортировку.
    private var cachedTargetCodes: [String]?
    private var cachedTargetEngine: EngineMode?
    private var cachedTargetAppleCodes: [String]?
    private var cachedTargetLocaleId: String?

    func englishDisplayName(for code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    var targetAvailableCodes: [String] {
        let localeId = effectiveLocale.identifier
        if let cached = cachedTargetCodes,
           cachedTargetEngine == engineMode,
           cachedTargetAppleCodes == availableLanguageCodes,
           cachedTargetLocaleId == localeId
        {
            return cached
        }
        let rawCodes = EngineLanguageSupport.codes(for: engineMode, appleAvailable: availableLanguageCodes)
        // скрыть редкие коды без английского имени (alz, bbc и т.д.) — они дают сырой код в списке
        let codes = rawCodes.filter { hasDisplayName($0) }
        var seen = Set<String>()
        // сортировка всегда по en для стабильности, отображение — на языке интерфейса
        let sorted = codes.filter { seen.insert($0).inserted }.sorted { englishDisplayName(for: $0) < englishDisplayName(for: $1) }
        cachedTargetCodes = sorted
        cachedTargetEngine = engineMode
        cachedTargetAppleCodes = availableLanguageCodes
        cachedTargetLocaleId = localeId
        return sorted
    }

    /// Для меню источника: Auto + тот же набор.
    var sourceAvailableCodes: [String] {
        targetAvailableCodes
    }

    // MARK: - Движок перевода

    private static func loadStoredEngineMode() -> EngineMode {
        if let raw = UserDefaults.standard.string(forKey: "translationEngine"),
           let mode = EngineMode.migrated(from: raw)
        {
            return mode
        }
        return .appleOnly
    }

    var engineMode: EngineMode = AppModel.loadStoredEngineMode() {
        didSet {
            guard oldValue != engineMode else { return }
            UserDefaults.standard.set(engineMode.rawValue, forKey: "translationEngine")
        }
    }

    private func migrateEngineModeIfNeeded() {
        // Если ключ уже есть — только legacy миграция
        if let raw = UserDefaults.standard.string(forKey: "translationEngine") {
            if let migrated = EngineMode.migrated(from: raw), migrated.rawValue != raw {
                UserDefaults.standard.set(migrated.rawValue, forKey: "translationEngine")
            }
            return
        }
        // Старого ключа нет — миграция cloudFallback или дефолт
        if UserDefaults.standard.object(forKey: "cloudFallback") != nil {
            let oldCloud = UserDefaults.standard.object(forKey: "cloudFallback") as? Bool ?? true
            let migrated: EngineMode = oldCloud ? .appleMyMemory : .appleOnly
            UserDefaults.standard.set(migrated.rawValue, forKey: "translationEngine")
        } else {
            UserDefaults.standard.set(EngineMode.appleOnly.rawValue, forKey: "translationEngine")
        }
    }

    // MARK: - Облачный запасной переводчик (legacy для MyMemory почты)

    /// Включён по умолчанию: срабатывает только там, где системный движок
    /// бессилен, иначе функция была бы бесполезна без похода в настройки.
    /// Оставлен для миграции, новый код использует engineMode.
    var cloudFallbackEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "cloudFallback") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cloudFallback") }
    }

    /// Необязательная почта — поднимает суточный лимит MyMemory.
    var cloudContactEmail: String {
        get { UserDefaults.standard.string(forKey: "cloudEmail") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "cloudEmail") }
    }

    var cloudProviderName: String {
        lastProviderName ?? CloudTranslator().providerName
    }

    // Провайдеры облака для RU-friendly цепочки
    var azureKey: String? {
        get { KeychainHelper.azureKey }
        set { KeychainHelper.azureKey = newValue }
    }

    /// Не секрет — не в Keychain по необходимости, а для единообразия с ключом.
    var azureRegion: String? {
        get { KeychainHelper.azureRegion }
        set { KeychainHelper.azureRegion = newValue }
    }

    var googleKey: String? {
        get { KeychainHelper.googleKey }
        set { KeychainHelper.googleKey = newValue }
    }

    var deepLKey: String? {
        get { KeychainHelper.deepLKey }
        set { KeychainHelper.deepLKey = newValue }
    }

    var openAIBaseURL: String? {
        get { UserDefaults.standard.string(forKey: "openai_base_url") }
        set { UserDefaults.standard.set(newValue, forKey: "openai_base_url") }
    }

    var openAIModel: String? {
        get { UserDefaults.standard.string(forKey: "openai_model") }
        set { UserDefaults.standard.set(newValue, forKey: "openai_model") }
    }

    var openAIKey: String? {
        get { KeychainHelper.openAIKey }
        set { KeychainHelper.openAIKey = newValue }
    }

    /// Гасить reasoning-токены у family-моделей (DeepSeek/Qwen/o-серия) —
    /// по умолчанию включено: без этого перевод через deepseek-r1-подобные
    /// модели ждёт десятки секунд на размышлениях вслух.
    var openAIDisableThinking: Bool {
        get { UserDefaults.standard.object(forKey: "openai_disable_thinking") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "openai_disable_thinking") }
    }

    var yandexKey: String? {
        get { KeychainHelper.yandexKey }
        set { KeychainHelper.yandexKey = newValue }
    }

    /// Не секрет — каталог Yandex Cloud, обязателен только для ключей
    /// обычного пользователя (ключ сервисного аккаунта не требует).
    var yandexFolderId: String? {
        get { UserDefaults.standard.string(forKey: "yandex_folder_id") }
        set { UserDefaults.standard.set(newValue, forKey: "yandex_folder_id") }
    }

    var libreTranslateBaseURL: String? {
        get { UserDefaults.standard.string(forKey: "libretranslate_base_url") }
        set { UserDefaults.standard.set(newValue, forKey: "libretranslate_base_url") }
    }

    var libreTranslateKey: String? {
        get { KeychainHelper.libreTranslateKey }
        set { KeychainHelper.libreTranslateKey = newValue }
    }

    var targetLanguage: Locale.Language { Locale.Language(identifier: targetLanguageCode) }

    /// Менять местами нечего, пока исходный язык неизвестен.
    var canSwap: Bool {
        sourceLanguageCode != nil || detectedLanguage != nil
    }

    /// Источник ⇄ цель. Если перевод уже есть — меняем местами и текст:
    /// результат становится оригиналом, прежний источник — целью, языки
    /// следуют за текстом. Прежняя версия разворачивала только пару, а текст
    /// оставляла на месте: английский оригинал с навязанным ru-источником
    /// возвращался тем же английским — выглядело как неработающая кнопка.
    /// Если перевода ещё нет — разворот пары с прежними подсказками для
    /// дублей, источник отдаётся авто-детекту.
    func swapLanguages() {
        guard let current = sourceLanguage ?? detectedLanguage,
              let currentCode = current.languageCode?.identifier
        else { return }
        let previousTarget = targetLanguageCode
        if !translatedText.isEmpty {
            sourceText = translatedText
            translatedText = ""
            targetLanguageCode = currentCode
            sourceLanguageCode = previousTarget
        } else {
            let prevLang = Locale.Language(identifier: previousTarget)
            if TranslationDirection.sameLanguage(current, prevLang) {
                if let alt = TranslationDirection.suggestedAlternative(
                    detected: current,
                    preferred: effectiveLocale.language,
                    supported: targetAvailableCodes
                ), let altCode = alt.languageCode?.identifier {
                    targetLanguageCode = altCode
                    sourceLanguageCode = previousTarget
                } else {
                    return
                }
            } else {
                targetLanguageCode = currentCode
                sourceLanguageCode = previousTarget
            }
        }
        lastTranslatedSource = ""
        if !sourceText.isEmpty {
            translate(text: sourceText)
        }
    }

    /// Пара A/B → один целевой язык. Старые ключи не удаляем, просто
    /// перестаём читать: откат на предыдущую сборку останется рабочим.
    private func migrateLegacyTargetLanguage() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "targetLanguageV2") == nil else { return }
        // Язык системы и есть новое поведение по умолчанию, старая пара
        // ничего полезного о желаемой цели не сообщала.
        defaults.set(Self.systemLanguageCode, forKey: "targetLanguageV2")
    }

    private func loadAvailableLanguages() async {
        let languages = await Self.fetchSupportedLanguages()
        var seen = Set<String>()
        let codes = languages
            .compactMap { $0.languageCode?.identifier }
            .filter { seen.insert($0).inserted }
            .sorted { englishDisplayName(for: $0) < englishDisplayName(for: $1) }
        guard !codes.isEmpty else { return }
        availableLanguageCodes = codes
        // Инвалидируем кэш targetAvailableCodes чтобы меню сразу увидело новые языки
        cachedTargetCodes = nil
    }

    /// LanguageAvailability не Sendable — держим его целиком вне main actor.
    private nonisolated static func fetchSupportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    nonisolated static func availabilityStatus(
        from source: Locale.Language,
        to target: Locale.Language
    ) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: source, to: target)
    }

    func displayName(for code: String) -> String {
        if let v = effectiveLocale.localizedString(forLanguageCode: code)?.capitalized, !v.isEmpty { return v }
        if let v = Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized, !v.isEmpty { return v }
        return code
    }

    private func hasDisplayName(_ code: String) -> Bool {
        Locale(identifier: "en").localizedString(forLanguageCode: code) != nil
    }

    // MARK: - Локаль интерфейса (отдельно от пары перевода)

    /// Open-source на все страны — без «Авто» как отдельного режима: при
    /// первом запуске резолвится в конкретный язык один раз
    /// (resolveInitialLanguage), дальше это обычный явный выбор.
    enum InterfaceLanguage: String, CaseIterable {
        case en, ru, es, fr, de, pt, zh, ja, ar, hi

        /// Имя языка на нём самом — не через String(localized:), это имя
        /// собственное, показывается одинаково независимо от текущего
        /// интерфейсного языка (тот же принцип, что уже был у "Русский"/"English").
        var displayName: String {
            switch self {
            case .en: return "English"
            case .ru: return "Русский"
            case .es: return "Español"
            case .fr: return "Français"
            case .de: return "Deutsch"
            case .pt: return "Português"
            case .zh: return "中文"
            case .ja: return "日本語"
            case .ar: return "العربية"
            case .hi: return "हिन्दी"
            }
        }
    }

    /// Языки без собственного перевода в приложении, для которых система
    /// на постсоветском пространстве — откат на русский вместо английского,
    /// ближе этой аудитории. Не ограничение функциональности: весь список
    /// из 10 языков доступен вручную сразу же, это только дефолт первого
    /// запуска.
    private static let cisFallbackCodes: Set<String> = [
        "uk", "be", "kk", "uz", "ky", "tg", "tk", "hy", "az", "ka",
    ]

    private static func resolveInitialLanguage() -> String {
        let preferred = Locale.preferredLanguages
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        if let match = preferred.first(where: { InterfaceLanguage(rawValue: $0) != nil }) {
            return match
        }
        if let first = preferred.first, cisFallbackCodes.contains(first) { return "ru" }
        return "en"
    }

    /// Хранимое, а не вычисляемое: @Observable отслеживает только чтение
    /// хранимых свойств. Раньше это был computed поверх UserDefaults — смена
    /// языка в Settings писала UserDefaults, но SettingsView/PanelView
    /// (оба через .environment(\.locale, model.effectiveLocale), а
    /// effectiveLocale тоже computed сверху appLocaleRaw) не
    /// перерисовывались вообще: интерфейс молча оставался на старом языке,
    /// быстрое переключение туда-сюда выглядело как "не успевает". Тот же
    /// класс бага, что уже чинили для hasAccessibility.
    var appLocaleRaw: String = UserDefaults.standard.string(forKey: "appLocale")
        ?? AppModel.resolveInitialLanguage()
    {
        didSet {
            guard oldValue != appLocaleRaw else { return }
            UserDefaults.standard.set(appLocaleRaw, forKey: "appLocale")
        }
    }

    var effectiveLocale: Locale {
        Locale(identifier: appLocaleRaw)
    }

    var layoutDirection: LayoutDirection {
        Locale.Language(identifier: appLocaleRaw).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    /// Форсированная локализация по appLocaleRaw — нужна для ЛЮБОГО текста
    /// вне тела SwiftUI View (NSMenu, сообщения об ошибках AppModel):
    /// String(localized:) там не видит .environment(\.locale:), берёт
    /// системный язык напрямую, игнорируя выбор пользователя в приложении.
    /// appLocaleRaw всегда конкретный код (нет больше "auto"), поэтому без
    /// опциональной развёртки, в отличие от прежней версии.
    ///
    /// Тонкая обёртка над appLocalizedString(_:_:) (см. ниже, вне класса) —
    /// та же логика, просто с готовым appLocaleRaw вместо чтения
    /// UserDefaults заново. Обе части экрана (эта и enum'ы в
    /// TranslationProvider/CloudTranslator) должны резолвиться одинаково.
    func localizedString(_ key: String, _ args: CVarArg...) -> String {
        localizedStringCore(forLanguageCode: appLocaleRaw, key: key, args: args)
    }

    func languageName(_ language: Locale.Language, locale: Locale? = nil) -> String {
        let loc = locale ?? effectiveLocale
        return loc.localizedString(forIdentifier: language.minimalIdentifier)?.capitalized
            ?? language.minimalIdentifier
    }

    // MARK: - Тема оформления

    /// Раньше было вычисляемым свойством поверх UserDefaults — @Observable
    /// не отслеживает чтения вычисляемых свойств, только хранимых, поэтому
    /// смена темы никогда не помечала зависящие View (например, Panel) как
    /// требующие перерисовки: тема применялась только если view пересчитывал
    /// body по какой-то другой, отслеживаемой причине. Тот же паттерн фикса,
    /// что раньше уже применялся к appLocaleRaw.
    var appearanceMode: String = UserDefaults.standard.string(forKey: "appearanceMode") ?? "system" {
        didSet {
            guard oldValue != appearanceMode else { return }
            UserDefaults.standard.set(appearanceMode, forKey: "appearanceMode")
            applyAppearance()
        }
    }

    func applyAppearance() {
        switch appearanceMode {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }

    /// NSApp.appearance не всегда докатывается до SwiftUI-контента внутри
    /// NSPopover (панель перевода) — попап кеширует appearance на момент
    /// показа и не всегда переоценивает её при смене темы в Settings.
    /// preferredColorScheme на самой SwiftUI-view — прямой и надёжный путь,
    /// в обход этого квирка AppKit.
    ///
    /// Для "system" НЕ отдаём nil: SwiftUI ненадёжно снимает ранее явно
    /// применённый .dark/.light обратно на nil в уже живущей (не заново
    /// создаваемой) иерархии — экран оставался тёмным после переключения
    /// на "Системная". Резолвим "system" в конкретный .light/.dark по
    /// текущему системному состоянию — не переоценивается сама при живой
    /// смене темы ОС без участия пользователя (редкий кейс, чинится любым
    /// повторным открытием панели/настроек).
    var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default:
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        }
    }

    // MARK: - Хоткеи

    func startHotKeys() {
        hotKeys.onKeyDown = { [weak self] slot in
            Task { @MainActor in
                self?.handleHotKey(slot)
            }
        }
        applyHotKey(.translate)
        applyHotKey(.speak)
        applyHotKey(.ocr)
    }

    /// `false` — комбинация занята другим приложением.
    @discardableResult
    func applyHotKey(_ slot: HotKeyManager.Slot) -> Bool {
        let binding = HotkeyBinding.load(slot: slot)
        return hotKeys.register(slot: slot, keyCode: binding.keyCode, modifiers: binding.modifiers)
    }

    nonisolated func handleHotKey(_ slot: HotKeyManager.Slot) {
        switch slot {
        case .translate:
            Task { @MainActor in activateFromHotKey() }
        case .speak:
            Task { @MainActor in speakLastTranslation() }
        case .ocr:
            Task { @MainActor in translateClipboardImage() }
        }
    }

    // MARK: - Действия

    /// Хоткей перевода: сначала пробуем выделение в активном приложении,
    /// иначе откатываемся на буфер обмена.
    ///
    /// Порядок важен: панель показываем ПОСЛЕ чтения выделения. Показ
    /// активирует наше приложение, и синтетический ⌘C ушёл бы в саму панель.
    func activateFromHotKey() {
        Task { @MainActor in
            // Хоткей — точка, в которой пользователь уже мог выдать доступ в
            // System Settings: обновляем флаг здесь, чтобы плашка в настройках
            // не доживала до следующего didBecomeActive.
            refreshAccessibility()
            let selected = await selection.readSelection()
            showPanel?()
            if let selected, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onboardingSelectionOK = true
                translate(text: selected)
            } else {
                translateFromClipboard()
            }
        }
    }

    /// OCR картинки из буфера (меню-пункт, хоткей ⌥⇧S, drop на панель).
    /// Никакой магии без клика пользователя: бейдж только подсказывает.
    func translateClipboardImage() {
        hasClipboardImage = false
        guard let data = ImageOCRManager.imageData(from: .general) else {
            showPanel?()
            sourceText = ""
            translatedText = ""
            status = .failed(localizedString("No image in clipboard — take a screenshot (Shift-Cmd-Control-4) or drop an image on the panel"))
            return
        }
        recognize(data)
    }

    func recognize(_ data: Data) {
        hasClipboardImage = false
        showPanel?()
        translationTask?.cancel()
        ocrTask?.cancel()
        sourceText = ""
        translatedText = ""
        lastProviderName = "OCR"
        lastUsedCloud = false
        status = .working
        ocrTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await ImageOCRManager.recognize(data)
            guard !Task.isCancelled else { return }
            guard let text else {
                self.lastProviderName = nil
                self.status = .failed(self.localizedString("No text found in the image"))
                return
            }
            self.lastProviderName = nil
            self.translate(text: text)
        }
    }

    /// «Заменить на месте»: перевод уходит в буфер, панель закрывается,
    /// ⌘В вставляется в целевое приложение поверх выделения, буфер
    /// возвращается. Отменяется штатным ⌘Z самого приложения.
    func replaceInPlace() {
        guard !translatedText.isEmpty else { return }
        let text = translatedText
        hidePanel?()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            // Неудача вставки (не дождались приложения) — молча остаёмся:
            // перевод уже в буфере, ⌘V руками пользователя всегда работает.
            _ = await selection.replaceClipboardAndPaste(text)
        }
    }

    /// Watch картинок стартует AppDelegate после готовности UI.
    func startClipboardImageWatch() {
        clipboard.watchImages { [weak self] in
            self?.hasClipboardImage = true
        }
    }

    /// Текст в поле оригинала изменили руками или вставили.
    /// Переводим сами, с паузой — иначе запрос уходил бы на каждый символ.
    func sourceTextEdited(_ text: String) {
        sourceText = text
        autoTranslateTask?.cancel()

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // Поле очистили — возвращаемся в исходное состояние, а не в ошибку.
            translationTask?.cancel()
            translatedText = ""
            detectedLanguage = nil
            lastTranslatedSource = ""
            status = .idle
            return
        }
        guard trimmed != lastTranslatedSource else { return }

        autoTranslateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.translate(text: text)
        }
    }

    func translateFromClipboard() {
        translate(text: clipboard.readText() ?? "")
    }

    /// Хранимое, а не вычисляемое: @Observable отслеживает только чтение
    /// хранимых свойств. С вычисляемым `AXIsProcessTrusted()` предупреждение
    /// оставалось на экране после выдачи разрешения — перерисовки не было.
    private(set) var hasAccessibility = SelectionReader.isTrusted

    var needsAccessibilityPermission: Bool { !hasAccessibility }

    func refreshAccessibility() {
        let current = SelectionReader.isTrusted
        if current != hasAccessibility { hasAccessibility = current }
    }

    func requestAccessibilityPermission() {
        SelectionReader.requestTrust()
        // Разрешение выдаётся в другом приложении; возврат фокуса ловим
        // отдельно, но подстрахуемся коротким опросом.
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                refreshAccessibility()
                if hasAccessibility { return }
            }
        }
    }

    /// Перезапуск приложения: после самонастройки/self-update запись
    /// «Универсального доступа» в System Settings остаётся за прежним
    /// cdhash — тумблер включён, живой процесс не доверен, плашка не
    /// гаснет. Лечится только новым запуском текущей сборки.
    /// Паттерн — как `UpdateChecker.scheduleRestart`: `open` срабатывает
    /// уже после termination, запас 2с — на случай медленного закрытия
    /// (иначе `open` попал бы в живой процесс, reopen suppressed → приложение
    /// умерло бы без перезапуска).
    func restartApp() {
        let path = Bundle.main.bundlePath
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let script = #"pid="$1"; app="$2"; i=0; while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.2; i=$((i+1)); done; /usr/bin/open "$app""#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "--", pid, path]
        do {
            try process.run()
        } catch {
            NSLog("AbubTranslate restart error: \(error.localizedDescription)")
            return
        }
        NSApp.terminate(nil)
    }

    func speakLastTranslation() {
        let isCurrent = !translatedText.isEmpty
        let text = isCurrent ? translatedText : (speech.lastSpokenText ?? "")
        guard !text.isEmpty else { return }
        let lang = isCurrent ? currentTargetCode : (speech.lastSpokenLanguageCode ?? currentTargetCode)
        speech.toggleSpeakLast(text: text, languageCode: lang)
    }

    func stopSpeech() {
        speech.stop()
    }

    /// Язык последнего перевода — для озвучки нужным голосом.
    var currentTargetCode = "en"

    /// Флаг фидбека копирования: панель показывает всплывающую ✓ и свой
    /// таймер возврата иконки. Повторный клик перезапускает таймер, а не
    /// оставляет две гонящие задачи.
    var copiedFlash = false
    private var copyFlashTask: Task<Void, Never>?

    func copyResult() {
        guard !translatedText.isEmpty else { return }
        clipboard.writeText(translatedText)
        copyFlashTask?.cancel()
        copiedFlash = true
        copyFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.copiedFlash = false
        }
    }

    /// Полный сброс панели: переоткрытое окно не должно показывать
    /// висящий с прошлого раза перевод.
    func clearAll() {
        translationTask?.cancel()
        ocrTask?.cancel()
        autoTranslateTask?.cancel()
        sourceRetranslateTask?.cancel()
        preparingWatchdog?.cancel()
        speech.stop()
        sourceText = ""
        translatedText = ""
        detectedLanguage = nil
        lastTranslatedSource = ""
        lastUsedCloud = false
        lastProviderName = nil
        lastUsedCache = false
        lastElapsed = nil
        pendingCacheKey = nil
        pendingText = ""
        canOfferFallbackEngine = false
        copiedFlash = false
        status = .idle
    }
}
