import XCTest
@testable import Reader2ch

final class TranslationTests: XCTestCase {
    func testAnchorWithSingleQuotedHrefAndNestedFormattingIsPreserved() {
        let pieces = TranslationPlan.pieces(
            html: "Visit <a class='quotelink' href='/g/thread/123#p45'><b>this thread</b></a> now"
        )

        XCTAssertEqual(pieces.count, 3)
        guard case .link(let href, let label) = pieces[1] else {
            return XCTFail("Expected the anchor to remain a link")
        }
        XCTAssertEqual(href, "/g/thread/123#p45")
        XCTAssertEqual(label, "this thread")

        let result = TranslationPlan.assemble(
            pieces,
            num: 7,
            results: ["7#0": "Посети", "7#2": "сейчас"]
        )
        XCTAssertTrue(result.contains("Посети"))
        XCTAssertTrue(result.contains("<a href=\"/g/thread/123#p45\">this thread</a>"))
        XCTAssertTrue(result.contains("сейчас"))
    }

    func testURLsAndPostReferencesAreNotSentForTranslation() {
        let pieces = TranslationPlan.pieces(
            html: "Read https://example.com/path?q=1, then reply >>123"
        )
        let requests = TranslationPlan.requests(num: 42, pieces: pieces)
        let fixed = pieces.compactMap { piece -> String? in
            if case .fixed(let value) = piece { return value }
            return nil
        }.joined()

        XCTAssertTrue(fixed.contains("https://example.com/path?q=1"))
        XCTAssertTrue(fixed.contains(">>123"))
        XCTAssertFalse(requests.values.contains { $0.contains("https://") })
        XCTAssertFalse(requests.values.contains { $0.contains(">>123") })
    }

    func testHTMLLineBreaksAndBlockBoundariesArePreserved() {
        let pieces = TranslationPlan.pieces(html: "first<br>second</p>third")
        let result = TranslationPlan.assemble(pieces, num: 1, results: [:])
        XCTAssertEqual(result, "first<br>second<br>third")
    }

    func testLeadingAndTrailingUnicodeWhitespaceArePreserved() {
        let pieces = TranslationPlan.pieces(html: "\u{00A0} hello \u{00A0}")
        guard let first = pieces.first,
              case .text(let lead, let core, let trail) = first else {
            return XCTFail("Expected a translatable text piece")
        }
        XCTAssertEqual(lead, "\u{00A0} ")
        XCTAssertEqual(core, "hello")
        XCTAssertEqual(trail, " \u{00A0}")
    }

    func testInlineFormattingSurvivesTranslation() {
        let pieces = TranslationPlan.pieces(html: "<b>Hello</b> <i>world</i>")
        let requests = TranslationPlan.requests(num: 3, pieces: pieces)

        XCTAssertEqual(requests["3#1"], "Hello")
        XCTAssertEqual(requests["3#5"], "world")

        let result = TranslationPlan.assemble(
            pieces,
            num: 3,
            results: ["3#1": "Привет", "3#5": "мир"]
        )
        XCTAssertEqual(result, "<b>Привет</b> <i>мир</i>")
    }

    func testQuoteAndSpoilerSpansSurviveTranslation() {
        let pieces = TranslationPlan.pieces(
            html: "<span class='unkfunc'>Quoted</span> and <span class='spoiler'>secret</span>"
        )
        let requests = TranslationPlan.requests(num: 8, pieces: pieces)

        let translated = TranslationPlan.assemble(
            pieces,
            num: 8,
            results: ["8#1": "Цитата", "8#5": "секрет"]
        )
        XCTAssertTrue(requests.values.contains("Quoted"))
        XCTAssertTrue(requests.values.contains("secret"))
        XCTAssertEqual(
            translated,
            "<span class=\"unkfunc\">Цитата</span> and <span class=\"spoiler\">секрет</span>"
        )
    }

    func testScriptAndStyleContentsAreExcludedFromTranslation() {
        let pieces = TranslationPlan.pieces(
            html: "Visible<script>window.secret = 'bad';</script><style>.x { color:red }</style> text"
        )
        let requests = TranslationPlan.requests(num: 5, pieces: pieces)
        let combined = requests.values.joined(separator: " ")
        XCTAssertTrue(combined.contains("Visible"))
        XCTAssertTrue(combined.contains("text"))
        XCTAssertFalse(combined.contains("window.secret"))
        XCTAssertFalse(combined.contains("color:red"))
    }
}
