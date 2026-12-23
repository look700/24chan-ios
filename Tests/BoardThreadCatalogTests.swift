import XCTest
@testable import Reader2ch

final class BoardThreadCatalogTests: XCTestCase {
    func testMultipleCatalogsPersistAsIndependentBoardSelections() throws {
        let catalogs = [
            BoardThreadCatalog(id: "games", name: "Игры", boardIDs: ["vg", "v", "4:g"]),
            BoardThreadCatalog(id: "art", name: "Творчество", boardIDs: ["pa", "p", "4:ic"])
        ]

        let data = try JSONEncoder().encode(catalogs)
        let restored = try JSONDecoder().decode([BoardThreadCatalog].self, from: data)

        XCTAssertEqual(restored, catalogs)
        XCTAssertEqual(restored[0].boardIDs, ["vg", "v", "4:g"])
        XCTAssertEqual(restored[1].boardIDs, ["pa", "p", "4:ic"])
        XCTAssertNotEqual(restored[0].id, restored[1].id)
    }

    func testCatalogsMayShareBoardsWithoutSharingTheirConfiguration() {
        let first = BoardThreadCatalog(id: "first", name: "Первый", boardIDs: ["b", "vg"])
        let second = BoardThreadCatalog(id: "second", name: "Второй", boardIDs: ["b", "a"])

        XCTAssertEqual(first.boardIDs.filter(second.boardIDs.contains), ["b"])
        XCTAssertEqual(first.id, "first")
        XCTAssertEqual(second.id, "second")
        XCTAssertNotEqual(first.boardIDs, second.boardIDs)
    }
}
