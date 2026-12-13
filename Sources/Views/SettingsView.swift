import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("appearanceMode") private var appearanceMode = "system"
    @State private var launchAtLogin = false
    // Движок и ключи облачных движков — единственные поля в этом экране,
    // которые НЕ применяются на лету: смена движка посреди набора ключа
    // гоняла бы перевод по недописанным данным. Черновик живёт здесь
    // и уходит в модель только по нажатию «Сохранить».
    @State private var cloudEmail: String = ""
    @State private var azureKey: String = ""
    @State private var azureRegion: String = ""
    @State private var googleKey: String = ""
    @State private var deepLKey: String = ""
    @State private var openAIBaseURL: String = ""
    @State private var openAIKey: String = ""
    @State private var openAIModel: String = ""
    @State private var openAIDisableThinking = true
    @State private var yandexKey: String = ""
    @State private var yandexFolderId: String = ""
    @State private var libreBaseURL: String = ""
    @State private var libreKey: String = ""
    @State private var engineMode: String = "apple"
    // Снимок последнего сохранённого состояния — сравнение hasCloudDraftChanges
    // идёт против ЭТИХ @State, не против model.*. model.engineMode/
    // cloudContactEmail и т.п. — вычисляемые свойства поверх
    // UserDefaults/Keychain, @Observable их не отслеживает: запись в них не
    // помечает вьюху грязной. Если единственное реальное изменение — почта,
    // а движок остался тем же (String присвоение самому себе SwiftUI не
    // считает изменением), вьюха не перерисовывалась вообще — и полоса
    // «Сохранить» висела вечно, хотя запись в UserDefaults уже прошла.
    @State private var savedEngineMode: String = "apple"
    @State private var savedCloudEmail: String = ""
    @State private var savedAzureKey: String = ""
    @State private var savedAzureRegion: String = ""
    @State private var savedGoogleKey: String = ""
    @State private var savedDeepLKey: String = ""
    @State private var savedOpenAIBaseURL: String = ""
    @State private var savedOpenAIKey: String = ""
    @State private var savedOpenAIModel: String = ""
    @State private var savedOpenAIDisableThinking = true
    @State private var savedYandexKey: String = ""
    @State private var savedYandexFolderId: String = ""
    @State private var savedLibreBaseURL: String = ""
    @State private var savedLibreKey: String = ""
    @State private var sourceLanguage: String = "auto"
    @State private var appLocaleRaw: String = "en"
    @State private var deepLUsageText: String?
    @State private var deepLUsageLoading = false
    @State private var openAICheckText: String?
    @State private var openAICheckLoading = false
    @State private var openAICheckSuccess = false
    @State private var recordingSlot: HotKeyManager.Slot?

    var body: some View {
        ScrollView {
            // Один вертикальный поток, порядок фиксированный: движок решает,
            // какие языки и облачные поля вообще актуальны, поэтому он
            // всегда первый — колонки вразнобой раньше не давали такой
            // гарантии порядка чтения.
            // Зазор между карточками и внешние поля уменьшены — почти
            // слитный блок вместо просторных воздушных промежутков, но
            // разделение всё ещё читается (не 0).
            VStack(alignment: .leading, spacing: DSTokens.sm) {
                pageHeader
                if hasCloudDraftChanges {
                    unsavedCloudBar
                }
                engineCard
                languagesCard
                contextualCard
                shortcutsCard
                systemCard
            }
            .padding(DSTokens.md)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 500, idealWidth: 640, maxWidth: .infinity, minHeight: 600, idealHeight: 740, maxHeight: .infinity)
        .background {
            if #available(macOS 26.0, *) {
                LiquidGlassBackground()
            } else {
                Color(NSColor.windowBackgroundColor)
            }
        }
        .environment(\.locale, model.effectiveLocale)
        .environment(\.layoutDirection, model.layoutDirection)
        .preferredColorScheme(model.preferredColorScheme)
        .onAppear {
            launchAtLogin = model.isLaunchAtLoginEnabled
            resetCloudDraft()
            sourceLanguage = model.sourceLanguageCode ?? "auto"
            appLocaleRaw = model.appLocaleRaw
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let window = note.object as? NSWindow,
               window.identifier?.rawValue == "AbubTranslateSettings" {
                resetCloudDraft()
            }
        }
        .onChange(of: model.sourceLanguageCode) { _, newValue in
            let next = newValue ?? "auto"
            if sourceLanguage != next { sourceLanguage = next }
        }
        .onChange(of: sourceLanguage) { _, newValue in
            model.setSourceLanguageAndRetranslate(newValue == "auto" ? nil : newValue)
        }
        // Кнопка панели сменила движок мимо «Сохранить»: подтягиваем
        // только черновик движка, несохранённые ключи не трогаем.
        // engineMode — computed над UserDefaults, @Observable его не видит,
        // поэтому сигнал — отдельный хранимый токен.
        .onChange(of: model.engineDraftSyncToken) { _, _ in
            engineMode = model.engineMode.rawValue
            savedEngineMode = engineMode
        }
    }

    /// Черновик движка/токена/почты не сохранён при закрытии окна — тихо
    /// пропадает, ровно как в любой форме за кнопкой «Сохранить». Ничего
    /// не коммитим за пользователя молча.
    private func resetCloudDraft() {
        engineMode = model.engineMode.rawValue
        cloudEmail = model.cloudContactEmail
        azureKey = model.azureKey ?? ""
        azureRegion = model.azureRegion ?? ""
        googleKey = model.googleKey ?? ""
        deepLKey = model.deepLKey ?? ""
        openAIBaseURL = model.openAIBaseURL ?? ""
        openAIKey = model.openAIKey ?? ""
        openAIModel = model.openAIModel ?? ""
        openAIDisableThinking = model.openAIDisableThinking
        yandexKey = model.yandexKey ?? ""
        yandexFolderId = model.yandexFolderId ?? ""
        libreBaseURL = model.libreTranslateBaseURL ?? ""
        libreKey = model.libreTranslateKey ?? ""
        savedEngineMode = engineMode
        savedCloudEmail = cloudEmail
        savedAzureKey = azureKey
        savedAzureRegion = azureRegion
        savedGoogleKey = googleKey
        savedDeepLKey = deepLKey
        savedOpenAIBaseURL = openAIBaseURL
        savedOpenAIKey = openAIKey
        savedOpenAIModel = openAIModel
        savedOpenAIDisableThinking = openAIDisableThinking
        savedYandexKey = yandexKey
        savedYandexFolderId = yandexFolderId
        savedLibreBaseURL = libreBaseURL
        savedLibreKey = libreKey
    }

    private var hasCloudDraftChanges: Bool {
        engineMode != savedEngineMode
            || cloudEmail != savedCloudEmail
            || azureKey != savedAzureKey
            || azureRegion != savedAzureRegion
            || googleKey != savedGoogleKey
            || deepLKey != savedDeepLKey
            || openAIBaseURL != savedOpenAIBaseURL
            || openAIKey != savedOpenAIKey
            || openAIModel != savedOpenAIModel
            || openAIDisableThinking != savedOpenAIDisableThinking
            || yandexKey != savedYandexKey
            || yandexFolderId != savedYandexFolderId
            || libreBaseURL != savedLibreBaseURL
            || libreKey != savedLibreKey
    }

    private func saveCloudDraft() {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        cloudEmail = trim(cloudEmail)
        azureKey = trim(azureKey)
        azureRegion = trim(azureRegion)
        googleKey = trim(googleKey)
        deepLKey = trim(deepLKey)
        openAIBaseURL = trim(openAIBaseURL)
        openAIKey = trim(openAIKey)
        openAIModel = trim(openAIModel)
        yandexKey = trim(yandexKey)
        yandexFolderId = trim(yandexFolderId)
        libreBaseURL = trim(libreBaseURL)
        libreKey = trim(libreKey)

        if let mode = EngineMode(rawValue: engineMode) ?? EngineMode.migrated(from: engineMode) {
            model.engineMode = mode
            engineMode = mode.rawValue
        }
        model.cloudContactEmail = cloudEmail
        model.azureKey = azureKey
        model.azureRegion = azureRegion
        model.googleKey = googleKey
        model.deepLKey = deepLKey
        model.openAIBaseURL = openAIBaseURL
        model.openAIKey = openAIKey
        model.openAIModel = openAIModel
        model.openAIDisableThinking = openAIDisableThinking
        model.yandexKey = yandexKey
        model.yandexFolderId = yandexFolderId
        model.libreTranslateBaseURL = libreBaseURL
        model.libreTranslateKey = libreKey
        savedEngineMode = engineMode
        savedCloudEmail = cloudEmail
        savedAzureKey = azureKey
        savedAzureRegion = azureRegion
        savedGoogleKey = googleKey
        savedDeepLKey = deepLKey
        savedOpenAIBaseURL = openAIBaseURL
        savedOpenAIKey = openAIKey
        savedOpenAIModel = openAIModel
        savedOpenAIDisableThinking = openAIDisableThinking
        savedYandexKey = yandexKey
        savedYandexFolderId = yandexFolderId
        savedLibreBaseURL = libreBaseURL
        savedLibreKey = libreKey
        deepLUsageText = nil
        openAICheckText = nil
    }

    private func checkDeepLUsage() async {
        deepLUsageLoading = true
        defer { deepLUsageLoading = false }
        do {
            let (count, limit) = try await DeepLProvider().checkUsage()
            deepLUsageText = model.localizedString("Used %lld of %lld characters.", count, limit)
        } catch {
            deepLUsageText = error.localizedDescription
        }
    }

    private func checkOpenAIConnection() async {
        openAICheckLoading = true
        defer { openAICheckLoading = false }
        do {
            let (_, _, elapsed) = try await OpenAICompatibleProvider().checkConnection()
            // Тайминг — не украшение: «долго отвечает» без него неотличимо от
            // «вообще не работает», а эффект выключения reasoning виден числами.
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) * 1e-18
            openAICheckText = String(format: "200, %.1f s", seconds)
            openAICheckSuccess = true
        } catch {
            // показать код + текст ошибки
            openAICheckText = error.localizedDescription
            openAICheckSuccess = false
        }
    }

    // MARK: - Page header — отвечает "what is active"

    private var pageHeader: some View {
        Text("Settings")
            .pageTitleStyle()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, DSTokens.sm)
    }

    // MARK: - Unsaved cloud draft

    /// Появляется только когда в движке/токене/почте есть несохранённое —
    /// эти три поля единственные, где пользователь явно попросил Save
    /// вместо применения на лету: смена движка посреди набора токена
    /// не должна перезапускать перевод по недописанному ключу.
    private var unsavedCloudBar: some View {
        HStack(spacing: DSTokens.md) {
            Label("Unsaved changes", systemImage: "circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.orange)
                .labelStyle(.titleAndIcon)
                .imageScale(.small)

            Spacer(minLength: 0)

            Button("Discard") { resetCloudDraft() }
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button("Save") { saveCloudDraft() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, DSTokens.md)
        .padding(.vertical, DSTokens.sm)
        .background(
            RoundedRectangle(cornerRadius: DSTokens.radiusControl)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DSTokens.radiusControl)
                .stroke(Color.orange.opacity(0.18), lineWidth: 0.5)
        )
    }

    /// Что реально перевело последний раз — раньше жило в отдельной сводной
    /// плашке над карточками, теперь одна строка внутри engineCard: та же
    /// правда (движок мог тихо откатиться на MyMemory), без дублирующего
    /// блока сверху.
    private func engineActivitySubtitle(engine: EngineMode) -> LocalizedStringKey {
        guard let lastName = model.lastProviderName, model.lastUsedCloud else {
            return "\(model.targetAvailableCodes.count) languages"
        }
        let primaryName = engine.primaryProviderName
        if let primaryName, primaryName == lastName {
            return "Active: \(lastName)"
        }
        // Совпадает с основным именем режима — значит реально сработал он,
        // иначе это откат на запасной провайдер внутри той же цепочки.
        return "Fallback: \(lastName)"
    }

    @ViewBuilder
    private var contextualCard: some View {
        if engineMode == EngineMode.appleMyMemory.rawValue {
            myMemoryCard
        } else if engineMode == EngineMode.azureCloud.rawValue {
            azureCard
        } else if engineMode == EngineMode.googleCloud.rawValue {
            googleCard
        } else if engineMode == EngineMode.deepLCloud.rawValue {
            deepLCard
        } else if engineMode == EngineMode.openAICompatible.rawValue {
            openAICard
        } else if engineMode == EngineMode.yandexCloud.rawValue {
            yandexCard
        } else if engineMode == EngineMode.libreTranslate.rawValue {
            libreCard
        }
    }

    // MARK: - Cards

    private var languagesCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Languages", title: nil, icon: "globe", description: "Source is detected automatically unless fixed.")

            Grid(alignment: .leading, horizontalSpacing: DSTokens.md, verticalSpacing: DSTokens.xs) {
                GridRow {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Source language").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        Picker("", selection: $sourceLanguage) {
                            Text("Auto-detect").tag("auto")
                            ForEach(sourceOptions, id: \.self) { code in
                                Text(model.displayName(for: code)).tag(code)
                            }
                        }
                        .labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Translate into").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        Picker("", selection: targetBinding) {
                            ForEach(targetOptions(for: model.targetLanguageCode), id: \.self) { code in
                                Text(model.displayName(for: code)).tag(code)
                            }
                        }
                        .labelsHidden()
                    }
                }
            }

            Divider().opacity(0.5)
            let count = model.targetAvailableCodes.count
            Text("\(count) languages available in the current engine.")
                .footnoteMuted()
        }
        .settingsCardSurface()
    }

    private var engineCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Engine", title: nil, icon: "cpu", description: nil)

            // Черновик: contextualCard ниже следует за ним сразу (чтобы можно
            // было настроить поля нового режима до сохранения), а вот сам
            // model.engineMode меняется только в saveCloudDraft().
            Picker("Engine", selection: $engineMode) {
                ForEach(EngineMode.pickerCases, id: \.rawValue) { mode in
                    Text(model.localizedString(mode.displayNameKey)).tag(mode.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)

            // mode.description уже даёт одну сухую строку — второй, более
            // длинный пересказ того же самого был чистым дублированием
            // (и вдобавок устарел: там всё ещё говорилось, что HuggingFace
            // работает без ключа).
            if let mode = EngineMode(rawValue: engineMode) ?? EngineMode.migrated(from: engineMode) {
                Text(model.localizedString(mode.descriptionKey))
                    .footnoteMuted()
            }

            // Реально применённый движок (model.engineMode), не черновик из
            // Picker'а выше: показывает, что сработало в последний раз —
            // облачный движок без ключа падает и цепочка тихо уходит в
            // MyMemory, эта строка не даёт этому остаться незамеченным.
            Text(engineActivitySubtitle(engine: model.engineMode))
                .font(.system(size: DSTokens.metaSize, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .settingsCardSurface()
    }

    private var myMemoryCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "MyMemory", icon: "envelope", description: nil)
            TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            Text("No key needed. 5k characters/day, 50k with any email — no signup.")
                .footnoteMuted()
        }
        .settingsCardSurface()
    }

    private func providerLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
    }

    /// Консоль, где провайдер выдаёт ключ. Подписью служит сам адрес: его не
    /// переводят, поэтому ссылка не тянет за собой ключ в десять .lproj.
    @ViewBuilder
    private func keySource(_ host: String, _ urlString: String) -> some View {
        if let url = URL(string: urlString) {
            Link(host, destination: url)
                .font(.system(size: 11))
        }
    }

    private var azureCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "Azure Translator", icon: "cloud", description: nil)

            SecureField("Azure key", text: $azureKey, prompt: Text("subscription key"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            TextField("Azure region", text: $azureRegion, prompt: Text("e.g. westeurope — optional for global resources"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            keySource("portal.azure.com", "https://portal.azure.com")

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if Azure has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var googleCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "Google Translate", icon: "cloud", description: nil)

            SecureField("Google key", text: $googleKey, prompt: Text("API key"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            keySource("console.cloud.google.com", "https://console.cloud.google.com/apis/credentials")

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if Google has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var deepLCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "DeepL", icon: "cloud", description: nil)

            SecureField("DeepL key", text: $deepLKey, prompt: Text("API key"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            keySource("developers.deepl.com", "https://developers.deepl.com")

            HStack(spacing: DSTokens.sm) {
                Button {
                    Task { await checkDeepLUsage() }
                } label: {
                    if deepLUsageLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check usage")
                    }
                }
                .disabled(deepLUsageLoading || savedDeepLKey.isEmpty || hasCloudDraftChanges)
                if let deepLUsageText {
                    Text(deepLUsageText).footnoteMuted()
                }
            }
            // Проверяет СОХРАНЁННЫЙ ключ (Keychain через DeepLProvider), не
            // черновик в поле выше — как и перевод, использует только то,
            // что реально прошло через «Сохранить».
            if savedDeepLKey.isEmpty {
                Text("Save a key first to check usage.")
                    .footnoteMuted()
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if DeepL has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var openAICard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "OpenAI-compatible", icon: "cloud", description: nil)

            TextField("Base URL", text: $openAIBaseURL, prompt: Text("https://api.openai.com/v1"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textContentType(.URL)

            SecureField("API key", text: $openAIKey, prompt: Text("sk-..."))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))

            TextField("Model", text: $openAIModel, prompt: Text("gpt-4o-mini"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .autocorrectionDisabled()

            Toggle("Disable model thinking", isOn: $openAIDisableThinking)
                .font(.system(size: 13))
            Text("Turns off reasoning tokens on DeepSeek/Qwen/o-series models — the main cause of slow translations. Strict servers that reject the extra fields get an automatic retry without them.")
                .footnoteMuted()

            HStack(spacing: DSTokens.sm) {
                Button {
                    Task { await checkOpenAIConnection() }
                } label: {
                    if openAICheckLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(openAICheckLoading || hasCloudDraftChanges || !OpenAICompatibleProvider().isConfigured())
                if let openAICheckText {
                    Text(openAICheckText)
                        .font(.system(size: 12))
                        .foregroundStyle(openAICheckSuccess ? .green : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                }
            }
            if savedOpenAIBaseURL.isEmpty || savedOpenAIKey.isEmpty || savedOpenAIModel.isEmpty {
                Text("Save base URL, key and model first to check connection.")
                    .footnoteMuted()
            } else {
                Text("Test sends Hello en→ru with fixed prompt. Success is 200.")
                    .footnoteMuted()
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if OpenAI has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var yandexCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "Yandex Cloud Translate", icon: "cloud", description: nil)

            SecureField("Yandex key", text: $yandexKey, prompt: Text("service account API key"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            keySource("console.yandex.cloud", "https://console.yandex.cloud")
            TextField("Folder ID", text: $yandexFolderId, prompt: Text("optional for service-account keys"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textContentType(nil)

            Text("Yandex Cloud, billed per character — a card must be linked. API key with the translate scope from the IAM console.")
                .footnoteMuted()

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if Yandex has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var libreCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Cloud", title: "LibreTranslate", icon: "cloud", description: nil)

            TextField("Server URL", text: $libreBaseURL, prompt: Text("https://libretranslate.com"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textContentType(.URL)
            SecureField("API key", text: $libreKey, prompt: Text("optional on self-hosted"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))

            Text("Empty URL means the public instance (key required). Your own instance needs no key unless started with --api-keys.")
                .footnoteMuted()

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                providerLabel("MyMemory — fallback")
                TextField("Email", text: $cloudEmail, prompt: Text("optional"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text("Automatic fallback if LibreTranslate has no key or fails.")
                    .footnoteMuted()
            }
        }
        .settingsCardSurface()
    }

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "Shortcuts", title: nil, icon: "keyboard", description: nil)

            VStack(alignment: .leading, spacing: DSTokens.xs) {
                HotkeyRecorder(title: "Translate:", slot: .translate, activeRecordingSlot: $recordingSlot) { _ in
                    model.applyHotKey(.translate)
                }
                HotkeyRecorder(title: "Speak translation:", slot: .speak, activeRecordingSlot: $recordingSlot) { _ in
                    model.applyHotKey(.speak)
                }
                HotkeyRecorder(title: "Translate screenshot:", slot: .ocr, activeRecordingSlot: $recordingSlot) { _ in
                    model.applyHotKey(.ocr)
                }
            }

            if model.needsAccessibilityPermission {
                accessibilityNotice
            }
        }
        .settingsCardSurface()
        // Пока плашка видима — опрашиваем доверие раз в секунду.
        // Разового didBecomeActive мало: TCC распространяет выдачу
        // асинхронно, и возврат из System Settings за пару секунд
        // читал ещё старый ответ — плашка висела до следующего фокуса.
        // Отмена задачи идёт автоматически: при выдаче id меняется.
        .task(id: model.needsAccessibilityPermission) {
            while !Task.isCancelled, model.needsAccessibilityPermission {
                // Опрос только когда приложение активно: вернул фокус из
                // System Settings — получил свежий ответ; уснул в фоне —
                // не долбит trustd каждую секунду.
                if NSApp.isActive { model.refreshAccessibility() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Строчный список в стиле System Settings.app: подпись слева, control
    /// справа, тонкий разделитель между пунктами — вместо прежней плотной
    /// карточки с сегментированными контролами вперемешку.
    private var systemCard: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            cardHeader(overline: "System", title: nil, icon: "paintbrush", description: nil)

            VStack(spacing: 0) {
                settingsRow(label: "Theme") {
                    Picker("Theme", selection: $appearanceMode) {
                        Text("Automatic").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: appearanceMode) { _, newValue in
                        // Через model.appearanceMode (не model.applyAppearance()
                        // напрямую) — иначе запись останется незамеченной для
                        // @Observable, и preferredColorScheme в Panel не обновится.
                        model.appearanceMode = newValue
                    }
                }
                Divider().opacity(0.5)
                settingsRow(label: "Interface language") {
                    Picker("Interface language", selection: $appLocaleRaw) {
                        ForEach(AppModel.InterfaceLanguage.allCases, id: \.rawValue) { lang in
                            Text(lang.displayName).tag(lang.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .onChange(of: appLocaleRaw) { _, newValue in
                        model.appLocaleRaw = newValue
                        if let win = NSApp.windows.first(where: { $0.identifier?.rawValue == "AbubTranslateSettings" }) {
                            win.title = model.localizedString("AbubTranslate Settings")
                        }
                    }
                }
                Divider().opacity(0.5)
                settingsRow(label: "Launch at login") {
                    Toggle("Launch at login", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(.accentColor)
                        .onChange(of: launchAtLogin) { _, newValue in
                            model.setLaunchAtLogin(newValue)
                        }
                }
                Divider().opacity(0.5)
                settingsRow(label: "Updates") {
                    HStack(spacing: DSTokens.sm) {
                        updateStatusLabel
                        updateActionButton
                    }
                }
                // Итог проверки живёт секунду-две в статусе и потом
                // исчезает — дата последней проверки остаётся якорем,
                // что автопинг вообще работает.
                Text(model.localizedString("Current version: %@", UpdateChecker.shared.currentVersion)
                     + (UpdateChecker.shared.lastCheckDate.map {
                         " · " + model.localizedString("Last checked: %@", $0.formatted(date: .abbreviated, time: .omitted))
                     } ?? ""))
                    .footnoteMuted()
                if case .failed(let message) = UpdateChecker.shared.status {
                    Text(message)
                        .font(.system(size: DSTokens.metaSize))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .settingsCardSurface()
    }

    /// Один пункт строчного списка: подпись слева, control справа выровнен
    /// по правому краю — тот же паттерн, что в системных Настройках macOS.
    private func settingsRow<Content: View>(
        label: LocalizedStringKey,
        @ViewBuilder control: () -> Content
    ) -> some View {
        HStack {
            Text(label)
                .font(.system(size: DSTokens.labelSize, weight: .regular))
            Spacer(minLength: DSTokens.lg)
            control()
        }
        .padding(.vertical, DSTokens.xs)
    }

    // MARK: - Updates row

    @ViewBuilder
    private var updateStatusLabel: some View {
        switch UpdateChecker.shared.status {
        case .checking:
            HStack(spacing: DSTokens.xs) {
                ProgressView().controlSize(.small)
                Text("Checking…")
                    .font(.system(size: DSTokens.metaSize))
                    .foregroundStyle(.secondary)
            }
        case .downloading:
            // Детерминированная полоса: dmg весит ~1 МБ и при спиннере
            // процесс выглядит как «ничего не происходит».
            HStack(spacing: DSTokens.sm) {
                ProgressView(value: UpdateChecker.shared.downloadProgress)
                    .frame(width: 64)
                Text(verbatim: model.localizedString("Downloading…")
                     + " \(Int((UpdateChecker.shared.downloadProgress * 100).rounded(.down)))%")
                    .font(.system(size: DSTokens.metaSize))
                    .foregroundStyle(.secondary)
            }
        case .installing:
            HStack(spacing: DSTokens.xs) {
                ProgressView().controlSize(.small)
                Text("Installing…")
                    .font(.system(size: DSTokens.metaSize))
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Text("Up to date")
                .font(.system(size: DSTokens.metaSize))
                .foregroundStyle(.secondary)
        case .available(let version):
            Text(verbatim: model.localizedString("Update available (%@)…", version))
                .font(.system(size: DSTokens.metaSize, weight: .medium))
                .foregroundStyle(.primary)
        case .failed, .idle:
            EmptyView()
        }
    }

    private var updateIsBusy: Bool {
        switch UpdateChecker.shared.status {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateActionButton: some View {
        let checker = UpdateChecker.shared
        if case .available = checker.status {
            Button("Download & Install") {
                Task { await checker.downloadAndInstall() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Button("Check for Updates…") {
                Task { _ = await checker.check() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(updateIsBusy)
        }
    }

    // MARK: - Helpers

    /// LocalizedStringKey, а не String: Text(String) выводится дословно и
    /// мимо локализации — из-за этого шапки карточек оставались английскими.
    ///
    /// title опционален: у части карточек (движок/языки/хоткеи/система)
    /// он почти дословно повторял overline — чистый дубль, убран. Там, где
    /// title называет что-то конкретное (провайдер облака — DeepL/Azure/
    /// Google/MyMemory), передаём его как раньше.
    private func cardHeader(
        overline: LocalizedStringKey,
        title: LocalizedStringKey?,
        icon: String,
        description: LocalizedStringKey?
    ) -> some View {
        VStack(alignment: .leading, spacing: DSTokens.xs) {
            HStack(spacing: DSTokens.sm) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(overline)
                    .overlineStyle()
            }
            if let title {
                Text(title)
                    .sectionTitleStyle()
            }
            if let description {
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceOptions: [String] {
        var codes = model.sourceAvailableCodes
        if let src = model.sourceLanguageCode, !codes.contains(src) {
            codes.append(src)
        }
        return codes.sorted {
            model.displayName(for: $0).localizedStandardCompare(model.displayName(for: $1)) == .orderedAscending
        }
    }

    private func targetOptions(for current: String) -> [String] {
        var codes = model.targetAvailableCodes
        if !codes.contains(current) {
            codes.append(current)
        }
        return codes.sorted {
            model.displayName(for: $0).localizedStandardCompare(model.displayName(for: $1)) == .orderedAscending
        }
    }

    private var accessibilityNotice: some View {
        VStack(alignment: .leading, spacing: DSTokens.sm) {
            Label(
                model.localizedString("Translating the selection needs Accessibility access"),
                systemImage: "hand.raised.fill"
            )
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)

            Button("Open System Settings…") {
                model.requestAccessibilityPermission()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            // Тумблер включён, а предупреждение не гаснет — запись TCC
            // осталась за прежней сборкой (пересборка/self-update меняют
            // cdhash). Живому процессу помогает только перезапуск.
            HStack(alignment: .firstTextBaseline, spacing: DSTokens.xs) {
                Text("Already granted but still showing? The entry points to an older build — restart the app.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Restart App") {
                    model.restartApp()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(DSTokens.md)
        .background(
            RoundedRectangle(cornerRadius: DSTokens.radiusControl)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DSTokens.radiusControl)
                .stroke(Color.orange.opacity(0.18), lineWidth: 0.5)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var targetBinding: Binding<String> {
        Binding(
            get: { model.targetLanguageCode },
            set: { model.retarget(to: Locale.Language(identifier: $0)) }
        )
    }

    private func languageBinding(_ keyPath: ReferenceWritableKeyPath<AppModel, String>) -> Binding<String> {
        Binding(
            get: { model[keyPath: keyPath] },
            set: { model[keyPath: keyPath] = $0 }
        )
    }
}
