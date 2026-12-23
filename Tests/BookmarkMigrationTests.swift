import XCTest
@testable import Reader2ch

final class BookmarkMigrationTests: XCTestCase {
    func testLegacyFavoriteThreadsMigrateIntoBookmarksWithoutDuplicates() throws {
        let defaults = UserDefaults.standard
        let previousBookmarks = defaults.data(forKey: "bookmarkedThreads")
        let previousFavorites = defaults.data(forKey: "favThreads")
        let existing = [FavThread(board: "b", num: 101, title: "Текущая закладка")]
        let legacy = [
            FavThread(board: "b", num: 101, title: "Старое избранное"),
            FavThread(board: "po", num: 202, title: "Перенесённый тред")
        ]

        defer {
            if let previousBookmarks { defaults.set(previousBookmarks, forKey: "bookmarkedThreads") }
            else { defaults.removeObject(forKey: "bookmarkedThreads") }
            if let previousFavorites { defaults.set(previousFavorites, forKey: "favThreads") }
            else { defaults.removeObject(forKey: "favThreads") }
            AppStore.shared.reload()
            AppStore.flushPersistence()
        }

        defaults.set(try JSONEncoder().encode(existing), forKey: "bookmarkedThreads")
        defaults.set(try JSONEncoder().encode(legacy), forKey: "favThreads")
        AppStore.shared.reload()
        AppStore.flushPersistence()

        let migrated = AppStore.shared.bookmarkedThreads
        XCTAssertEqual(migrated.count, 2)
        XCTAssertEqual(migrated.first(where: { $0.id == "b/101" })?.title, "Текущая закладка")
        XCTAssertTrue(migrated.contains(where: { $0.id == "po/202" }))
        XCTAssertNil(defaults.object(forKey: "favThreads"))
    }
}
