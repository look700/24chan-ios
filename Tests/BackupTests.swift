import XCTest
@testable import Reader2ch

final class BackupTests: XCTestCase {
    func testRestoreRejectsUnsupportedFormat() throws {
        let payload: [String: Any] = [
            "app": "Reader2ch",
            "format": 99,
            "values": ["backup-validation-sentinel": "must-not-import"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        XCTAssertNil(Backup.restore(data))
        XCTAssertNil(UserDefaults.standard.object(forKey: "backup-validation-sentinel"))
    }

    func testRestoreRejectsMissingFormatVersion() throws {
        let payload: [String: Any] = [
            "app": "Reader2ch",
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
    }

    func testRestoreRejectsOversizedFile() {
        let data = Data(repeating: 0, count: 10 * 1024 * 1024 + 1)
        XCTAssertNil(Backup.restore(data))
    }
}
