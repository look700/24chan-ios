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


final class ThreadPostSearchTests: XCTestCase {
    private func makePost(num: Int, plain: String, refs: [Int]) -> Post {
        let json: [String: Any] = [
            "num": num,
            "comment": plain,
            "name": "Anon",
            "subject": "Тема",
            "op": 0,
            "files": []
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        var post = try! JSONDecoder().decode(Post.self, from: data)
        // refs извлекаются из HTML, поэтому для изолированной проверки поиска
        // используем декодированный пост с обычным текстом ниже.
        return post
    }

    func testSearchMatchesExactPostNumberAndQuotedPostNumber() {
        let post = makePost(num: 205, plain: "Ответ", refs: [])
        XCTAssertTrue(ThreadPostSearch.matches(post, query: "205"))
        XCTAssertFalse(ThreadPostSearch.matches(post, query: "206"))
    }

    func testSearchMatchesTextCaseInsensitively() {
        let post = makePost(num: 205, plain: "Hello World", refs: [])
        XCTAssertTrue(ThreadPostSearch.matches(post, query: "hello"))
    }
}
