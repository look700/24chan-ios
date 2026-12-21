import XCTest
@testable import Reader2ch

final class CatalogQuickFilterTests: XCTestCase {
    func testAllFilterKeepsEveryThread() {
        XCTAssertTrue(CatalogQuickFilter.all.matches(isVisited: true, hasMedia: false, isFavorite: false))
        XCTAssertTrue(CatalogQuickFilter.all.matches(isVisited: false, hasMedia: true, isFavorite: true))
    }

    func testUnreadFilterKeepsOnlyThreadsNeverOpened() {
        XCTAssertTrue(CatalogQuickFilter.unread.matches(isVisited: false, hasMedia: false, isFavorite: false))
        XCTAssertFalse(CatalogQuickFilter.unread.matches(isVisited: true, hasMedia: true, isFavorite: true))
    }

    func testMediaFilterRequiresAttachments() {
        XCTAssertTrue(CatalogQuickFilter.withMedia.matches(isVisited: true, hasMedia: true, isFavorite: false))
        XCTAssertFalse(CatalogQuickFilter.withMedia.matches(isVisited: false, hasMedia: false, isFavorite: true))
    }

    func testFavoritesFilterKeepsOnlyFavorites() {
        XCTAssertTrue(CatalogQuickFilter.favorites.matches(isVisited: false, hasMedia: false, isFavorite: true))
        XCTAssertFalse(CatalogQuickFilter.favorites.matches(isVisited: true, hasMedia: true, isFavorite: false))
    }
}
