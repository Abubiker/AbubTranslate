import SwiftUI
import Translation

@MainActor
extension AppModel {
    // MARK: - Перевод

    private var cacheConfigFingerprint: String {
        switch engineMode {
        case .openAICompatible:
            return "\(openAIBaseURL ?? "")|\(openAIModel ?? "")|\(openAIDisableThinking)"
        case .libreTranslate:
            return libreTranslateBaseURL ?? ""
        case .azureCloud:
            return azureRegion ?? ""
        default:
            return ""
        }
    }

    func translate(text rawText: String) {
        translationTask?.cancel()
        ocrTask?.cancel()
        autoTranslateTask?.cancel()
        // Вотчер языкового пакета принадлежит прошлому переводу: если тот
        // кончился ошибкой, вотчер оставался жив и при доустановке пакета
        // сам дёргал translate(), затирая экран переводом, которого никто
        // не просил. Ниже tryAppleTranslation заведёт новый, если нужно.
        preparingWatchdog?.cancel()

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            sourceText = ""
            translatedText = ""
            status = .failed(localizedString("Nothing to translate"))
            return
        }
        if sourceText != text { sourceText = text }

        // Кэш — до всего остального: повторное выделение того же текста
        // не должно ни определять язык, ни трогать движок, ни жрать квоту.
        let cacheKey = TranslationCache.key(
            engine: engineMode,
            source: sourceLanguageCode ?? "auto",
            target: targetLanguageCode,
            config: cacheConfigFingerprint,
            text: text
        )
        if let cached = TranslationCache.load(cacheKey) {
            // Озвучку прошлого перевода глушим и здесь, а не только на живом
            // пути ниже: иначе старое аудио доигрывает поверх нового текста,
            // а isSpeaking остаётся true — хоткей озвучки гасит старое вместо
            // чтения нового.
            speech.stop()
            // Оба поля принадлежат прошлому, ещё не завершённому переводу.
            // SwiftUI-овский .translationTask живёт отдельно от translationTask
            // и отменой выше не снимается: он мог быть уже запланирован и
            // добраться до finishTranslation уже после этого return. Тогда
            // takePendingText() отдал бы ему прошлый текст, а результат осел
            // бы в кэше под ключом текущего — на 90 дней TTL.
            pendingCacheKey = nil
            pendingText = ""
            lastTranslatedSource = text
            translatedText = cached
            detectedLanguage = LanguageDetector.detect(text)
            // Язык голоса ставится и на кэш-хите: живые пути перевода пишут
            // его сами, а этот return проходит мимо них — после смены цели
            // кэшированный перевод читался голосом предыдущего языка.
            // Выражение — буквально как в tryAppleTranslation: у кода со
            // скриптом ("zh-Hans") голос ищется по "zh", и расходиться с
            // живым путём в этом месте нельзя.
            currentTargetCode = targetLanguage.languageCode?.identifier ?? targetLanguageCode
            status = .done
            lastUsedCloud = false
            lastUsedCache = true
            canOfferFallbackEngine = false
            lastProviderName = nil
            lastElapsed = nil
            return
        }
        lastUsedCache = false
        canOfferFallbackEngine = false
        translateStarted = .now

        lastTranslatedSource = text
        translatedText = ""
        lastUsedCloud = false
        lastProviderName = nil
        speech.stop()

        // Источник: либо фиксированный из настроек, либо авто-детект
        let detected: Locale.Language
        if let override = sourceLanguage {
            detected = override
        } else if let auto = LanguageDetector.detect(text) {
            detected = auto
        } else {
            status = .failed(localizedString("Could not detect the source language"))
            return
        }
        detectedLanguage = detected

        // Переводить текст в его же язык бессмысленно. Молча подменять цель
        // не станем — предложим альтернативу кнопкой, решает пользователь.
        if TranslationDirection.sameLanguage(detected, targetLanguage) {
            let suggestion = TranslationDirection.suggestedAlternative(
                detected: detected,
                preferred: effectiveLocale.language,
                supported: targetAvailableCodes
            )
            status = .sameLanguage(detected: detected, suggestion: suggestion)
            return
        }

        status = .working
        // Оба «pending» ставятся вместе и только здесь — там, где перевод
        // действительно начинается. Ключ раньше присваивался до проверки
        // кэша, и промежуточный кэш-хит успевал подменить его чужим.
        pendingText = text
        pendingCacheKey = cacheKey

        // Цель ровно одна; движковые ветки ниже по-прежнему принимают список.
        let candidates = [targetLanguage]

        translationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch self.engineMode {
            case .appleOnly:
                // Только Apple, без сети
                if await self.tryAppleTranslation(detected: detected, candidates: candidates) { return }
                guard !Task.isCancelled else { return }
                self.canOfferFallbackEngine = true
                self.status = .failed(self.unsupportedMessage(for: detected))

            case .appleMyMemory:
                // Apple → MyMemory
                if await self.tryAppleTranslation(detected: detected, candidates: candidates) { return }
                guard !Task.isCancelled else { return }
                await self.translateViaMyMemoryOnly(text: text, detected: detected, candidates: candidates)

            case .azureCloud:
                // Облачные модели: Azure Translator (требует ключ) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .azureCloud, text: text, detected: detected, candidates: candidates)

            case .googleCloud:
                // Облачные модели: Google Translate (требует ключ) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .googleCloud, text: text, detected: detected, candidates: candidates)

            case .deepLCloud:
                // Облачные модели: DeepL (требует ключ) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .deepLCloud, text: text, detected: detected, candidates: candidates)

            case .openAICompatible:
                // OpenAI-совместимый LLM (требует baseURL+key+model) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .openAICompatible, text: text, detected: detected, candidates: candidates)

            case .yandexCloud:
                // Облачные модели: Yandex Cloud Translate (требует ключ) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .yandexCloud, text: text, detected: detected, candidates: candidates)

            case .libreTranslate:
                // Облачные модели: LibreTranslate-инстанс (URL, ключ опц.) → MyMemory, без Apple
                await self.translateViaCloudChain(mode: .libreTranslate, text: text, detected: detected, candidates: candidates)
            }
        }
    }

    /// Кнопка из подсказки «текст уже на целевом языке».
    func retarget(to language: Locale.Language) {
        guard let code = language.languageCode?.identifier else { return }
        targetLanguageCode = code
        lastTranslatedSource = ""
        guard !sourceText.isEmpty else { return }
        translate(text: sourceText)
    }

    /// Пробует Apple Translation для кандидатов. true = запущен session.
    private func tryAppleTranslation(detected: Locale.Language, candidates: [Locale.Language]) async -> Bool {
        for target in candidates {
            let availability = await Self.availabilityStatus(from: detected, to: target)
            guard !Task.isCancelled else { return true }
            switch availability {
            case .installed, .supported:
                if availability == .supported {
                    self.status = .preparing
                    // «Supported» = пакет не скачан. Системный алерт «Загрузить»
                    // закрывается по нажатию, докачка идёт в фоне, а наша
                    // сессия падает недоступной — без вотчера панель так и
                    // висела бы в ошибке до следующей смены пары.
                    self.watchLanguageInstall(source: detected, target: target)
                }
                self.currentTargetCode = target.languageCode?.identifier ?? self.targetLanguageCode
                self.startSession(source: detected, target: target)
                return true
            case .unsupported:
                continue
            @unknown default:
                continue
            }
        }
        return false
    }


    /// Ждёт установки языкового пакета после согласия пользователя на
    /// загрузку и сам перезапускает перевод тем же текстом. Статус уже
    /// `.preparing`, так что упавшую было сессию перезапускает установка.
    private func watchLanguageInstall(source: Locale.Language, target: Locale.Language) {
        preparingWatchdog?.cancel()
        preparingWatchdog = Task { @MainActor [weak self] in
            guard let self else { return }
            // 5 минут: пакет может быть сотни мегабайт и качаться по плохой
            // сети. Всё это время пара остаётся .supported — отличить
            // «качается» от «отменено» по API нельзя, поэтому при таймауте
            // просто честная ошибка, а не вечный spinner.
            for _ in 0..<150 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                let availability = await Self.availabilityStatus(from: source, to: target)
                guard !Task.isCancelled else { return }
                if availability == .installed {
                    self.lastTranslatedSource = ""
                    self.translate(text: self.sourceText)
                    return
                }
                if availability != .supported { break }
            }
            if case .preparing = self.status {
                self.status = .failed(self.localizedString("Language pack was not downloaded"))
            }
        }
    }

    private func activeCloudProviders(for mode: EngineMode? = nil) -> [any TranslationProvider] {
        let m = mode ?? engineMode
        switch m {
        case .appleMyMemory:
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [my]
        case .azureCloud:
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [AzureTranslatorProvider(), my]
        case .googleCloud:
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [GoogleTranslateProvider(), my]
        case .deepLCloud:
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [DeepLProvider(), my]
        case .openAICompatible:
            let provider = OpenAICompatibleProvider()
            // Локальный LLM (Ollama/LM Studio): никогда не сливать приватный текст
            // в публичный MyMemory при сбое или выключенном сервере.
            if provider.isLocalEndpoint {
                return [provider]
            }
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [provider, my]
        case .yandexCloud:
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [YandexTranslateProvider(), my]
        case .libreTranslate:
            let provider = LibreTranslateProvider()
            // Self-hosted LibreTranslate: не отправлять текст наружу при сбое.
            if provider.isSelfHosted {
                return [provider]
            }
            var my = MyMemoryProvider()
            my.contactEmail = cloudContactEmail
            return [provider, my]
        default:
            return []
        }
    }

    /// Только MyMemory (для appleMyMemory)
    private func translateViaMyMemoryOnly(
        text: String,
        detected: Locale.Language,
        candidates: [Locale.Language]
    ) async {
        guard let target = candidates.first,
              let sourceCode = detected.languageCode?.identifier,
              let targetCode = target.languageCode?.identifier
        else {
            status = .failed(unsupportedMessage(for: detected))
            return
        }
        status = .workingCloud
        lastProviderName = "MyMemory"
        var my = MyMemoryProvider()
        my.contactEmail = cloudContactEmail
        do {
            let result = try await my.translate(text, from: sourceCode, to: targetCode)
            guard !Task.isCancelled else { return }
            currentTargetCode = targetCode
            lastUsedCloud = true
            lastProviderName = my.name
            finishTranslation(result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            status = .failed(error.localizedDescription)
        }
    }

    /// Общая цепочка для облачных движков: HuggingFace→MyMemory,
    /// Azure→MyMemory — перебираем провайдеров по очереди для `mode`, пока
    /// один не вернёт результат. Раньше это было отдельной функцией только
    /// под HuggingFace плюс два мёртвых метода-обёртки без вызовов
    /// (translateViaCloud → translateViaCloudChain → тот же самый chain) —
    /// убраны, при добавлении Azure проще было обобщить, чем плодить копию.
    private func translateViaCloudChain(
        mode: EngineMode,
        text: String,
        detected: Locale.Language,
        candidates: [Locale.Language]
    ) async {
        guard let target = candidates.first,
              let sourceCode = detected.languageCode?.identifier,
              let targetCode = target.languageCode?.identifier
        else {
            status = .failed(unsupportedMessage(for: detected))
            return
        }

        let providers = activeCloudProviders(for: mode)
        var lastError: String?

        for provider in providers {
            guard !Task.isCancelled else { return }
            guard provider.isConfigured() else { continue }
            status = .workingCloud
            lastProviderName = provider.name
            do {
                let result = try await provider.translate(text, from: sourceCode, to: targetCode)
                guard !Task.isCancelled else { return }
                currentTargetCode = targetCode
                lastUsedCloud = true
                lastProviderName = provider.name
                finishTranslation(result)
                return
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch let err as TranslationProviderError {
                switch err {
                case .quotaExceeded:
                    lastError = err.localizedDescription
                    continue
                case .service(let msg):
                    lastError = msg
                    continue
                default:
                    lastError = err.localizedDescription
                    continue
                }
            } catch {
                lastError = error.localizedDescription
                continue
            }
        }

        guard !Task.isCancelled else { return }
        if let err = lastError {
            status = .failed(err)
        } else {
            status = .failed(unsupportedMessage(for: detected))
        }
    }

    /// Различаем «движок не знает такой язык вообще» и «не умеет это
    /// направление»: первое встречается чаще и чинится только сменой текста.
    private func unsupportedMessage(for detected: Locale.Language) -> String {
        let name = languageName(detected)
        guard let code = detected.languageCode?.identifier,
              availableLanguageCodes.contains(code)
        else {
            return localizedString("Apple Translation does not support %@", name)
        }
        return localizedString("No supported translation direction from %@", name)
    }

    /// `.translationTask` перезапускается только при смене конфигурации,
    /// поэтому для той же пары языков дёргаем `invalidate()`.
    private func startSession(source: Locale.Language, target: Locale.Language) {
        if var config = translationConfig, config.source == source, config.target == target {
            config.invalidate()
            translationConfig = config
        } else {
            translationConfig = TranslationSession.Configuration(source: source, target: target)
        }
    }

    /// Вызывается из `.translationTask` до старта перевода.
    func takePendingText() -> String {
        let pending = pendingText
        pendingText = ""
        return pending
    }

    func finishTranslation(_ result: String) {
        translatedText = result
        status = .done
        canOfferFallbackEngine = false
        preparingWatchdog?.cancel()
        lastElapsed = translateStarted?.duration(to: .now)
        translateStarted = nil
        if let key = pendingCacheKey {
            TranslationCache.store(key, result)
            pendingCacheKey = nil
        }
    }

    func failTranslation(_ message: String) {
        status = .failed(message)
        canOfferFallbackEngine = false
        pendingCacheKey = nil
        pendingText = ""
        translateStarted = nil
    }

    /// Кнопка «через MyMemory» в панели при промахе Apple-движка по паре:
    /// движок меняется на Apple+MyMemory (то же значение, что делает
    /// «Сохранить» в настройках), перевод повторяется сразу.
    func enableMyMemoryAndRetranslate() {
        engineMode = .appleMyMemory
        engineDraftSyncToken += 1
        canOfferFallbackEngine = false
        guard !sourceText.isEmpty else { return }
        lastTranslatedSource = ""
        translate(text: sourceText)
    }
}
