import XCTest
@testable import AbubTranslate

final class ProvidersTests: XCTestCase {
    private let defaultsKeys = [
        "openai_base_url", "openai_model", "openai_disable_thinking",
        "libretranslate_base_url", "yandex_folder_id",
    ]

    override func setUp() {
        super.setUp()
        KeychainHelper.useInMemoryStorageForTests(true)
        for key in defaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        HTTPStubServer.stop()
        for key in defaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        KeychainHelper.useInMemoryStorageForTests(false)
        super.tearDown()
    }

    func testOpenAIRejectsRemoteHostWithLocalhostSubstringWithoutKey() async {
        UserDefaults.standard.set("some-model", forKey: "openai_model")
        for base in [
            "http://127.0.0.1.evil.com/v1",
            "https://evil.com/127.0.0.1/v1",
            "https://localhost.evil.com/v1",
            "https://notlocalhost.example/v1",
        ] {
            UserDefaults.standard.set(base, forKey: "openai_base_url")
            XCTAssertFalse(OpenAICompatibleProvider().isConfigured(), "Should reject \(base)")
        }

        UserDefaults.standard.set("http://127.0.0.1.evil.com/v1", forKey: "openai_base_url")
        HTTPStubServer.start { _ in .json(#"{"choices":[{"message":{"content":"x"}}]}"#) }
        do {
            _ = try await OpenAICompatibleProvider().translate("secret", from: "en", to: "ru")
            XCTFail("Expected notConfigured error")
        } catch {
            XCTAssertEqual(HTTPStubServer.requests.count, 0)
        }
    }

    func testOpenAIRejectsBaseURLWithoutScheme() {
        UserDefaults.standard.set("localhost:11434/v1", forKey: "openai_base_url")
        UserDefaults.standard.set("llama", forKey: "openai_model")
        XCTAssertFalse(OpenAICompatibleProvider().isConfigured())

        UserDefaults.standard.set("http://localhost:11434/v1", forKey: "openai_base_url")
        XCTAssertTrue(OpenAICompatibleProvider().isConfigured())
        XCTAssertTrue(OpenAICompatibleProvider().isLocalEndpoint)
    }

    func testOpenAIPreservesInnerQuotesAndWrapsSourceText() async throws {
        UserDefaults.standard.set("http://localhost:11434/v1", forKey: "openai_base_url")
        UserDefaults.standard.set("llama3", forKey: "openai_model")
        HTTPStubServer.start { _ in
            .json(#"{"choices":[{"message":{"content":"\"Привет\" и \"мир\""}}]}"#)
        }
        let result = try await OpenAICompatibleProvider().translate("\"Hello\" and \"world\"", from: "en", to: "ru")
        XCTAssertEqual(result, "\"Привет\" и \"мир\"")

        let messages = HTTPStubServer.lastRequest?.json?["messages"] as? [[String: Any]]
        let userContent = messages?.last?["content"] as? String ?? ""
        XCTAssertTrue(userContent.contains("<source_text>"))
        XCTAssertTrue(userContent.contains("</source_text>"))
    }

    func testLibreTranslateSurvivesInvalidURLAndAvoidsDuplicateTranslatePath() async throws {
        UserDefaults.standard.set("http://::1:5000", forKey: "libretranslate_base_url")
        XCTAssertFalse(LibreTranslateProvider().isConfigured())
        do {
            _ = try await LibreTranslateProvider().translate("Hello", from: "en", to: "ru")
            XCTFail("Expected notConfigured")
        } catch is TranslationProviderError {
            // Expected
        }

        UserDefaults.standard.set("http://localhost:5000/translate", forKey: "libretranslate_base_url")
        HTTPStubServer.start { _ in .json(#"{"translatedText":"Привет"}"#) }
        let out = try await LibreTranslateProvider().translate("Hello", from: "en", to: "ru")
        XCTAssertEqual(out, "Привет")
        XCTAssertEqual(HTTPStubServer.lastRequest?.url?.absoluteString, "http://localhost:5000/translate")
    }

    func testAzure5xxJSONIsRetriedAndMapsSerbianAndMongolian() async throws {
        KeychainHelper.azureKey = "test-azure-key"
        HTTPStubServer.start { _ in
            .json(#"{"error":{"code":500000,"message":"upstream failure"}}"#, status: 500)
        }
        do {
            _ = try await AzureTranslatorProvider().translate("Hello", from: "en", to: "ru")
            XCTFail("Expected error")
        } catch {
            XCTAssertTrue(ChunkRetry.isTransient(error))
            XCTAssertEqual(HTTPStubServer.requests.count, ChunkRetry.attempts)
        }

        HTTPStubServer.start { _ in .json(#"[{"translations":[{"text":"Здраво"}]}]"#) }
        _ = try await AzureTranslatorProvider().translate("Hello", from: "no", to: "sr")
        let query = HTTPStubServer.lastRequest?.url?.query ?? ""
        XCTAssertTrue(query.contains("from=nb"), "query=\(query)")
        XCTAssertTrue(query.contains("to=sr-Cyrl"), "query=\(query)")
    }

    func testMyMemory5xxJSONIsRetriedAndWarningNotReturnedAsTranslation() async {
        HTTPStubServer.start { _ in
            .json(#"{"responseData":{"translatedText":"x"},"responseStatus":503,"responseDetails":"service unavailable"}"#, status: 503)
        }
        do {
            _ = try await MyMemoryProvider().translate("Hello", from: "en", to: "ru")
            XCTFail("Expected error")
        } catch {
            XCTAssertTrue(ChunkRetry.isTransient(error))
            XCTAssertEqual(HTTPStubServer.requests.count, ChunkRetry.attempts)
        }

        HTTPStubServer.start { _ in
            .json(#"{"responseData":{"translatedText":"MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS"},"responseStatus":200,"responseDetails":""}"#)
        }
        do {
            _ = try await MyMemoryProvider().translate("Hello", from: "en", to: "ru")
            XCTFail("Expected quotaExceeded")
        } catch let err as CloudTranslator.Failure {
            if case .quotaExceeded = err { /* expected */ } else { XCTFail("Wrong failure: \(err)") }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testGoogleSendsKeyInHeaderNotQueryAndNormalizesNorwegian() async throws {
        KeychainHelper.googleKey = "secret-google-key"
        HTTPStubServer.start { _ in
            .json(#"{"data":{"translations":[{"translatedText":"Привет"}]}}"#)
        }
        let result = try await GoogleTranslateProvider().translate("Hei", from: "nb", to: "ru")
        XCTAssertEqual(result, "Привет")
        let req = try XCTUnwrap(HTTPStubServer.lastRequest)
        XCTAssertNil(req.url?.query)
        XCTAssertEqual(req.headers["X-Goog-Api-Key"], "secret-google-key")
        XCTAssertEqual(req.json?["source"] as? String, "no")
    }

    @MainActor
    func testTranslationCacheKeyDiffersByConfig() {
        let k1 = TranslationCache.key(engine: .openAICompatible, source: "en", target: "ru", config: "gpt-4o", text: "Hello")
        let k2 = TranslationCache.key(engine: .openAICompatible, source: "en", target: "ru", config: "llama3", text: "Hello")
        XCTAssertNotEqual(k1, k2)
    }
}
