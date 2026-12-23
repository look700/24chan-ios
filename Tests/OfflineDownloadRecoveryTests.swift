import XCTest
@testable import Reader2ch

final class OfflineDownloadRecoveryTests: XCTestCase {
    func testRecoveryRecordRoundTripsAndRestoresInterruptedJob() throws {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let record = OfflineDownloadRecoveryRecord(
            ref: ThreadRef(board: "b", num: 12345, title: "Test thread"),
            startedAt: startedAt
        )
        let data = try JSONEncoder().encode([record])
        let restored = try XCTUnwrap(JSONDecoder().decode([OfflineDownloadRecoveryRecord].self, from: data).first)

        XCTAssertEqual(restored, record)
        XCTAssertEqual(restored.id, "b/12345")
        XCTAssertEqual(restored.ref.title, "Test thread")
        XCTAssertEqual(restored.interruptedJob.startedAt, startedAt)
        XCTAssertNotNil(restored.interruptedJob.error)
        XCTAssertEqual(restored.interruptedJob.completedResources, 0)
    }

    func testIncompleteArchiveRemainsRetryableButCompleteArchiveDoesNot() {
        XCTAssertNil(OfflineDownloadCompletion.retryMessage(missingFiles: 0))
        XCTAssertEqual(
            OfflineDownloadCompletion.retryMessage(missingFiles: 3),
            "Тред сохранён, но не удалось скачать вложений: 3. Нажмите «Повторить», чтобы попробовать ещё раз."
        )
    }

    func testRecoveryRecordKeepsBoardAndThreadIdentitySeparate() {
        let first = OfflineDownloadRecoveryRecord(
            ref: ThreadRef(board: "b", num: 123, title: "One"),
            startedAt: .distantPast
        )
        let second = OfflineDownloadRecoveryRecord(
            ref: ThreadRef(board: "news", num: 123, title: "Two"),
            startedAt: .distantPast
        )
        XCTAssertNotEqual(first.id, second.id)
    }
}

final class ArchiveThreadRefreshPolicyTests: XCTestCase {
    func testExplicitUpdateFetchesFreshThreadEvenWhenCachesExist() {
        XCTAssertTrue(ArchiveThreadRefreshPolicy.shouldFetchFreshThread(isUpdate: true, hasCachedThread: true, hasArchivedThread: true))
    }
    func testRetryingMissingMediaDoesNotForceThreadRefresh() {
        XCTAssertFalse(ArchiveThreadRefreshPolicy.shouldFetchFreshThread(isUpdate: false, hasCachedThread: true, hasArchivedThread: true))
    }
    func testNewDownloadFetchesWhenNoThreadDataExists() {
        XCTAssertTrue(ArchiveThreadRefreshPolicy.shouldFetchFreshThread(isUpdate: false, hasCachedThread: false, hasArchivedThread: false))
    }
    func testNewDownloadCanReuseExistingThreadCache() {
        XCTAssertFalse(ArchiveThreadRefreshPolicy.shouldFetchFreshThread(isUpdate: false, hasCachedThread: true, hasArchivedThread: false))
    }
    func testRecoverySkipsStaleJobWhenArchiveIsAlreadyComplete() {
        XCTAssertFalse(OfflineDownloadRecoveryPolicy.shouldRestoreJob(archiveExists: true, missingMediaCount: 0))
    }

    func testRecoveryKeepsJobWhenArchiveHasMissingMedia() {
        XCTAssertTrue(OfflineDownloadRecoveryPolicy.shouldRestoreJob(archiveExists: true, missingMediaCount: 2))
    }

    func testRecoveryKeepsJobWhenArchiveMetadataOrJsonIsUnavailable() {
        XCTAssertTrue(OfflineDownloadRecoveryPolicy.shouldRestoreJob(archiveExists: true, missingMediaCount: nil))
    }

    func testRecoveryKeepsJobWhenNoArchiveWasCommitted() {
        XCTAssertTrue(OfflineDownloadRecoveryPolicy.shouldRestoreJob(archiveExists: false, missingMediaCount: nil))
    }

}
