import SwiftUI

extension Board {
    /// Доска для взрослых: по категории или по известному списку.
    var isNSFW: Bool {
        category.contains("18+")
            || ["b", "gg", "sex", "fag", "nf", "r", "rf", "soc", "media", "o", "man"].contains(id)
    }
}

struct SavedSearch: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var query: String
    /// Пустая строка означает поиск по всем доскам.
    var board: String = ""
    var createdAt: Date = Date()

    var title: String { board.isEmpty ? query : "\(query) · /\(board)/" }
}

struct FavThread: Codable, Hashable, Identifiable, Sendable {
    let board: String
    let num: Int
    let title: String
    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title) }
}

struct HistoryEntry: Codable, Hashable, Identifiable, Sendable {
    let board: String
    let num: Int
    let title: String
    let date: Date
    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title) }
}

/// Избранное, история, скрытые слова и треды. Хранится в UserDefaults.
final class AppStore: ObservableObject {
    static let shared = AppStore()
    private static let persistenceQueue = DispatchQueue(label: "app.reader2ch.store-persistence", qos: .utility)

    // Индексы часто запрашиваются из ячеек SwiftUI. Перестраиваем их только
    // при изменении исходных списков, а не выполняем линейный поиск на каждый render.
    private var favBoardIDs: Set<String> = []
    private var pinnedBoardIDs: Set<String> = []
    private var favThreadIDs: Set<String> = []
    private var bookmarkedThreadIDs: Set<String> = []
    private var isReloading = false

    @Published var favBoards: [String] = [] {
        didSet {
            favBoardIDs = Set(favBoards)
            if !isReloading { AppStore.save(favBoards, "favBoards") }
        }
    }
    @Published var pinnedBoards: [String] = [] {
        didSet {
            pinnedBoardIDs = Set(pinnedBoards)
            if !isReloading { AppStore.save(pinnedBoards, "pinnedBoards") }
        }
    }
    @Published var recentBoards: [String] = [] {
        didSet { if !isReloading { AppStore.save(recentBoards, "recentBoards") } }
    }
    @Published var favThreads: [FavThread] = [] {
        didSet {
            favThreadIDs = Set(favThreads.map(\.id))
            if !isReloading { AppStore.save(favThreads, "favThreads") }
        }
    }
    /// Закладки — отдельный список: в него попадают только треды, выбранные пользователем.
    @Published var bookmarkedThreads: [FavThread] = [] {
        didSet {
            bookmarkedThreadIDs = Set(bookmarkedThreads.map(\.id))
            if !isReloading { AppStore.save(bookmarkedThreads, "bookmarkedThreads") }
        }
    }
    @Published var history: [HistoryEntry] = [] {
        didSet { if !isReloading { AppStore.save(history, "history") } }
    }
    @Published var hiddenWords: [String] = [] {
        didSet { if !isReloading { AppStore.save(hiddenWords, "hiddenWords") } }
    }
    @Published var hiddenThreads: Set<String> = [] {
        didSet { if !isReloading { AppStore.save(hiddenThreads, "hiddenThreads") } }
    }
    /// Треды, свёрнутые пользователем в каталоге (не скрытые фильтрами).
    @Published var collapsedThreads: Set<String> = [] {
        didSet { if !isReloading { AppStore.save(collapsedThreads, "collapsedThreads") } }
    }
    @Published var filterRules: [ContentFilterRule] = [] {
        didSet { if !isReloading { AppStore.save(filterRules, "contentFilterRules") } }
    }
    @Published var filterExceptions: Set<String> = [] {
        didSet { if !isReloading { AppStore.save(filterExceptions, "filterExceptions") } }
    }
    @Published var savedSearches: [SavedSearch] = [] {
        didSet { if !isReloading { AppStore.save(savedSearches, "savedSearches") } }
    }
    @Published var favoriteBoardGroups: [String: String] = [:] {
        didSet { if !isReloading { AppStore.save(favoriteBoardGroups, "favoriteBoardGroups") } }
    }
    @Published var favoriteGroupNames: [String] = [] {
        didSet { if !isReloading { AppStore.save(favoriteGroupNames, "favoriteGroupNames") } }
    }

    private init() { reload() }

    /// Перечитывает данные из UserDefaults (после восстановления из резервной копии).
    func reload() {
        isReloading = true
        defer { isReloading = false }
        favBoards = AppStore.load("favBoards", [String]())
        pinnedBoards = AppStore.load("pinnedBoards", [String]())
        recentBoards = AppStore.load("recentBoards", [String]())
        favThreads = AppStore.load("favThreads", [FavThread]())
        bookmarkedThreads = AppStore.load("bookmarkedThreads", [FavThread]())
        history = AppStore.load("history", [HistoryEntry]())
        hiddenWords = AppStore.load("hiddenWords", [String]())
        hiddenThreads = AppStore.load("hiddenThreads", Set<String>())
        collapsedThreads = AppStore.load("collapsedThreads", Set<String>())
        filterRules = AppStore.load("contentFilterRules", [ContentFilterRule]())
        filterExceptions = AppStore.load("filterExceptions", Set<String>())
        savedSearches = AppStore.load("savedSearches", [SavedSearch]())
        favoriteBoardGroups = AppStore.load("favoriteBoardGroups", [String: String]())
        favoriteGroupNames = AppStore.load("favoriteGroupNames", [String]())
    }

    private static func save<T: Encodable & Sendable>(_ value: T, _ key: String) {
        // JSON-сериализация истории и списков может быть заметной на старых
        // устройствах. Публикация состояния остаётся мгновенной, запись — в фоне.
        persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Дожидается завершения отложенных записей перед экспортом или восстановлением.
    static func flushPersistence() {
        persistenceQueue.sync {}
    }

    private static func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(T.self, from: data) else { return fallback }
        return value
    }

    // MARK: Сохранённые поиски

    func saveSearch(_ rawQuery: String, board: String = "") {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        savedSearches.removeAll {
            $0.query.caseInsensitiveCompare(query) == .orderedSame
                && $0.board.caseInsensitiveCompare(board) == .orderedSame
        }
        savedSearches.insert(SavedSearch(query: query, board: board), at: 0)
        if savedSearches.count > 50 { savedSearches.removeLast(savedSearches.count - 50) }
    }

    func deleteSavedSearch(_ item: SavedSearch) {
        savedSearches.removeAll { $0.id == item.id }
    }

    func createFavoriteGroup(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              !favoriteGroupNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        favoriteGroupNames.append(String(name.prefix(40)))
    }

    func assignFavoriteBoard(_ board: String, to group: String?) {
        if let group, favoriteGroupNames.contains(group) {
            favoriteBoardGroups[board] = group
        } else {
            favoriteBoardGroups.removeValue(forKey: board)
        }
    }

    func deleteFavoriteGroup(_ group: String) {
        favoriteGroupNames.removeAll { $0 == group }
        favoriteBoardGroups = favoriteBoardGroups.filter { $0.value != group }
    }

    // MARK: Избранное

    func isFavBoard(_ id: String) -> Bool { favBoardIDs.contains(id) }

    func toggleFavBoard(_ id: String) {
        if let i = favBoards.firstIndex(of: id) {
            favBoards.remove(at: i)
        } else {
            favBoards.append(id)
        }
    }

    // Закрепления разделены по источникам: одинаковые ID досок 2ch и 4chan не конфликтуют.
    func isPinnedBoard(_ id: String, source: Int) -> Bool {
        pinnedBoardIDs.contains(Self.pinnedBoardKey(id, source: source))
    }

    func togglePinnedBoard(_ id: String, source: Int) {
        let key = Self.pinnedBoardKey(id, source: source)
        if let index = pinnedBoards.firstIndex(of: key) {
            pinnedBoards.remove(at: index)
        } else {
            pinnedBoards.append(key)
        }
    }

    func movePinnedBoards(from source: IndexSet, to destination: Int) {
        pinnedBoards.move(fromOffsets: source, toOffset: destination)
    }

    func visitBoard(_ id: String, source: Int) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "paranoia"),
              !defaults.bool(forKey: "disableHistory") else { return }
        let key = Self.pinnedBoardKey(id, source: source)
        recentBoards.removeAll { $0 == key }
        recentBoards.insert(key, at: 0)
        if recentBoards.count > 12 { recentBoards.removeLast(recentBoards.count - 12) }
    }

    func clearRecentBoards() {
        recentBoards = []
    }

    static func pinnedBoardKey(_ id: String, source: Int) -> String {
        "\(source == 1 ? "4" : "2"):\(id)"
    }

    func isFavThread(_ ref: ThreadRef) -> Bool {
        favThreadIDs.contains("\(ref.board)/\(ref.num)")
    }

    func toggleFavThread(_ ref: ThreadRef) {
        if let i = favThreads.firstIndex(where: { $0.board == ref.board && $0.num == ref.num }) {
            favThreads.remove(at: i)
        } else {
            favThreads.insert(FavThread(board: ref.board, num: ref.num, title: ref.title), at: 0)
        }
    }

    func isBookmarkedThread(_ ref: ThreadRef) -> Bool {
        bookmarkedThreadIDs.contains("\(ref.board)/\(ref.num)")
    }

    func toggleBookmarkedThread(_ ref: ThreadRef) {
        if let index = bookmarkedThreads.firstIndex(where: { $0.board == ref.board && $0.num == ref.num }) {
            bookmarkedThreads.remove(at: index)
        } else {
            bookmarkedThreads.insert(FavThread(board: ref.board, num: ref.num, title: ref.title), at: 0)
        }
    }

    func clearBookmarkedThreads() {
        bookmarkedThreads = []
    }

    // MARK: История

    func addHistory(_ ref: ThreadRef) {
        let ud = UserDefaults.standard
        if ud.bool(forKey: "disableHistory") || ud.bool(forKey: "paranoia") { return }
        history.removeAll { $0.board == ref.board && $0.num == ref.num }
        history.insert(HistoryEntry(board: ref.board, num: ref.num, title: ref.title, date: Date()), at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
    }

    // MARK: Фильтры

    func hideThread(board: String, num: Int) {
        hiddenThreads.insert("\(board)/\(num)")
    }

    func toggleCollapsedThread(board: String, num: Int) {
        let id = "\(board)/\(num)"
        if !collapsedThreads.insert(id).inserted {
            collapsedThreads.remove(id)
        }
    }

    func isHidden(_ t: CatalogThread, board: String) -> Bool {
        if hiddenThreads.contains("\(board)/\(t.num)") { return true }
        for w in hiddenWords where !w.isEmpty {
            if t.subject.localizedCaseInsensitiveContains(w) || t.plain.localizedCaseInsensitiveContains(w) {
                return true
            }
        }
        var searchableText: String?
        for rule in filterRules {
            guard rule.isEnabled,
                  rule.field == .threadText,
                  rule.applies(to: board) else { continue }
            if searchableText == nil {
                searchableText = t.subject + "\n" + t.plain
            }
            if rule.matches(searchableText!) { return true }
        }
        return false
    }

    private func filterExceptionKey(_ post: Post, board: String) -> String {
        "\(board)/\(post.num)"
    }

    func addFilterException(_ post: Post, board: String) {
        filterExceptions.insert(filterExceptionKey(post, board: board))
    }

    func isFilterException(_ post: Post, board: String) -> Bool {
        filterExceptions.contains(filterExceptionKey(post, board: board))
    }

    func isHidden(_ post: Post, board: String) -> Bool {
        guard !isFilterException(post, board: board) else { return false }
        var searchableText: String?
        var mediaNames: [String]?
        var mediaTypes: [String]?

        for rule in filterRules {
            guard rule.isEnabled, rule.applies(to: board) else { continue }
            switch rule.field {
            case .postText:
                if searchableText == nil {
                    searchableText = post.subject + "\n" + post.plain
                }
                if rule.matches(searchableText!) { return true }
            case .author:
                if rule.matches(post.name) { return true }
            case .threadText:
                continue
            case .mediaName:
                if mediaNames == nil {
                    mediaNames = post.files.map { $0.name + "\n" + $0.path }
                }
                if mediaNames!.contains(where: { rule.matches($0) }) { return true }
            case .mediaType:
                if mediaTypes == nil {
                    mediaTypes = post.files.map { file -> String in
                        switch file.kind {
                        case .image: return "изображение"
                        case .gif: return "gif"
                        case .video: return "видео"
                        case .audio: return "аудио"
                        case .vlc: return ["ogg", "opus", "flac"].contains(file.ext) ? "аудио" : "видео"
                        case .other: return "прочее"
                        }
                    }
                }
                if mediaTypes!.contains(where: { rule.matches($0) }) { return true }
            }
        }
        return false
    }
}

/// Сохранённые вкладки тредов. Список переживает перезапуск приложения.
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
struct OfflineArchiveEntry: Codable, Hashable, Identifiable {
    let board: String
    let num: Int
    var title: String
    var archivedAt: Date
    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title) }
}

/// Метаданные офлайн-архива; содержимое хранится отдельно в DiskCache.
final class OfflineArchiveStore: ObservableObject {
    static let shared = OfflineArchiveStore()
    @Published private(set) var entries: [OfflineArchiveEntry] = []
    private let key = "offlineArchiveEntries"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([OfflineArchiveEntry].self, from: data) {
            entries = saved.sorted { $0.archivedAt > $1.archivedAt }
        }
    }

    func add(_ ref: ThreadRef) {
        entries.removeAll { $0.id == "\(ref.board)/\(ref.num)" }
        entries.insert(
            OfflineArchiveEntry(board: ref.board, num: ref.num, title: ref.title, archivedAt: Date()),
            at: 0
        )
        persist()
    }

    func contains(_ entry: OfflineArchiveEntry) -> Bool {
        API.shared.cachedArchivedThread(board: entry.board, num: entry.num) != nil
    }

    /// Число уникальных вложений, которых не хватает в постоянном архиве.
    /// Некорректные пути тоже считаются проблемой, а не теряются через compactMap.
    func missingMediaCount(_ entry: OfflineArchiveEntry) -> Int? {
        guard let posts = API.shared.cachedArchivedThread(board: entry.board, num: entry.num) else { return nil }
        var checked = Set<String>()
        var missing = Set<String>()
        for file in posts.flatMap({ $0.files }) {
            guard let url = API.shared.url(file.path) else {
                missing.insert("invalid:\(file.path)")
                continue
            }
            let key = url.absoluteString
            guard checked.insert(key).inserted else { continue }
            if DiskCache.localURL("archiveMedia", key: key) == nil { missing.insert(key) }
        }
        return missing.count
    }

    func remove(_ entry: OfflineArchiveEntry) {
        remove([entry])
    }

    /// Удаляет одну или несколько записей без чтения больших JSON-файлов на главном потоке.
    /// При пакетном удалении каждый оставшийся архив обходится только один раз.
    func remove(_ removedEntries: [OfflineArchiveEntry]) {
        guard !removedEntries.isEmpty else { return }
        let removedIDs = Set(removedEntries.map(\.id))
        entries.removeAll { removedIDs.contains($0.id) }

        let removed = removedEntries.map { (board: $0.board, num: $0.num) }
        let retained = entries.map { (board: $0.board, num: $0.num) }
        persist()

        Task.detached(priority: .utility) {
            var ownedMediaKeys = Set<String>()
            for item in removed {
                let cacheKey = API.shared.cacheStorageKey(
                    board: item.board,
                    resource: String(item.num)
                )
                // Сначала читаем список вложений, затем удаляем JSON архива.
                let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num) ?? []
                for file in posts.flatMap({ $0.files }) {
                    if let url = API.shared.url(file.path) {
                        ownedMediaKeys.insert(url.absoluteString)
                    }
                }
                DiskCache.remove("archiveThreads", key: cacheKey)
            }

            var retainedMediaKeys = Set<String>()
            for item in retained {
                guard let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num) else {
                    continue
                }
                for file in posts.flatMap({ $0.files }) {
                    if let url = API.shared.url(file.path) {
                        retainedMediaKeys.insert(url.absoluteString)
                    }
                }
            }

            for mediaKey in ownedMediaKeys.subtracting(retainedMediaKeys) {
                DiskCache.remove("archiveMedia", key: mediaKey)
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Прогресс чтения: номер последнего просмотренного поста в каждом треде.
/// Не ObservableObject, чтобы прокрутка не перерисовывала интерфейс.
final class ReadStore {
    static let shared = ReadStore()

    private static let persistenceQueue = DispatchQueue(
        label: "app.reader2ch.read-progress-persistence",
        qos: .utility
    )
    // Доступ к persistedGeneration происходит только внутри persistenceQueue.
    private static var persistedGeneration: UInt64 = 0

    private var data: [String: Int] = [:]
    private var positions: [String: Int] = [:]
    private var saveTask: Task<Void, Never>?
    private var positionSaveTask: Task<Void, Never>?
    private var persistenceGeneration: UInt64 = 0
    private let storageKey = "readProgress"
    private let positionStorageKey = "threadScrollPositions"

    private init() { reload() }

    func reload() {
        if let d = UserDefaults.standard.data(forKey: storageKey),
           let v = try? JSONDecoder().decode([String: Int].self, from: d) {
            data = v
        } else {
            data = [:]
        }
        if let d = UserDefaults.standard.data(forKey: positionStorageKey),
           let v = try? JSONDecoder().decode([String: Int].self, from: d) {
            positions = v
        } else {
            positions = [:]
        }
    }

    private func key(_ board: String, _ num: Int) -> String { "\(board)/\(num)" }

    func lastRead(board: String, num: Int) -> Int? { data[key(board, num)] }

    func isVisited(board: String, num: Int) -> Bool { data[key(board, num)] != nil }

    /// Номер поста, на котором пользователь остановился, включая прокрутку назад.
    func scrollPosition(board: String, num: Int) -> Int? {
        positions[key(board, num)]
    }

    func setScrollPosition(board: String, num: Int, post: Int) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "paranoia"),
              !defaults.bool(forKey: "disableHistory"),
              positions[key(board, num)] != post else { return }
        positions[key(board, num)] = post
        positionSaveTask?.cancel()
        positionSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.enqueuePersistence()
            self.positionSaveTask = nil
        }
    }

    func visit(board: String, num: Int) {
        if UserDefaults.standard.bool(forKey: "paranoia") { return }
        let k = key(board, num)
        if data[k] == nil {
            data[k] = 0
            schedule()
        }
    }

    func setLastRead(board: String, num: Int, post: Int) {
        if UserDefaults.standard.bool(forKey: "paranoia") { return }
        let k = key(board, num)
        if post > (data[k] ?? 0) {
            data[k] = post
            schedule()
        }
    }

    func clear() {
        data = [:]
        positions = [:]
        saveTask?.cancel()
        saveTask = nil
        positionSaveTask?.cancel()
        positionSaveTask = nil

        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        Self.persistenceQueue.sync {
            guard generation >= Self.persistedGeneration else { return }
            if let encoded = try? JSONEncoder().encode([String: Int]()) {
                UserDefaults.standard.set(encoded, forKey: storageKey)
            }
            UserDefaults.standard.removeObject(forKey: positionStorageKey)
            Self.persistedGeneration = generation
        }
    }

    /// Немедленно ставит актуальный снимок в очередь, не задерживая переход между экранами.
    func flush() {
        cancelPendingSaves()
        enqueuePersistence()
    }

    /// Обязательный сброс для резервной копии и ухода приложения в фон.
    func flushAndWait() {
        cancelPendingSaves()
        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        let dataSnapshot = data
        let positionsSnapshot = positions
        let shouldPersist = !UserDefaults.standard.bool(forKey: "paranoia")

        Self.persistenceQueue.sync {
            Self.writeSnapshot(
                data: dataSnapshot,
                positions: positionsSnapshot,
                generation: generation,
                shouldPersist: shouldPersist,
                storageKey: storageKey,
                positionStorageKey: positionStorageKey
            )
        }
    }

    private func cancelPendingSaves() {
        saveTask?.cancel()
        saveTask = nil
        positionSaveTask?.cancel()
        positionSaveTask = nil
    }

    private func schedule() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 800_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.enqueuePersistence()
            self.saveTask = nil
        }
    }

    /// Снимок словарей создаётся на вызывающем потоке; сериализация и запись — в фоне.
    private func enqueuePersistence() {
        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        let dataSnapshot = data
        let positionsSnapshot = positions
        let shouldPersist = !UserDefaults.standard.bool(forKey: "paranoia")

        Self.persistenceQueue.async {
            Self.writeSnapshot(
                data: dataSnapshot,
                positions: positionsSnapshot,
                generation: generation,
                shouldPersist: shouldPersist,
                storageKey: self.storageKey,
                positionStorageKey: self.positionStorageKey
            )
        }
    }

    private static func writeSnapshot(
        data: [String: Int],
        positions: [String: Int],
        generation: UInt64,
        shouldPersist: Bool,
        storageKey: String,
        positionStorageKey: String
    ) {
        // Отложенный старый debounce не должен перезаписать более новый flush.
        guard generation >= persistedGeneration else { return }
        guard shouldPersist else {
            persistedGeneration = generation
            return
        }
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
        if let encoded = try? JSONEncoder().encode(positions) {
            UserDefaults.standard.set(encoded, forKey: positionStorageKey)
        }
        persistedGeneration = generation
    }
}
