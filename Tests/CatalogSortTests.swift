import XCTest
@testable import Reader2ch

final class CatalogSortTests: XCTestCase {
    func testSortByRepliesDescendingWithThreadNumberTieBreaker() {
        let threads = [
            makeThread(num: 100, posts: 4, files: 1, views: 100),
            makeThread(num: 200, posts: 10, files: 2, views: 200),
            makeThread(num: 300, posts: 10, files: 3, views: 300)
        ]

        XCTAssertEqual(CatalogSort.replies.ordered(threads).map(\.num), [300, 200, 100])
    }

    func testSortByFilesDescending() {
        let threads = [
            makeThread(num: 100, posts: 4, files: 1, views: 100),
            makeThread(num: 200, posts: 10, files: 5, views: 200),
            makeThread(num: 300, posts: 10, files: 3, views: 300)
        ]

        XCTAssertEqual(CatalogSort.files.ordered(threads).map(\.num), [200, 300, 100])
    }

    func testSortByViewsDescending() {
        let threads = [
            makeThread(num: 100, posts: 4, files: 1, views: 900),
            makeThread(num: 200, posts: 10, files: 5, views: 200),
            makeThread(num: 300, posts: 10, files: 3, views: 500)
        ]

        XCTAssertEqual(CatalogSort.views.ordered(threads).map(\.num), [100, 300, 200])
    }

    func testReverseSortByRepliesAscending() {
        let threads = [
            makeThread(num: 100, posts: 4, files: 1, views: 100),
            makeThread(num: 200, posts: 10, files: 2, views: 200),
            makeThread(num: 300, posts: 10, files: 3, views: 300)
        ]

        XCTAssertEqual(CatalogSort.replies.ordered(threads, ascending: true).map(\\.num), [100, 200, 300])
    }

    private func makeThread(num: Int, posts: Int, files: Int, views: Int) -> CatalogThread {
        let json = """
        {
            "num": \(num),
            "subject": "",
            "comment": "test",
            "files": [],
            "posts_count": \(posts),
            "files_count": \(files),
            "views": \(views),
            "timestamp": 1
        }
        """
        return try! JSONDecoder().decode(CatalogThread.self, from: Data(json.utf8))
    }
}
