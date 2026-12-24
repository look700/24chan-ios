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

    func testReloadMigratesLegacyFavoriteGroupNamesAndAssignments() throws {
        let defaults = UserDefaults.standard
        let keys = ["favBoards", "favoriteGroupNames", "favoriteBoardGroups"]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.data(forKey: $0)) })
        let prefix = String(repeating: "я", count: 40)
        defer {
            for key in keys {
                if let value = previous[key] ?? nil { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            AppStore.shared.reload()
            AppStore.flushPersistence()
        }

        defaults.set(try JSONEncoder().encode(["b", "vg"]), forKey: "favBoards")
        defaults.set(
            try JSONEncoder().encode([prefix + " первая", prefix + " вторая", "Игры", "игры"]),
            forKey: "favoriteGroupNames"
        )
        defaults.set(
            try JSONEncoder().encode(["b": prefix + " вторая", "vg": "игры", "missing": "Игры"]),
            forKey: "favoriteBoardGroups"
        )

        AppStore.shared.reload()
        AppStore.flushPersistence()

        XCTAssertEqual(AppStore.shared.favoriteGroupNames, [prefix, "Игры"])
        XCTAssertEqual(AppStore.shared.favoriteBoardGroups, ["b": prefix, "vg": "Игры"])
        let persistedNames = try XCTUnwrap(defaults.data(forKey: "favoriteGroupNames"))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: persistedNames), [prefix, "Игры"])
    }

    func testRemovingFavoriteBoardsAlsoRemovesTheirGroupAssignments() {
        let assignments = ["b": "Игры", "vg": "Творчество", "a": "Игры"]
        XCTAssertEqual(
            FavoriteBoardGroupCleanup.removing(assignments, boardIDs: ["b", "a"]),
            ["vg": "Творчество"]
        )
    }
}
