import XCTest
@testable import Reader2ch

final class CatalogQuickFilterTests: XCTestCase {
    func testAllFilterKeepsEveryThread() {
        XCTAssertTrue(CatalogQuickFilter.all.matches(isVisited: true, hasMedia: false))
        XCTAssertTrue(CatalogQuickFilter.all.matches(isVisited: false, hasMedia: true))
    }

    func testUnreadFilterKeepsOnlyThreadsNeverOpened() {
        XCTAssertTrue(CatalogQuickFilter.unread.matches(isVisited: false, hasMedia: false))
        XCTAssertFalse(CatalogQuickFilter.unread.matches(isVisited: true, hasMedia: true))
    }

    func testMediaFilterRequiresAttachments() {
        XCTAssertTrue(CatalogQuickFilter.withMedia.matches(isVisited: true, hasMedia: true))
        XCTAssertFalse(CatalogQuickFilter.withMedia.matches(isVisited: false, hasMedia: false))
    }

}
