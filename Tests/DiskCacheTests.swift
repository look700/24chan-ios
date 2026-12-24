import XCTest
@testable import Reader2ch

final class DiskCacheTests: XCTestCase {
    func testPruningIsDeferredUntilBatchThreshold() {
        XCTAssertFalse(DiskCache.shouldPrune(writeCount: 1))
        XCTAssertFalse(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval - 1))
    }

    func testPruningStartsAtConfiguredBatchThreshold() {
        XCTAssertTrue(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval))
        XCTAssertTrue(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval + 1))
    }

    func testWriteReportsWhetherPersistentDataWasStored() {
        let key = "disk-cache-write-test-\(UUID().uuidString)"
        let payload = Data("offline-write-test".utf8)
        defer { DiskCache.remove("archiveThreads", key: key) }

        XCTAssertTrue(DiskCache.write("archiveThreads", key: key, data: payload))
        XCTAssertEqual(DiskCache.read("archiveThreads", key: key), payload)
    }

    func testWriteFilePreservesSourceByDefault() throws {
        let key = "saved-media-copy-test-\(UUID().uuidString)"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-source-\(UUID().uuidString).tmp")
        let payload = Data("source-must-remain-available".utf8)
        try payload.write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            DiskCache.remove("savedMedia", key: key, fileExtension: "jpg")
        }

        XCTAssertTrue(DiskCache.writeFile("savedMedia", key: key, from: source, fileExtension: "jpg"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let saved = try XCTUnwrap(DiskCache.localURL("savedMedia", key: key, fileExtension: "jpg"))
        XCTAssertEqual(try Data(contentsOf: saved), payload)
        XCTAssertEqual(try Data(contentsOf: source), payload)
    }

    func testWriteFileStoresDownloadedFileInCache() throws {
        let key = "disk-cache-test-\(UUID().uuidString)"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-\(UUID().uuidString).tmp")
        let payload = Data("reader2ch-cache-test".utf8)
        try payload.write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            DiskCache.remove("img", key: key)
        }

        XCTAssertTrue(DiskCache.writeFile("img", key: key, from: source))
        guard let cached = DiskCache.localURL("img", key: key) else {
            XCTFail("The downloaded file should be present in the cache")
            return
        }
        XCTAssertEqual(try Data(contentsOf: cached), payload)
    }

    func testClearPreservesExplicitOfflineArchiveData() {
        let threadKey = "archive-thread-test-\(UUID().uuidString)"
        let mediaKey = "archive-media-test-\(UUID().uuidString)"
        let imageKey = "temporary-image-test-\(UUID().uuidString)"
        let payload = Data("offline-archive".utf8)
        defer {
            DiskCache.remove("archiveThreads", key: threadKey)
            DiskCache.remove("archiveMedia", key: mediaKey)
            DiskCache.remove("img", key: imageKey)
        }

        DiskCache.write("archiveThreads", key: threadKey, data: payload)
        DiskCache.write("archiveMedia", key: mediaKey, data: payload)
        DiskCache.write("img", key: imageKey, data: payload)
        DiskCache.clear()

        XCTAssertEqual(DiskCache.read("archiveThreads", key: threadKey), payload)
        XCTAssertEqual(DiskCache.read("archiveMedia", key: mediaKey), payload)
        XCTAssertNil(DiskCache.read("img", key: imageKey))
    }

    func testSelectiveCacheClearRemovesOnlyTheRequestedCacheBucket() {
        let imageKey = "selective-image-test-\(UUID().uuidString)"
        let threadKey = "selective-archive-test-\(UUID().uuidString)"
        let payload = Data("selective-clear-test".utf8)
        defer {
            DiskCache.remove("img", key: imageKey)
            DiskCache.remove("archiveThreads", key: threadKey)
        }

        XCTAssertTrue(DiskCache.write("img", key: imageKey, data: payload))
        XCTAssertTrue(DiskCache.write("archiveThreads", key: threadKey, data: payload))

        XCTAssertTrue(DiskCache.clearCacheBucket("img"))
        XCTAssertNil(DiskCache.read("img", key: imageKey))
        XCTAssertEqual(DiskCache.read("archiveThreads", key: threadKey), payload)
    }

    func testSelectiveCacheClearRejectsOfflineArchiveBuckets() {
        let key = "protected-archive-test-\(UUID().uuidString)"
        let payload = Data("protected-archive".utf8)
        defer { DiskCache.remove("archiveMedia", key: key) }

        XCTAssertTrue(DiskCache.write("archiveMedia", key: key, data: payload))
        XCTAssertFalse(DiskCache.clearCacheBucket("archiveMedia"))
        XCTAssertFalse(DiskCache.clearCacheBucket("archiveThreads"))
        XCTAssertEqual(DiskCache.read("archiveMedia", key: key), payload)
    }

    func testClearableOfflineSizeExcludesSavedMediaAndExplicitArchives() {
        XCTAssertTrue(DiskCache.isClearableOfflineBucket("threads"))
        XCTAssertTrue(DiskCache.isClearableOfflineBucket("catalog"))
        XCTAssertFalse(DiskCache.isClearableOfflineBucket("savedMedia"))
        XCTAssertFalse(DiskCache.isClearableOfflineBucket("archiveThreads"))
        XCTAssertFalse(DiskCache.isClearableOfflineBucket("archiveMedia"))
    }

    func testPersistentOfflineStorageRemainsExcludedFromBackupAfterClear() {
        DiskCache.clear()
        XCTAssertTrue(DiskCache.persistentStorageExcludedFromBackup)
    }

    func testArchiveCleanupKeepsMediaSharedByRetainedArchives() {
        let owned: Set<String> = ["shared.jpg", "orphan.jpg"]
        let retained: Set<String> = ["shared.jpg", "other.jpg"]

        XCTAssertEqual(
            OfflineArchiveCleanup.unusedMediaKeys(owned: owned, retained: retained),
            ["orphan.jpg"]
        )
    }

    func testArchiveCleanupPreservesMediaWhenRetainedArchiveCannotBeRead() {
        let owned: Set<String> = ["shared.jpg", "orphan.jpg"]
        let knownRetained: Set<String> = ["shared.jpg"]

        XCTAssertTrue(
            OfflineArchiveCleanup.unusedMediaKeys(
                owned: owned,
                retained: knownRetained,
                retainedArchivesReadable: false
            ).isEmpty
        )
    }

    func testExplicitArchiveReadCanBeAllowedInPrivacyMode() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        let key = "archive-privacy-test-\(UUID().uuidString)"
        let payload = Data("saved-offline-copy".utf8)
        defer {
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            DiskCache.remove("archiveThreads", key: key)
        }

        defaults.set(false, forKey: "paranoia")
        DiskCache.write("archiveThreads", key: key, data: payload)
        defaults.set(true, forKey: "paranoia")

        XCTAssertNil(DiskCache.read("archiveThreads", key: key))
        XCTAssertEqual(DiskCache.read("archiveThreads", key: key, allowPrivacyRead: true), payload)
    }

    func testOfflineSnapshotsUsePersistentStorageWhileMediaRemainsTemporary() {
        XCTAssertTrue(DiskCache.persistentBuckets.contains("boards"))
        XCTAssertTrue(DiskCache.persistentBuckets.contains("catalog"))
        XCTAssertTrue(DiskCache.persistentBuckets.contains("threads"))
        XCTAssertFalse(DiskCache.persistentBuckets.contains("img"))
    }

    func testWriteFileRejectsEmptySource() throws {
        let key = "disk-cache-empty-source-\(UUID().uuidString)"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-empty-\(UUID().uuidString).tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: Data()))
        defer {
            try? FileManager.default.removeItem(at: source)
            DiskCache.remove("img", key: key)
        }

        XCTAssertFalse(DiskCache.writeFile("img", key: key, from: source))
        XCTAssertNil(DiskCache.localURL("img", key: key))
    }

    func testWriteFileReplacesExistingEmptyCacheEntry() throws {
        let key = "disk-cache-empty-replace-\(UUID().uuidString)"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-valid-\(UUID().uuidString).tmp")
        let payload = Data("valid-media-payload".utf8)
        try payload.write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            DiskCache.remove("img", key: key)
        }

        XCTAssertTrue(DiskCache.write("img", key: key, data: Data()))
        XCTAssertNil(DiskCache.localURL("img", key: key))
        XCTAssertTrue(DiskCache.writeFile("img", key: key, from: source))
        let cached = try XCTUnwrap(DiskCache.localURL("img", key: key))
        XCTAssertEqual(try Data(contentsOf: cached), payload)
    }


    func testReadTreatsEmptyRegularFileAsMissing() {
        let key = "disk-cache-empty-read-\(UUID().uuidString)"
        XCTAssertTrue(DiskCache.write("img", key: key, data: Data()))
        XCTAssertNil(DiskCache.read("img", key: key))
        XCTAssertNil(DiskCache.localURL("img", key: key))
        DiskCache.remove("img", key: key)
    }

}
