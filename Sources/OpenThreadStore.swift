import SwiftUI

enum ThreadActivityStatus: Equatable {
    case active, recent, quiet, stale, unknown

    init(lastActivity: Date?) {
        guard let lastActivity else { self = .unknown; return }
        let age = max(0, Date().timeIntervalSince(lastActivity))
        switch age {
        case 0..<3_600: self = .active
        case 3_600..<21_600: self = .recent
        case 21_600..<86_400: self = .quiet
        default: self = .stale
        }
    }

    var title: String {
        switch self {
        case .active: return "Активный"
        case .recent: return "Недавно отвечали"
        case .quiet: return "Затихает"
        case .stale: return "Давно без ответов"
        case .unknown: return "Нет данных"
        }
    }

    var symbol: String {
        switch self {
        case .active: return "bolt.fill"
        case .recent: return "clock"
        case .quiet: return "moon"
        case .stale: return "zzz"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// Сохранённые вкладки тредов. Список переживает перезапуск приложения.
struct OpenThreadEntry: Codable, Hashable, Identifiable {
    let board: String
    let num: Int
    var title: String
    var lastOpened: Date
    var lastActivity: Date? = nil
    var lastPostNum: Int? = nil
    var newReplyCount: Int? = nil

    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title) }
    var unreadCount: Int { max(0, newReplyCount ?? 0) }
    var activityStatus: ThreadActivityStatus { ThreadActivityStatus(lastActivity: lastActivity) }
}

final class OpenThreadStore: ObservableObject {
    static let shared = OpenThreadStore()
    @Published private(set) var threads: [OpenThreadEntry] = []

    private let storageKey = "openThreadTabs"
    private let maximumTabs = 30
    private static let persistenceQueue = DispatchQueue(
        label: "app.reader2ch.open-threads-persistence",
        qos: .utility
    )

    private init() {
        reload()
    }

    func reload() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([OpenThreadEntry].self, from: data) {
            threads = Array(saved.prefix(maximumTabs))
        } else {
            threads = []
        }
    }

    static func flushPersistence() {
        persistenceQueue.sync {}
    }

    func open(_ ref: ThreadRef) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "disableHistory"),
              !defaults.bool(forKey: "paranoia") else { return }

        if let index = threads.firstIndex(where: { $0.board == ref.board && $0.num == ref.num }) {
            var entry = threads.remove(at: index)
            if !ref.title.isEmpty { entry.title = ref.title }
            entry.lastOpened = Date()
            threads.insert(entry, at: 0)
        } else {
            threads.insert(
                OpenThreadEntry(board: ref.board, num: ref.num, title: ref.title, lastOpened: Date()),
                at: 0
            )
        }
        if threads.count > maximumTabs {
            threads.removeLast(threads.count - maximumTabs)
        }
        save()
    }

    /// Posts arrive in ascending post-number order; binary search avoids a full scan
    /// every time the reader advances through a long thread.
    private func unreadCount(in posts: [Post], after lastRead: Int) -> Int {
        guard lastRead > 0 else { return 0 }
        var lower = 0
        var upper = posts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if posts[middle].num <= lastRead {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return posts.count - lower
    }

    /// Обновляет снимок активности, не сбрасывая время последнего открытия вкладки.
    func updateActivity(_ ref: ThreadRef, posts: [Post]) {
        guard !UserDefaults.standard.bool(forKey: "disableHistory"),
              !UserDefaults.standard.bool(forKey: "paranoia"),
              let index = threads.firstIndex(where: { $0.id == "\(ref.board)/\(ref.num)" }),
              let latest = posts.last else { return }

        var entry = threads[index]
        if entry.lastPostNum != latest.num {
            // Используем серверное время поста, а не момент обновления списка:
            // повторное открытие старого треда не делает его «активным».
            entry.lastActivity = latest.timestamp > 0
                ? Date(timeIntervalSince1970: TimeInterval(latest.timestamp))
                : Date()
            entry.lastPostNum = latest.num
        }
        let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num) ?? 0
        entry.newReplyCount = unreadCount(in: posts, after: lastRead)
        guard entry != threads[index] else { return }
        threads[index] = entry
        save()
    }

    func updateReadProgress(_ ref: ThreadRef, posts: [Post]) {
        guard !UserDefaults.standard.bool(forKey: "disableHistory"),
              !UserDefaults.standard.bool(forKey: "paranoia"),
              let index = threads.firstIndex(where: { $0.id == "\(ref.board)/\(ref.num)" }) else { return }
        var entry = threads[index]
        let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num) ?? 0
        entry.newReplyCount = unreadCount(in: posts, after: lastRead)
        guard entry != threads[index] else { return }
        threads[index] = entry
        save()
    }

    func close(_ entry: OpenThreadEntry) {
        threads.removeAll { $0.id == entry.id }
        save()
    }

    func closeAll() {
        threads = []
        save()
    }

    private func save() {
        let snapshot = threads
        let key = storageKey
        Self.persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Запись треда, явно сохранённого пользователем для постоянного офлайн-доступа.