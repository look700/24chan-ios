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
}
