import XCTest
@testable import Reader2ch

final class SavedMediaStoreTests: XCTestCase {
    func testCacheSectionRequiresAnActualLocalImageAndExcludesOfflineArchiveMedia() {
        XCTAssertTrue(MediaLibraryStoragePolicy.includesCachedMedia(
            kind: .image,
            hasOriginalCache: true,
            hasThumbnailCache: false,
            hasOfflineArchive: false
        ))
        XCTAssertTrue(MediaLibraryStoragePolicy.includesCachedMedia(
            kind: .image,
            hasOriginalCache: false,
            hasOfflineArchive: false
        ))
        XCTAssertFalse(MediaLibraryStoragePolicy.includesCachedMedia(
            kind: .image,
            hasOriginalCache: false,
            hasThumbnailCache: false,
            hasOfflineArchive: false
        ))
        XCTAssertFalse(MediaLibraryStoragePolicy.includesCachedMedia(
            kind: .image,
            hasOriginalCache: true,
            hasThumbnailCache: false,
            hasOfflineArchive: true
        ))
        XCTAssertFalse(MediaLibraryStoragePolicy.includesCachedMedia(
            kind: .video,
            hasOriginalCache: true,
            hasThumbnailCache: false,
            hasOfflineArchive: false
        ))
    }

    func testDownloadedThreadSectionRequiresAnArchiveAndSupportedMediaKind() {
        XCTAssertTrue(MediaLibraryStoragePolicy.includesDownloadedMedia(kind: .image, hasArchiveEntry: true))
        XCTAssertTrue(MediaLibraryStoragePolicy.includesDownloadedMedia(kind: .audio, hasArchiveEntry: true))
        XCTAssertFalse(MediaLibraryStoragePolicy.includesDownloadedMedia(kind: .image, hasArchiveEntry: false))
        XCTAssertFalse(MediaLibraryStoragePolicy.includesDownloadedMedia(kind: .other, hasArchiveEntry: true))
    }

    func testAlreadySavedRequiresBothManifestEntryAndStoredFile() {
        XCTAssertTrue(MediaLibraryStoragePolicy.isAlreadySaved(manifestEntryExists: true, storedFileExists: true))
        XCTAssertFalse(MediaLibraryStoragePolicy.isAlreadySaved(manifestEntryExists: true, storedFileExists: false))
        XCTAssertFalse(MediaLibraryStoragePolicy.isAlreadySaved(manifestEntryExists: false, storedFileExists: true))
        XCTAssertFalse(MediaLibraryStoragePolicy.isAlreadySaved(manifestEntryExists: false, storedFileExists: false))
    }

    func testSavedMediaEntryPersistsOriginAndReconstructsMediaFile() throws {
        let entry = SavedMediaEntry(
            id: "https://2ch.su/b/src/123.jpg",
            path: "https://2ch.su/b/src/123.jpg",
            thumbnail: "https://2ch.su/b/thumb/123.jpg",
            name: "picture.jpg",
            size: 512,
            width: 1920,
            height: 1080,
            duration: "",
            board: "b",
            threadNumber: 12345,
            threadTitle: "Тестовый тред",
            postNumber: 12349,
            isDownloaded: true,
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let data = try JSONEncoder().encode([entry])
        let decoded = try XCTUnwrap(JSONDecoder().decode([SavedMediaEntry].self, from: data).first)

        XCTAssertEqual(decoded.id, entry.id)
        XCTAssertEqual(decoded.board, "b")
        XCTAssertEqual(decoded.threadNumber, 12345)
        XCTAssertEqual(decoded.postNumber, 12349)
        XCTAssertEqual(decoded.file.name, "picture.jpg")
        XCTAssertEqual(decoded.file.width, 1920)
        XCTAssertEqual(decoded.file.height, 1080)
        XCTAssertEqual(decoded.origin?.threadTitle, "Тестовый тред")
        XCTAssertTrue(decoded.origin?.isDownloaded == true)
    }
}
