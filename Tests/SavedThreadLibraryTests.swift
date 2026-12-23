import XCTest
@testable import Reader2ch

final class SavedThreadLibraryTests: XCTestCase {
    func testMergesThreadStatesByBoardAndNumberWithoutDuplicates() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmarks = [FavThread(board: "b", num: 101, title: "Saved title")]
        let downloads = [OfflineArchiveEntry(board: "b", num: 101, title: "Archive title", archivedAt: date)]
        let open = [OpenThreadEntry(board: "b", num: 101, title: "Open title", lastOpened: date,
                                    lastActivity: date, lastPostNum: 120, newReplyCount: 3)]
        let history = [HistoryEntry(board: "b", num: 101, title: "History title", date: date)]

        let snapshot = SavedThreadLibrary.makeSnapshot(
            bookmarks: bookmarks, downloads: downloads, openThreads: open, history: history,
            lastRead: ["b/101": 117], scrollPositions: ["b/101": 119]
        )

        XCTAssertEqual(snapshot.records.count, 1)
        let record = try! XCTUnwrap(snapshot.byID["b/101"])
        XCTAssertTrue(record.isBookmarked)
        XCTAssertTrue(record.isDownloaded)
        XCTAssertTrue(record.isOpen)
        XCTAssertTrue(record.isInHistory)
        XCTAssertEqual(record.title, "Saved title")
        XCTAssertEqual(record.lastOpened, date)
        XCTAssertEqual(record.lastVisited, date)
        XCTAssertEqual(record.archivedAt, date)
        XCTAssertEqual(record.lastReadPost, 117)
        XCTAssertEqual(record.scrollPosition, 119)
        XCTAssertEqual(record.unreadCount, 3)
    }

    func testSameThreadNumberOnDifferentBoardsRemainsSeparate() {
        let snapshot = SavedThreadLibrary.makeSnapshot(
            bookmarks: [FavThread(board: "b", num: 42, title: "2ch"),
                        FavThread(board: "g", num: 42, title: "Other board")],
            downloads: [], openThreads: [], history: []
        )
        XCTAssertEqual(snapshot.records.count, 2)
        XCTAssertNotNil(snapshot.byID["b/42"])
        XCTAssertNotNil(snapshot.byID["g/42"])
    }

    func testHistoryOnlyEntryDoesNotGainOtherStates() {
        let snapshot = SavedThreadLibrary.makeSnapshot(
            bookmarks: [], downloads: [], openThreads: [],
            history: [HistoryEntry(board: "po", num: 7, title: "Visited", date: Date())]
        )
        let record = try! XCTUnwrap(snapshot.records.first)
        XCTAssertFalse(record.isBookmarked)
        XCTAssertFalse(record.isDownloaded)
        XCTAssertFalse(record.isOpen)
        XCTAssertTrue(record.isInHistory)
    }
    func testCollectionOnlyThreadsAppearInUnifiedLibraryWithIndependentMembership() {
        let collections = [
            ThreadCollection(id: "reading", name: "Читать", threads: [
                FavThread(board: "b", num: 101, title: "Общий"),
                FavThread(board: "b", num: 202, title: "Только чтение")
            ]),
            ThreadCollection(id: "research", name: "Исследовать", threads: [
                FavThread(board: "b", num: 101, title: "Общий")
            ])
        ]
        let snapshot = SavedThreadLibrary.makeSnapshot(
            bookmarks: [], downloads: [], openThreads: [], history: [],
            collections: collections
        )
        XCTAssertEqual(snapshot.records.count, 2)
        let shared = try! XCTUnwrap(snapshot.byID["b/101"])
        XCTAssertEqual(shared.collectionIDs, Set(["reading", "research"]))
        XCTAssertTrue(shared.isInCollection)
        XCTAssertFalse(shared.isBookmarked)
        let single = try! XCTUnwrap(snapshot.byID["b/202"])
        XCTAssertEqual(single.collectionIDs, Set(["reading"]))
        XCTAssertTrue(single.isInCollection)
        XCTAssertFalse(single.isBookmarked)
    }

}
