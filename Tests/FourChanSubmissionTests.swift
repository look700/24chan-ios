import Foundation
import XCTest
@testable import Reader2ch

final class FourChanSubmissionTests: XCTestCase {
    func testReplyRequiresNewPostFragment() throws {
        let url = try XCTUnwrap(URL(string: "https://boards.4chan.org/g/thread/123"))
        XCTAssertNil(FourChanSubmissionConfirmation.parse(
            url: url,
            board: "g",
            originalThread: 123
        ))
    }

    func testReplyIsConfirmedByMatchingThreadAndPostFragment() throws {
        let url = try XCTUnwrap(URL(string: "https://boards.4chan.org/g/thread/123#p456"))
        let result = FourChanSubmissionConfirmation.parse(
            url: url,
            board: "g",
            originalThread: 123
        )
        XCTAssertEqual(result?.threadNumber, 123)
        XCTAssertEqual(result?.postNumber, 456)
    }

    func testReplyToDifferentThreadIsNotConfirmation() throws {
        let url = try XCTUnwrap(URL(string: "https://boards.4chan.org/g/thread/999#p456"))
        XCTAssertNil(FourChanSubmissionConfirmation.parse(
            url: url,
            board: "g",
            originalThread: 123
        ))
    }

    func testNewThreadIsConfirmedByItsThreadURL() throws {
        let url = try XCTUnwrap(URL(string: "https://boards.4chan.org/g/thread/789"))
        let result = FourChanSubmissionConfirmation.parse(
            url: url,
            board: "g",
            originalThread: 0
        )
        XCTAssertEqual(result?.threadNumber, 789)
        XCTAssertEqual(result?.postNumber, 789)
    }

    func testUnexpectedHostIsNotConfirmation() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/g/thread/123#p456"))
        XCTAssertNil(FourChanSubmissionConfirmation.parse(
            url: url,
            board: "g",
            originalThread: 123
        ))
    }
}
