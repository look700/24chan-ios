import XCTest
@testable import Reader2ch

final class HTMLTextTests: XCTestCase {
    func testCleanHTMLUsesExpectedLineBreaksAndDecodesEntities() {
        let html = "<p>Hello &amp; welcome</p><p><b>World</b><br>next</p>"
        XCTAssertEqual(cleanHTML(html), "Hello & welcome\nWorld\nnext")
    }

    func testNumericAndNamedEntitiesDecode() {
        XCTAssertEqual(decodeEntities("A &gt; B &#39; &#x1F600;"), "A > B ' 😀")
    }

    func testExtractRefsKeepsUniqueReferencesInEncounterOrder() {
        let html = #"<a data-num="123">>>456</a>"#
        XCTAssertEqual(extractRefs(html: html, plain: ">>456 and >>789"), [123, 456, 789])
    }

    func testPlainCommentLinksUseSharedReplyPattern() {
        let rendered = styledComment("See >>321")
        XCTAssertEqual(String(rendered.characters), "See >>321")
        XCTAssertEqual(
            rendered.runs.first(where: { $0.link != nil })?.link,
            URL(string: "reply://321")
        )
    }

    func testStyledCommentParsesQuotedAndDoubleQuotedAttributes() {
        let html = #"<a href="https://example.com">link</a><span class='spoiler'>secret</span>"#
        let rendered = styledComment(html: html, revealSpoilers: false)
        XCTAssertEqual(String(rendered.characters), "linksecret")
        XCTAssertEqual(rendered.runs.first?.link, URL(string: "https://example.com"))
    }
}

final class PostAuthorDisplayTests: XCTestCase {
    private func decodePost(name: String) throws -> Post {
        let object: [String: Any] = ["num": 123, "name": name, "comment": "test"]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(Post.self, from: data)
    }

    func testCustomAuthorNameIsDisplayed() throws {
        XCTAssertEqual(try decodePost(name: "Alice").displayName, "Alice")
    }

    func testAnonymousDefaultsAreHidden() throws {
        XCTAssertNil(try decodePost(name: "").displayName)
        XCTAssertNil(try decodePost(name: "Anonymous").displayName)
        XCTAssertNil(try decodePost(name: "Аноним").displayName)
    }

    func testTripcodeAttachedToAnonymousNameRemainsVisible() throws {
        XCTAssertEqual(try decodePost(name: "Anonymous !tripcode").displayName, "Anonymous !tripcode")
    }
}
