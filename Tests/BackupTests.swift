import XCTest
@testable import Chan24

final class BackupTests: XCTestCase {

    func testRestoreRejectsForeignApplicationIdentifier() throws {
        let payload: [String: Any] = [
            "app": "another.application",
            "format": 1,
            "values": ["backup-validation-sentinel": "must-not-import"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        XCTAssertNil(Backup.restore(data))
        XCTAssertNil(UserDefaults.standard.object(forKey: "backup-validation-sentinel"))
    }

    func testRestoreRejectsUnsupportedFormat() throws {
        let payload: [String: Any] = [
            "app": "24chan",
            "format": 99,
            "values": ["backup-validation-sentinel": "must-not-import"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        XCTAssertNil(Backup.restore(data))
        XCTAssertNil(UserDefaults.standard.object(forKey: "backup-validation-sentinel"))
    }

    func testRestoreRejectsMissingFormatVersion() throws {
        let payload: [String: Any] = [
            "app": "24chan",
            "values": ["backup-validation-sentinel": "must-not-import"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        XCTAssertNil(Backup.restore(data))
        XCTAssertNil(UserDefaults.standard.object(forKey: "backup-validation-sentinel"))
    }

    func testBackupExcludesOfflineArchiveMetadataWithoutMediaFiles() {
        XCTAssertFalse(Backup.allowed("offlineArchiveEntries"))
        XCTAssertFalse(Backup.allowed("offlineDownloadRecovery"))
        XCTAssertTrue(Backup.allowed("bookmarkFolders"))
        XCTAssertTrue(Backup.allowed("bookmarkFolderAssignments"))
        XCTAssertTrue(Backup.allowed("threadCollections"))
        XCTAssertTrue(Backup.allowed("favoriteBoardGroups"))
        XCTAssertTrue(Backup.allowed("favoriteGroupNames"))
    }

    func testRestoreRejectsOversizedFile() {
        let data = Data(repeating: 0, count: 10 * 1024 * 1024 + 1)
        XCTAssertNil(Backup.restore(data))
    }
    func testRestoreImportsIndependentThreadCollections() throws {
        let defaults = UserDefaults.standard
        let previousCollections = defaults.data(forKey: "threadCollections")
        let collections = [
            ThreadCollection(id: "one", name: "Первая", threads: [
                FavThread(board: "b", num: 123, title: "Тред")
            ]),
            ThreadCollection(id: "two", name: "Вторая", threads: [])
        ]
        let payload: [String: Any] = [
            "app": "24chan",
            "format": 1,
            "values": ["threadCollections": try JSONEncoder().encode(collections)]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        defer {
            if let previousCollections {
                defaults.set(previousCollections, forKey: "threadCollections")
            } else {
                defaults.removeObject(forKey: "threadCollections")
            }
            AppStore.shared.reload()
            AppStore.flushPersistence()
        }
        XCTAssertEqual(Backup.restore(data), 1)
        XCTAssertEqual(AppStore.shared.threadCollections, collections)
    }

}
