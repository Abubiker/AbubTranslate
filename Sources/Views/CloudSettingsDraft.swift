import Foundation

/// Черновик настроек движка и облачных провайдеров для SettingsView.
/// Заменяет 28 разрозненных @State-свойств одним Equatable-значением:
/// `hasChanges` сводится к `draft != savedDraft`, а `sanitized()` триммит
/// пробелы и переносы строк перед сохранением.
struct CloudSettingsDraft: Equatable {
    var engineMode: String = EngineMode.appleOnly.rawValue
    var cloudEmail: String = ""
    var azureKey: String = ""
    var azureRegion: String = ""
    var googleKey: String = ""
    var deepLKey: String = ""
    var openAIBaseURL: String = ""
    var openAIKey: String = ""
    var openAIModel: String = ""
    var openAIDisableThinking: Bool = true
    var yandexKey: String = ""
    var yandexFolderId: String = ""
    var libreBaseURL: String = ""
    var libreKey: String = ""

    @MainActor
    static func load(from model: AppModel) -> CloudSettingsDraft {
        CloudSettingsDraft(
            engineMode: model.engineMode.rawValue,
            cloudEmail: model.cloudContactEmail,
            azureKey: model.azureKey ?? "",
            azureRegion: model.azureRegion ?? "",
            googleKey: model.googleKey ?? "",
            deepLKey: model.deepLKey ?? "",
            openAIBaseURL: model.openAIBaseURL ?? "",
            openAIKey: model.openAIKey ?? "",
            openAIModel: model.openAIModel ?? "",
            openAIDisableThinking: model.openAIDisableThinking,
            yandexKey: model.yandexKey ?? "",
            yandexFolderId: model.yandexFolderId ?? "",
            libreBaseURL: model.libreTranslateBaseURL ?? "",
            libreKey: model.libreTranslateKey ?? ""
        )
    }

    func sanitized() -> CloudSettingsDraft {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var copy = self
        copy.cloudEmail = trim(cloudEmail)
        copy.azureKey = trim(azureKey)
        copy.azureRegion = trim(azureRegion)
        copy.googleKey = trim(googleKey)
        copy.deepLKey = trim(deepLKey)
        copy.openAIBaseURL = trim(openAIBaseURL)
        copy.openAIKey = trim(openAIKey)
        copy.openAIModel = trim(openAIModel)
        copy.yandexKey = trim(yandexKey)
        copy.yandexFolderId = trim(yandexFolderId)
        copy.libreBaseURL = trim(libreBaseURL)
        copy.libreKey = trim(libreKey)
        return copy
    }

    @MainActor
    mutating func save(to model: AppModel) {
        self = sanitized()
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
    }
}
