import XCTest
@testable import Reader2ch

final class ContentFilterTests: XCTestCase {
    func testLiteralFilterIsCaseInsensitive() {
        let rule = ContentFilterRule(pattern: "SPOILER", field: .postText)
        XCTAssertTrue(rule.matches("This contains spoiler text"))
        XCTAssertFalse(rule.matches("ordinary discussion"))
    }

    func testRegexFilterMatchesExpectedText() {
        let rule = ContentFilterRule(
            pattern: "https?://[^\\s]+",
            field: .postText,
            usesRegex: true
        )
        XCTAssertTrue(rule.matches("Link: https://example.com/thread"))
        XCTAssertFalse(rule.matches("No external link here"))
    }

    func testInvalidAndRiskyRegexNeverMatch() {
        let invalid = ContentFilterRule(pattern: "([", field: .postText, usesRegex: true)
        XCTAssertFalse(invalid.matches("anything"))
        XCTAssertFalse(ContentFilterRule.isValidRegex("(["))
        XCTAssertFalse(ContentFilterRule.isValidRegex("(a+)+$"))
        XCTAssertFalse(ContentFilterRule.isValidRegex(String(repeating: "a", count: 129)))
    }

    func testAuthorFilterMatchesTripcodePosterIDAndCountry() {
        let json: [String: Any] = [
            "num": 123, "comment": "hello", "name": "Anon", "subject": "",
            "op": 0, "files": [], "trip": "!!tripCode", "poster_id": "ABC123",
            "country": "PL", "country_name": "Poland", "board_flag": "EU"
        ]
        let post = try! JSONDecoder().decode(Post.self, from: JSONSerialization.data(withJSONObject: json))
        for value in ["tripCode", "ABC123", "PL", "Poland", "EU"] {
            let evaluator = ContentFilterEvaluator(
                board: "b", hiddenWords: [], hiddenThreads: [], exceptions: [],
                rules: [ContentFilterRule(pattern: value, field: .author)]
            )
            XCTAssertTrue(evaluator.isHidden(post), "Expected author filter to match \\(value)")
        }
    }

    func testBoardScopeIsOptionalAndExact() {
        let global = ContentFilterRule(pattern: "word", field: .postText)
        let scoped = ContentFilterRule(pattern: "word", field: .postText, board: "4:g")
        XCTAssertTrue(global.applies(to: "b"))
        XCTAssertTrue(scoped.applies(to: "4:g"))
        XCTAssertFalse(scoped.applies(to: "g"))
    }
}
