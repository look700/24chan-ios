import Foundation

/// Stable identity shared by bookmarks, collections, open tabs, history and offline copies.
struct SavedThreadIdentity: Codable, Hashable, Identifiable, Sendable {
    let board: String
    let number: Int
    var id: String { "\(board)/\(number)" }

    init(board: String, number: Int) {
        self.board = board
        self.number = number
    }
}

/// Read-only merged state. Existing stores remain authoritative; this model owns no persistence.
struct SavedThreadRecord: Hashable, Identifiable {
    let identity: SavedThreadIdentity
    var title: String
    var isBookmarked = false
    var collectionIDs: Set<String> = []
    var isInCollection: Bool { !collectionIDs.isEmpty }
    var isDownloaded = false
    var isOpen = false
    var isInHistory = false
    var lastOpened: Date?
    var lastVisited: Date?
    var archivedAt: Date?
    var lastActivity: Date?
    var lastReadPost: Int?
    var scrollPosition: Int?
    var unreadCount = 0

    var id: String { identity.id }
    var board: String { identity.board }
    var number: Int { identity.number }
    var activityStatus: ThreadActivityStatus { ThreadActivityStatus(lastActivity: lastActivity) }
}

/// Produces a single library projection without migrating or duplicating user data.
enum SavedThreadLibrary {
    static func makeSnapshot(
        bookmarks: [FavThread],
        downloads: [OfflineArchiveEntry],
        openThreads: [OpenThreadEntry],
        history: [HistoryEntry],
        collections: [ThreadCollection] = [],
        lastRead: [String: Int] = [:],
        scrollPositions: [String: Int] = [:]
    ) -> SavedThreadLibrarySnapshot {
        var records: [String: SavedThreadRecord] = [:]
        var order: [String] = []

        func update(board: String, number: Int, title: String, _ mutate: (inout SavedThreadRecord) -> Void) {
            let identity = SavedThreadIdentity(board: board, number: number)
            if records[identity.id] == nil {
                records[identity.id] = SavedThreadRecord(identity: identity, title: title)
                order.append(identity.id)
            }
            guard var record = records[identity.id] else { return }
            if record.title.isEmpty && !title.isEmpty { record.title = title }
            mutate(&record)
            records[identity.id] = record
        }

        for item in bookmarks {
            update(board: item.board, number: item.num, title: item.title) {
                $0.isBookmarked = true
                $0.lastActivity = item.lastActivity
                $0.unreadCount = item.unreadCount ?? 0
            }
        }
        for item in downloads {
            update(board: item.board, number: item.num, title: item.title) {
                $0.isDownloaded = true
                $0.archivedAt = item.archivedAt
            }
        }
        for item in openThreads {
            update(board: item.board, number: item.num, title: item.title) {
                $0.isOpen = true
                $0.lastOpened = item.lastOpened
                $0.lastActivity = item.lastActivity
                $0.unreadCount = item.unreadCount
            }
        }
        for item in history {
            update(board: item.board, number: item.num, title: item.title) {
                $0.isInHistory = true
                $0.lastVisited = item.date
            }
        }

        for collection in collections {
            for item in collection.threads {
                update(board: item.board, number: item.num, title: item.title) {
                    $0.collectionIDs.insert(collection.id)
                }
            }
        }

        for id in order {
            guard var record = records[id] else { continue }
            record.lastReadPost = lastRead[id]
            record.scrollPosition = scrollPositions[id]
            records[id] = record
        }
        return SavedThreadLibrarySnapshot(records: order.compactMap { records[$0] })
    }

    @MainActor
    static func snapshot() -> SavedThreadLibrarySnapshot {
        let progress = ReadStore.shared.libraryProgressSnapshot()
        return makeSnapshot(
            bookmarks: AppStore.shared.bookmarkedThreads,
            downloads: OfflineArchiveStore.shared.entries,
            openThreads: OpenThreadStore.shared.threads,
            history: AppStore.shared.history,
            collections: AppStore.shared.threadCollections,
            lastRead: progress.lastRead,
            scrollPositions: progress.scrollPositions
        )
    }
}

struct SavedThreadLibrarySnapshot {
    let records: [SavedThreadRecord]
    var byID: [String: SavedThreadRecord] {
        Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    var bookmarked: [SavedThreadRecord] { records.filter(\.isBookmarked) }
    var downloaded: [SavedThreadRecord] { records.filter(\.isDownloaded) }
    var open: [SavedThreadRecord] { records.filter(\.isOpen) }
    var recentlyVisited: [SavedThreadRecord] { records.filter(\.isInHistory) }
}
