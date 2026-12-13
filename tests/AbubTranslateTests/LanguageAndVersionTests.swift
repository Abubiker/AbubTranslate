import XCTest
@testable import AbubTranslate

final class LanguageAndVersionTests: XCTestCase {
    func testScandinavianNotMisclassifiedAsDutch() {
        let da = LanguageDetector.detect("Godmorgen, hvordan har du det i dag?")?.languageCode?.identifier ?? "nil"
        let nb = LanguageDetector.detect("God morgen, hvordan har du det i dag?")?.languageCode?.identifier ?? "nil"
        let forbidden = Set(["nl", "de", "cs"])
        XCTAssertFalse(forbidden.contains(da), "Danish misclassified as \(da)")
        XCTAssertFalse(forbidden.contains(nb), "Norwegian misclassified as \(nb)")
    }

    func testVersionCompare() {
        XCTAssertTrue(VersionCompare.isNewer(candidate: "1.0.2", than: "1.0.1"))
        XCTAssertTrue(VersionCompare.isNewer(candidate: "1.10", than: "1.9"))
        XCTAssertTrue(VersionCompare.isNewer(candidate: "v1.2", than: "1.1"))
        XCTAssertFalse(VersionCompare.isNewer(candidate: "1.1", than: "1.1.0"))
        XCTAssertFalse(VersionCompare.isNewer(candidate: "1.1.3-beta2", than: "1.1.3"))
    }

    func testTranslationDirection() {
        let all = ["ru", "en", "de", "fr"]
        XCTAssertEqual(
            TranslationDirection.suggestedAlternative(
                detected: Locale.Language(identifier: "en"),
                preferred: Locale.Language(identifier: "ru"),
                supported: all
            ),
            Locale.Language(identifier: "ru")
        )
        XCTAssertEqual(
            TranslationDirection.suggestedAlternative(
                detected: Locale.Language(identifier: "ru"),
                preferred: Locale.Language(identifier: "ru"),
                supported: all
            ),
            Locale.Language(identifier: "en")
        )
    }

    func testCloudSettingsDraftSanitizesWhitespace() {
        var draft = CloudSettingsDraft()
        draft.openAIBaseURL = "  https://api.openai.com/v1 \n"
        draft.openAIKey = " sk-test-123 \n"
        draft.openAIModel = " gpt-4o-mini "
        let clean = draft.sanitized()
        XCTAssertEqual(clean.openAIBaseURL, "https://api.openai.com/v1")
        XCTAssertEqual(clean.openAIKey, "sk-test-123")
        XCTAssertEqual(clean.openAIModel, "gpt-4o-mini")
    }
}
