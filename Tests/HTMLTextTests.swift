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


final class ExtendedPostAuthorTests: XCTestCase {
    private func decode(_ object: [String: Any]) throws -> Post {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(Post.self, from: data)
    }

    func testTripcodeIDAndCountryMetadataAreDecoded() throws {
        let post = try decode(["num": 123, "name": "Anonymous", "comment": "test", "trip": "!!secureTrip", "id": "AB12CD34", "country": "US", "country_name": "United States", "capcode": "admin"])
        XCTAssertNil(post.displayName)
        XCTAssertEqual(post.trip, "!!secureTrip")
        XCTAssertEqual(post.posterID, "AB12CD34")
        XCTAssertEqual(post.countryFlagEmoji, "🇺🇸")
        XCTAssertEqual(post.countryName, "United States")
        XCTAssertEqual(post.capcode, "admin")
    }

    func testMissingAuthorMetadataRemainsOptional() throws {
        let post = try decode(["num": 1, "name": "Anonymous", "comment": "test"])
        XCTAssertNil(post.trip)
        XCTAssertNil(post.posterID)
        XCTAssertNil(post.countryFlagEmoji)
        XCTAssertNil(post.capcode)
    }

    func testPlainMakabaIDIsSeparatedFromAnonymousName() throws {
        let object: [String: Any] = ["num": 779, "name": "Аноним&nbsp;ID:&nbsp;Heaven", "comment": "test"]
        let data = try JSONSerialization.data(withJSONObject: object)
        let post = try JSONDecoder().decode(Post.self, from: data)
        XCTAssertNil(post.displayName)
        XCTAssertEqual(post.posterID, "Heaven")
    }

    func testEmbeddedIDTagIsSeparatedFromAnonymousName() throws {
        let object: [String: Any] = ["num": 777, "name": "Аноним&nbsp;ID:&nbsp;<span id=\"id_tag_7ab0a33a\" style=\"color:rgb(116,48,218);\">Насмешливый&nbsp;Обеликс</span>", "comment": "test"]
        let data = try JSONSerialization.data(withJSONObject: object)
        let post = try JSONDecoder().decode(Post.self, from: data)
        XCTAssertNil(post.displayName)
        XCTAssertEqual(post.posterID, "Насмешливый Обеликс")
    }
}


final class MakabaAuthorIconTests: XCTestCase {
    func testCountryFlagIsExtractedFromMakabaIconHTML() throws {
        let object: [String: Any] = [
            "num": 778,
            "name": "Аноним",
            "comment": "test",
            "icon": #"<img hspace="3" src="/flags/KR.png" border="0" />"#
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        let post = try JSONDecoder().decode(Post.self, from: data)
        XCTAssertEqual(post.flagPath, "/flags/KR.png")
        XCTAssertEqual(post.countryCode, "KR")
        XCTAssertEqual(post.countryFlagEmoji, "🇰🇷")
    }
}


final class BoardFlagMetadataTests: XCTestCase {
    func testBoardFlagCodeAndLabelAreDecodedSeparatelyFromCountry() throws {
        let object: [String: Any] = [
            "num": 780,
            "name": "Anonymous",
            "comment": "test",
            "board_flag": "trans",
            "flag_name": "Trans"
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        let post = try JSONDecoder().decode(Post.self, from: data)
        XCTAssertEqual(post.boardFlagCode, "trans")
        XCTAssertEqual(post.boardFlagName, "Trans")
        XCTAssertNil(post.countryCode)
        XCTAssertNil(post.countryName)
    }
}


final class FourChanAuthorConversionTests: XCTestCase {
    func testFourChanAuthorFieldsSurviveAPIConversion() throws {
        let source: [String: Any] = [
            "posts": [[
                "no": 123456,
                "name": "Anonymous",
                "trip": "!!secureTrip",
                "id": "AB12CD34",
                "country": "US",
                "country_name": "United States",
                "board_flag": "trans",
                "flag_name": "Trans",
                "capcode": "mod",
                "time": 1_700_000_000,
                "now": "11/14/23(Tue)22:13:20",
                "com": "test"
            ]]
        ]
        let sourceData = try JSONSerialization.data(withJSONObject: source)
        let converted = try FourChan.threadJSON(sourceData, board: "4:g")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: converted) as? [String: Any])
        let threads = try XCTUnwrap(root["threads"] as? [[String: Any]])
        let posts = try XCTUnwrap(threads.first?["posts"] as? [[String: Any]])
        let postData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(posts.first))
        let post = try JSONDecoder().decode(Post.self, from: postData)

        XCTAssertEqual(post.trip, "!!secureTrip")
        XCTAssertEqual(post.posterID, "AB12CD34")
        XCTAssertEqual(post.countryCode, "US")
        XCTAssertEqual(post.countryName, "United States")
        XCTAssertEqual(post.boardFlagCode, "trans")
        XCTAssertEqual(post.boardFlagName, "Trans")
        XCTAssertEqual(post.capcode, "mod")
    }
}
