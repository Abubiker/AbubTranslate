#if DEBUG
import Foundation

extension AppDelegate {
    /// Диагностические self-test флаги запуска — доступны только в DEBUG-сборках,
    /// не попадают в релизный бинарник.
    func runDebugSelfTestsIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--azure-selftest") {
            Task { await runAzureSelfTest() }
        }
        if args.contains("--google-selftest") {
            Task { await runGoogleSelfTest() }
        }
        if args.contains("--deepl-selftest") {
            Task { await runDeepLSelfTest() }
        }
        if args.contains("--update-selftest") {
            Task { await runUpdateSelfTest() }
        }
        if args.contains("--openai-latency") {
            Task { await runOpenAILatencySelfTest() }
        }
        if args.contains("--newproviders-selftest") {
            Task { await runNewProvidersSelfTest() }
        }
    }

    private func selfTestLog(_ line: String) {
        let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/AbubTranslate.log")
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    private func runProviderSelfTest(
        name: String,
        provider: any TranslationProvider,
        mode: EngineMode
    ) async {
        let log = selfTestLog
        log("=== \(name) selftest ===")
        log("isConfigured(): \(provider.isConfigured())")
        guard provider.isConfigured() else {
            log("нет ключа — сохраните его в настройках и повторите")
            return
        }
        let pairs: [(String, String, String)] = [
            ("en", "ru", "Hello, how are you?"),
            ("ru", "en", "Привет, как дела?"),
            ("en", "de", "Good morning"),
        ]
        for (src, tgt, text) in pairs {
            do {
                let result = try await provider.translate(text, from: src, to: tgt)
                log("\(src)->\(tgt): УСПЕХ: \(result)")
            } catch {
                log("\(src)->\(tgt): ОШИБКА: \(error.localizedDescription)")
            }
        }
        let model = AppModel.shared
        let previousEngine = model.engineMode
        let previousTarget = model.targetLanguageCode
        model.engineMode = mode
        model.targetLanguageCode = "ru"
        model.translate(text: "Hello, this is a \(name) chain test")
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if case .done = model.status { break }
            if case .failed = model.status { break }
        }
        log("цепочка \(mode.rawValue): status=\(model.status), lastProvider=\(model.lastProviderName ?? "nil"), lastUsedCloud=\(model.lastUsedCloud), text=\(model.translatedText)")
        model.engineMode = previousEngine
        model.targetLanguageCode = previousTarget
        log("=== конец \(name) selftest ===")
    }

    private func runAzureSelfTest() async {
        await runProviderSelfTest(name: "Azure", provider: AzureTranslatorProvider(), mode: .azureCloud)
    }

    private func runGoogleSelfTest() async {
        await runProviderSelfTest(name: "Google", provider: GoogleTranslateProvider(), mode: .googleCloud)
    }

    private func runDeepLSelfTest() async {
        await runProviderSelfTest(name: "DeepL", provider: DeepLProvider(), mode: .deepLCloud)
    }

    private func runNewProvidersSelfTest() async {
        let log = selfTestLog
        log("=== new providers selftest ===")

        let yandex = YandexTranslateProvider()
        log("yandex isConfigured: \(yandex.isConfigured())")
        do {
            _ = try await yandex.translate("Hello", from: "en", to: "ru")
            log("yandex без ключа неожиданно перевёл")
        } catch {
            log("yandex без ключа: \(error.localizedDescription)")
        }

        let libre = LibreTranslateProvider()
        log("libre isConfigured: \(libre.isConfigured()) base: \(libre.effectiveBaseURL)")
        do {
            _ = try await libre.translate("Hello", from: "en", to: "ru")
            log("libre без ключа: УСПЕХ (публичный инстанс пустил анонима)")
        } catch {
            log("libre без ключа: \(error.localizedDescription)")
        }

        let model = AppModel.shared
        for (mode, name) in [(EngineMode.yandexCloud, "yandexCloud"), (.libreTranslate, "libreTranslate")] {
            let previous = model.engineMode
            model.engineMode = mode
            model.translate(text: "Hello, this is a chain test \(UUID().uuidString.prefix(8))")
            var outcome = "timeout"
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                if case .done = model.status {
                    outcome = "done via \(model.lastProviderName ?? "?") cloud=\(model.lastUsedCloud)"
                    break
                }
                if case .failed(let message) = model.status { outcome = "failed: \(message)"; break }
            }
            log("цепочка \(name): \(outcome)")
            model.engineMode = previous
        }
        log("=== end ===")
    }

    private func runUpdateSelfTest() async {
        let log = selfTestLog
        let checker = UpdateChecker.shared
        log("=== update selftest ===")
        log("current: \(checker.currentVersion)")
        let status = await checker.check()
        log("check: \(status)")
        log("=== end ===")
    }

    private func runOpenAILatencySelfTest() async {
        let log = selfTestLog
        let provider = OpenAICompatibleProvider()
        log("=== openai latency selftest ===")
        guard provider.isConfigured() else {
            log("нет конфигурации — сохраните URL/ключ/модель в настройках")
            return
        }
        log("model: \(provider.model ?? "nil") base: \(provider.baseURL ?? "nil")")
        let ids = await provider.listModelIDs()
        log("models: \(ids.prefix(40).joined(separator: ", "))")
        let small = "The morning meeting was moved to ten o'clock, so please review the quarterly report before that time."
        let r = await provider.probe(text: small, ladder: true)
        let ms = Int(r.elapsed.components.seconds) * 1000 + Int(r.elapsed.components.attoseconds / 1_000_000_000_000_000)
        log("prod small: status=\(r.status) \(ms)ms finish=\(r.finishReason) completion=\(r.completionTokens) reasoning=\(r.reasoningTokens)")
        log("=== end ===")
    }
}
#endif
