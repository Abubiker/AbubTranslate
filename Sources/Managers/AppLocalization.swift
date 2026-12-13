import Foundation

/// Ядро локализации по конкретному коду языка — nonisolated: вызывается и
/// из @MainActor (AppModel.localizedString) и из non-isolated мест
/// (EngineMode/TranslationProviderError в TranslationProvider.swift,
/// CloudTranslator.Failure).
nonisolated func localizedStringCore(forLanguageCode code: String, key: String, args: [CVarArg]) -> String {
    let template: String
    if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
       let bundle = Bundle(path: path)
    {
        template = bundle.localizedString(forKey: key, value: key, table: nil)
    } else {
        template = key
    }
    return args.isEmpty ? template : String(format: template, arguments: args)
}

/// Для non-isolated контекстов — код языка читаем напрямую из
/// UserDefaults (сам по себе потокобезопасен), а не через
/// MainActor-изолированный AppModel.shared.appLocaleRaw.
nonisolated func appLocalizedString(_ key: String, _ args: CVarArg...) -> String {
    let code = UserDefaults.standard.string(forKey: "appLocale") ?? "en"
    return localizedStringCore(forLanguageCode: code, key: key, args: args)
}
