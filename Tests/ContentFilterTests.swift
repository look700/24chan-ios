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

    func testInvalidRegexNeverMatches() {
        let rule = ContentFilterRule(pattern: "([", field: .postText, usesRegex: true)
        XCTAssertFalse(rule.matches("anything"))
        XCTAssertFalse(ContentFilterRule.isValidRegex("(["))
    }

    func testBoardScopeIsOptionalAndExact() {
        let global = ContentFilterRule(pattern: "word", field: .postText)
        let scoped = ContentFilterRule(pattern: "word", field: .postText, board: "4:g")
        XCTAssertTrue(global.applies(to: "b"))
        XCTAssertTrue(scoped.applies(to: "4:g"))
        XCTAssertFalse(scoped.applies(to: "g"))
    }
}
