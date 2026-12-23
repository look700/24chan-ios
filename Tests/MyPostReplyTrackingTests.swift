import XCTest
@testable import Reader2ch

final class MyPostReplyTrackingTests: XCTestCase {
    func testDetectedRepliesAreScopedToOwnedPostsAndDeduplicated() {
        let replies = MyPostReplyEntry.detected(
            board: "b",
            threadNum: 100,
            replyNum: 205,
            referencedPostNumbers: [101, 101, 102, 999],
            ownedPostNumbers: [101, 300],
            timestamp: 1_800_000_000
        )

        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(replies.first?.board, "b")
        XCTAssertEqual(replies.first?.threadNum, 100)
        XCTAssertEqual(replies.first?.replyNum, 205)
        XCTAssertEqual(replies.first?.targetPostNum, 101)
    }

    func testOneReplyCanBeLinkedToMultipleOwnPosts() {
        let replies = MyPostReplyEntry.detected(
            board: "po",
            threadNum: 500,
            replyNum: 650,
            referencedPostNumbers: [501, 502, 503],
            ownedPostNumbers: [501, 502],
            timestamp: 1_800_000_100
        )

        XCTAssertEqual(Set(replies.map(\.targetPostNum)), [501, 502])
        XCTAssertTrue(replies.allSatisfy { $0.replyNum == 650 && $0.threadNum == 500 })
    }

    func testFourChanAndTwoChanBoardIDsRemainDistinct() {
        XCTAssertNotEqual("b", "4:b")
        XCTAssertFalse(FourChan.isFour("b"))
        XCTAssertTrue(FourChan.isFour("4:b"))
    }
}
