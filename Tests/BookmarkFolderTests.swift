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
}
