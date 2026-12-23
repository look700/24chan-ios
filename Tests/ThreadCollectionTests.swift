import XCTest
@testable import Reader2ch

final class ThreadCollectionTests: XCTestCase {
    func testCollectionNameIsTrimmedAndLimited() {
        XCTAssertEqual(ThreadCollection.normalizedName("  Мои треды  "), "Мои треды")
        XCTAssertNil(ThreadCollection.normalizedName("   "))
        XCTAssertEqual(ThreadCollection.normalizedName(String(repeating: "я", count: 50))?.count, 40)
    }

    func testCollectionsHaveIndependentThreadMembership() {
        let thread = FavThread(board: "b", num: 123, title: "Тред")
        let first = ThreadCollection(id: "first", name: "Первое", threads: [thread])
        let second = ThreadCollection(id: "second", name: "Второе")

        XCTAssertEqual(first.threads.map(\\.id), ["b/123"])
        XCTAssertTrue(second.threads.isEmpty)
        XCTAssertNotEqual(first.id, second.id)
    }

    func testSameThreadCanBelongToMultipleCollections() {
        let thread = FavThread(board: "b", num: 123, title: "Тред")
        let first = ThreadCollection(id: "first", name: "Первое", threads: [thread])
        let second = ThreadCollection(id: "second", name: "Второе", threads: [thread])

        XCTAssertEqual(first.threads, second.threads)
        XCTAssertNotEqual(first.id, second.id)
    }
}
