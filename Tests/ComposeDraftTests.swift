import XCTest
@testable import Reader2ch

final class ComposeDraftTests: XCTestCase {
    func testDraftRoundTripsAllComposeFields() throws {
        let draft = ComposeDraft(
            text: "Текст ответа",
            subject: "Тема треда",
            sage: true,
            opMark: true
        )

        let data = try XCTUnwrap(draft.encoded())
        XCTAssertEqual(ComposeDraft.decode(data), draft)
    }

    func testDraftKeepsEmptyOptionalFields() throws {
        let draft = ComposeDraft(text: "Только текст", subject: "", sage: false, opMark: false)
        let data = try XCTUnwrap(draft.encoded())

        XCTAssertEqual(ComposeDraft.decode(data), draft)
    }
}
