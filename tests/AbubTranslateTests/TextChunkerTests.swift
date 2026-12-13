import XCTest
@testable import AbubTranslate

final class TextChunkerTests: XCTestCase {
    func testPreservesParagraphNewlinesAcrossFlushes() {
        let cases: [(String, Int)] = [
            ("One two three.\n\nFour five six.", 15),
            ("Long first paragraph here.\n\nSecond paragraph.", 20),
            ("Привет мир.\n\nКак дела.", 12),
        ]
        for (text, limit) in cases {
            let reconstructed = TextChunker.pieces(text, limit: limit)
                .map { $0.text + $0.trailing }
                .joined()
            XCTAssertEqual(reconstructed, text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func testPreservesLeadingWhitespaceAfterLongPieceSplit() {
        for text in ["Hello\n\nWorld", "Hello\n World"] {
            let reconstructed = TextChunker.pieces(text, limit: 5)
                .map { $0.text + $0.trailing }
                .joined()
            XCTAssertEqual(reconstructed, text)
        }
    }

    func testUTF8ByteLimitChunksCyrillicUnder500Bytes() {
        let text = String(repeating: "Привет мир, это тест. ", count: 35)
        let pieces = TextChunker.pieces(text, limit: 480, unit: .utf8Bytes)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertTrue(pieces.allSatisfy { $0.text.utf8.count <= 480 })
        XCTAssertEqual(
            pieces.map { $0.text + $0.trailing }.joined(),
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func testDegenerateLimitsAndEmptyInput() {
        XCTAssertTrue(TextChunker.pieces("", limit: 100).isEmpty)
        XCTAssertTrue(TextChunker.pieces("   \n\t ", limit: 100).isEmpty)
        XCTAssertTrue(TextChunker.pieces("Hello", limit: 0).isEmpty)
    }
}
