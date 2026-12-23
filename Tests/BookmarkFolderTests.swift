import XCTest
@testable import Reader2ch

final class BookmarkFolderTests: XCTestCase {
    func testFolderNameIsTrimmedAndLimited() {
        XCTAssertEqual(BookmarkFolder.normalizedName("  Мои треды  "), "Мои треды")
        XCTAssertNil(BookmarkFolder.normalizedName("   "))
        XCTAssertEqual(BookmarkFolder.normalizedName(String(repeating: "я", count: 50))?.count, 40)
    }

    func testFolderIdentityIsStableAcrossRename() {
        let folder = BookmarkFolder(id: "folder-1", name: "Старое")
        var renamed = folder
        renamed.name = "Новое"
        XCTAssertEqual(folder.id, renamed.id)
        XCTAssertNotEqual(folder.name, renamed.name)
    }
    
    func testFolderNameComparisonIsCaseInsensitive() {
        let names = ["Работа", "дом"]
        XCTAssertTrue(names.contains { $0.caseInsensitiveCompare("РАБОТА") == .orderedSame })
        XCTAssertFalse(names.contains { $0.caseInsensitiveCompare("игры") == .orderedSame })
    }

    func testRemovingBookmarksAlsoRemovesTheirFolderAssignments() {
        let assignments = ["b/1": "folder-a", "b/2": "folder-b", "b/3": "folder-a"]
        XCTAssertEqual(
            BookmarkFolderAssignmentCleanup.removing(assignments, bookmarkIDs: ["b/1", "b/3"]),
            ["b/2": "folder-b"]
        )
    }

    func testRestoredAssignmentsDropMissingBookmarksAndFolders() {
        let assignments = ["b/1": "folder-a", "b/2": "folder-b", "b/3": "folder-a"]
        XCTAssertEqual(
            BookmarkFolderAssignmentCleanup.validated(
                assignments,
                bookmarkIDs: ["b/1", "b/3"],
                folderIDs: ["folder-a"]
            ),
            ["b/1": "folder-a", "b/3": "folder-a"]
        )
    }
    func testReloadPersistsCleanupOfStaleFolderAssignments() throws {
        let defaults = UserDefaults.standard
        let keys = ["bookmarkedThreads", "bookmarkFolders", "bookmarkFolderAssignments", "favThreads"]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0) as Any?) })
        defer {
            for key in keys {
                if let value = previous[key] ?? nil { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            AppStore.shared.reload()
            AppStore.flushPersistence()
        }

        let bookmarks = [FavThread(board: "b", num: 1, title: "Сохранённый")]
        let folders = [BookmarkFolder(id: "folder-a", name: "Работа")]
        let assignments = [
            "b/1": "folder-a",
            "b/2": "folder-a",
            "b/3": "missing-folder"
        ]
        defaults.set(try JSONEncoder().encode(bookmarks), forKey: "bookmarkedThreads")
        defaults.set(try JSONEncoder().encode(folders), forKey: "bookmarkFolders")
        defaults.set(try JSONEncoder().encode(assignments), forKey: "bookmarkFolderAssignments")
        defaults.set(try JSONEncoder().encode([FavThread]()), forKey: "favThreads")

        AppStore.shared.reload()
        AppStore.flushPersistence()

        XCTAssertEqual(AppStore.shared.bookmarkFolderAssignments, ["b/1": "folder-a"])
        let persisted = try XCTUnwrap(defaults.data(forKey: "bookmarkFolderAssignments"))
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: persisted), ["b/1": "folder-a"])
    }

}
