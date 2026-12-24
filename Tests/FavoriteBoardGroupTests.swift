import XCTest
@testable import Reader2ch

final class FavoriteBoardGroupTests: XCTestCase {
    func testGroupNameIsTrimmedBeforeApplyingLengthLimit() {
        XCTAssertEqual(FavoriteBoardGroupCleanup.normalizedName("  Моя группа  "), "Моя группа")
        XCTAssertEqual(FavoriteBoardGroupCleanup.normalizedName(String(repeating: "я", count: 45))?.count, 40)
        XCTAssertNil(FavoriteBoardGroupCleanup.normalizedName("   "))
    }

    func testGroupNameUniquenessUsesTheNormalizedValue() {
        let existing = FavoriteBoardGroupCleanup.normalizedName(String(repeating: "а", count: 40))!
        let proposed = FavoriteBoardGroupCleanup.normalizedName(String(repeating: "а", count: 40) + "другая часть")!
        XCTAssertEqual(existing, proposed)
        XCTAssertFalse(FavoriteBoardGroupCleanup.isUnique(proposed, among: [existing]))
        XCTAssertTrue(FavoriteBoardGroupCleanup.isUnique("Другая", among: [existing]))
    }

    func testLegacyGroupNamesAreDeduplicatedAfterTruncationAndCaseNormalization() {
        let prefix = String(repeating: "я", count: 40)
        XCTAssertEqual(
            FavoriteBoardGroupCleanup.normalizedNames([
                prefix + " первая",
                prefix + " вторая",
                "Игры",
                "игры",
                "  Творчество  "
            ]),
            [prefix, "Игры", "Творчество"]
        )
    }

    func testAssignmentsAreKeptOnlyForExistingFavoriteBoardsAndGroups() {
        let assignments = ["b": "игры", "vg": "Игры", "a": "Несуществующая"]
        let result = FavoriteBoardGroupCleanup.validated(
            assignments,
            favoriteBoardIDs: ["b", "a"],
            groupNames: ["Игры"]
        )
        XCTAssertEqual(result, ["b": "Игры"])
    }

    func testRemovingFavoriteBoardsAlsoRemovesTheirGroupAssignments() {
        let assignments = ["b": "Игры", "vg": "Творчество", "a": "Игры"]
        XCTAssertEqual(
            FavoriteBoardGroupCleanup.removing(assignments, boardIDs: ["b", "a"]),
            ["vg": "Творчество"]
        )
    }
}
