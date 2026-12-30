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

struct BookmarkFolder: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String

    init(id: String = UUID().uuidString, name: String) {
        self.id = id
        self.name = name
    }

    static func normalizedName(_ rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return String(name.prefix(40))
    }
}

enum BookmarkFolderAssignmentCleanup {
    static func validated(
        _ assignments: [String: String],
        bookmarkIDs: Set<String>,
        folderIDs: Set<String>
    ) -> [String: String] {
        assignments.filter { bookmarkIDs.contains($0.key) && folderIDs.contains($0.value) }
    }

    static func removing(_ assignments: [String: String], bookmarkIDs: Set<String>) -> [String: String] {
        assignments.filter { !bookmarkIDs.contains($0.key) }
    }
}

enum FavoriteBoardGroupCleanup {
    static func isUnique(_ name: String, among names: [String]) -> Bool {
        !names.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func normalizedName(_ rawName: String) -> String? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(40))
    }

    /// Нормализует старые названия после ограничения длины: разные прежние
    /// значения могли превратиться в одинаковые строки после обрезки до 40 символов.
    static func normalizedNames(_ names: [String]) -> [String] {
        var result: [String] = []
        for rawName in names {
            guard let name = normalizedName(rawName),
                  !result.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
            result.append(name)
        }
        return result
    }

    /// Сохраняет только существующие назначения и приводит регистр к каноническому
    /// названию группы, чтобы старые значения не терялись из-за регистра.
    static func validated(
        _ assignments: [String: String],
        favoriteBoardIDs: Set<String>,
        groupNames: [String]
    ) -> [String: String] {
        var result: [String: String] = [:]
        for (boardID, rawGroupName) in assignments where favoriteBoardIDs.contains(boardID) {
            guard let normalized = normalizedName(rawGroupName),
                  let canonical = groupNames.first(where: {
                      $0.caseInsensitiveCompare(normalized) == .orderedSame
                  }) else { continue }
            result[boardID] = canonical
        }
        return result
    }

    static func removing(_ assignments: [String: String], boardIDs: Set<String>) -> [String: String] {
        assignments.filter { !boardIDs.contains($0.key) }
    }
}

struct FavThread: Codable, Hashable, Identifiable, Sendable {
    let board: String
    let num: Int
    let title: String
    var lastActivity: Date? = nil
    var lastPostNum: Int? = nil
    var unreadCount: Int? = nil
    var lastCheckedAt: Date? = nil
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
    private static let persistenceQueue = DispatchQueue(label: "app.24chan.store-persistence", qos: .utility)

    // Индексы часто запрашиваются из ячеек SwiftUI. Перестраиваем их только
    // при изменении исходных списков, а не выполняем линейный поиск на каждый render.
    private var favBoardIDs: Set<String> = []
    private var pinnedBoardIDs: Set<String> = []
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
    /// Закладки — отдельный список: в него попадают только треды, выбранные пользователем.
    @Published var bookmarkedThreads: [FavThread] = [] {
        didSet {
            bookmarkedThreadIDs = Set(bookmarkedThreads.map(\.id))
            if !isReloading { AppStore.save(bookmarkedThreads, "bookmarkedThreads") }
        }
    }
    @Published var bookmarkFolders: [BookmarkFolder] = [] {
        didSet { if !isReloading { AppStore.save(bookmarkFolders, "bookmarkFolders") } }
    }
    /// Назначения хранятся отдельно от закладок, чтобы не менять формат старых записей.
    @Published var bookmarkFolderAssignments: [String: String] = [:] {
        didSet { if !isReloading { AppStore.save(bookmarkFolderAssignments, "bookmarkFolderAssignments") } }
    }
    @Published var threadCollections: [ThreadCollection] = [] {
        didSet { if !isReloading { AppStore.save(threadCollections, "threadCollections") } }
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
        favBoards = AppStore.load("favBoards", [String]())
        pinnedBoards = AppStore.load("pinnedBoards", [String]())
        recentBoards = AppStore.load("recentBoards", [String]())
        bookmarkedThreads = AppStore.load("bookmarkedThreads", [FavThread]())
        bookmarkFolders = AppStore.load("bookmarkFolders", [BookmarkFolder]())
        bookmarkFolderAssignments = AppStore.load("bookmarkFolderAssignments", [String: String]())
        let loadedFolderAssignments = bookmarkFolderAssignments
        threadCollections = AppStore.load("threadCollections", [ThreadCollection]())

        // Переносим прежнее избранное тредов в закладки, сохраняя уже
        // существующие закладки и не создавая дублей.
        let legacyFavorites = AppStore.load("favThreads", [FavThread]())
        if !legacyFavorites.isEmpty {
            var migrated = bookmarkedThreads
            var knownIDs = Set(migrated.map(\.id))
            for thread in legacyFavorites where knownIDs.insert(thread.id).inserted {
                migrated.append(thread)
            }
            bookmarkedThreads = migrated
        }
        bookmarkFolderAssignments = BookmarkFolderAssignmentCleanup.validated(
            bookmarkFolderAssignments,
            bookmarkIDs: Set(bookmarkedThreads.map(\.id)),
            folderIDs: Set(bookmarkFolders.map(\.id))
        )

        history = AppStore.load("history", [HistoryEntry]())
        hiddenWords = AppStore.load("hiddenWords", [String]())
        hiddenThreads = AppStore.load("hiddenThreads", Set<String>())
        collapsedThreads = AppStore.load("collapsedThreads", Set<String>())
        filterRules = AppStore.load("contentFilterRules", [ContentFilterRule]())
        filterExceptions = AppStore.load("filterExceptions", Set<String>())
        savedSearches = AppStore.load("savedSearches", [SavedSearch]())
        favoriteBoardGroups = AppStore.load("favoriteBoardGroups", [String: String]())
        favoriteGroupNames = AppStore.load("favoriteGroupNames", [String]())
        let loadedFavoriteGroupNames = favoriteGroupNames
        favoriteGroupNames = FavoriteBoardGroupCleanup.normalizedNames(favoriteGroupNames)
        let loadedFavoriteBoardGroups = favoriteBoardGroups
        favoriteBoardGroups = FavoriteBoardGroupCleanup.validated(
            favoriteBoardGroups,
            favoriteBoardIDs: Set(favBoards),
            groupNames: favoriteGroupNames
        )
        isReloading = false

        if bookmarkFolderAssignments != loadedFolderAssignments {
            AppStore.save(bookmarkFolderAssignments, "bookmarkFolderAssignments")
        }
        if favoriteGroupNames != loadedFavoriteGroupNames {
            AppStore.save(favoriteGroupNames, "favoriteGroupNames")
        }
        if favoriteBoardGroups != loadedFavoriteBoardGroups {
            AppStore.save(favoriteBoardGroups, "favoriteBoardGroups")
        }

        // Очередь последовательная: новая закладочная версия записывается
        // до удаления устаревшего ключа, поэтому данные не теряются.
        if UserDefaults.standard.object(forKey: "favThreads") != nil {
            AppStore.save(bookmarkedThreads, "bookmarkedThreads")
            Self.persistenceQueue.async {
                UserDefaults.standard.removeObject(forKey: "favThreads")
            }
        }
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
        // В режиме паранойи запросы не сохраняются (как история и недавние доски).
        guard !query.isEmpty, !UserDefaults.standard.bool(forKey: "paranoia") else { return }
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
        guard let name = FavoriteBoardGroupCleanup.normalizedName(rawName),
              FavoriteBoardGroupCleanup.isUnique(name, among: favoriteGroupNames) else { return }
        favoriteGroupNames.append(name)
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
            favoriteBoardGroups.removeValue(forKey: id)
        } else {
            favBoards.append(id)
        }
    }

    func removeFavoriteBoards(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        favBoards.removeAll { ids.contains($0) }
        favoriteBoardGroups = FavoriteBoardGroupCleanup.removing(favoriteBoardGroups, boardIDs: ids)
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

    func isBookmarkedThread(_ ref: ThreadRef) -> Bool {
        bookmarkedThreadIDs.contains("\(ref.board)/\(ref.num)")
    }

    /// Обновляет активность закладки по серверному снимку, не меняя её положение в списке.
    func updateBookmarkActivity(_ ref: ThreadRef, posts: [Post]) {
        guard !UserDefaults.standard.bool(forKey: "paranoia"),
              let index = bookmarkedThreads.firstIndex(where: { $0.id == "\(ref.board)/\(ref.num)" }),
              let latest = posts.last else { return }

        var entry = bookmarkedThreads[index]
        if entry.lastPostNum != latest.num {
            entry.lastActivity = latest.timestamp > 0
                ? Date(timeIntervalSince1970: TimeInterval(latest.timestamp))
                : Date()
            entry.lastPostNum = latest.num
        }
        let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num) ?? 0
        var lower = 0
        var upper = posts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if posts[middle].num <= lastRead { lower = middle + 1 }
            else { upper = middle }
        }
        entry.unreadCount = lastRead > 0 ? posts.count - lower : 0
        entry.lastCheckedAt = Date()
        guard entry != bookmarkedThreads[index] else { return }
        bookmarkedThreads[index] = entry
    }

    func toggleBookmarkedThread(_ ref: ThreadRef) {
        Haptics.light()
        if let index = bookmarkedThreads.firstIndex(where: { $0.board == ref.board && $0.num == ref.num }) {
            let id = bookmarkedThreads[index].id
            bookmarkedThreads.remove(at: index)
            bookmarkFolderAssignments.removeValue(forKey: id)
        } else {
            bookmarkedThreads.insert(FavThread(board: ref.board, num: ref.num, title: ref.title), at: 0)
        }
    }

    func removeBookmarkedThreads(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        bookmarkedThreads.removeAll { ids.contains($0.id) }
        bookmarkFolderAssignments = BookmarkFolderAssignmentCleanup.removing(
            bookmarkFolderAssignments,
            bookmarkIDs: ids
        )
    }

    func clearBookmarkedThreads() {
        bookmarkedThreads = []
        bookmarkFolderAssignments = [:]
    }

    @discardableResult
    func createBookmarkFolder(_ rawName: String) -> BookmarkFolder? {
        guard let name = BookmarkFolder.normalizedName(rawName),
              !bookmarkFolders.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        let folder = BookmarkFolder(name: name)
        bookmarkFolders.append(folder)
        return folder
    }

    @discardableResult
    func renameBookmarkFolder(_ id: String, to rawName: String) -> Bool {
        guard let name = BookmarkFolder.normalizedName(rawName),
              !bookmarkFolders.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              let index = bookmarkFolders.firstIndex(where: { $0.id == id }) else { return false }
        bookmarkFolders[index].name = name
        return true
    }

    /// Закладки при удалении папки сохраняются и становятся нераспределёнными.
    func deleteBookmarkFolder(_ id: String) {
        bookmarkFolders.removeAll { $0.id == id }
        bookmarkFolderAssignments = bookmarkFolderAssignments.filter { $0.value != id }
    }

    func assignBookmarks(_ threadIDs: Set<String>, to folderID: String?) {
        guard !threadIDs.isEmpty else { return }
        let validFolderID = folderID.flatMap { id in
            bookmarkFolders.contains(where: { $0.id == id }) ? id : nil
        }
        var assignments = bookmarkFolderAssignments
        let validBookmarkIDs = Set(bookmarkedThreads.map(\.id))
        for id in threadIDs where validBookmarkIDs.contains(id) {
            if let validFolderID {
                assignments[id] = validFolderID
            } else {
                assignments.removeValue(forKey: id)
            }
        }
        bookmarkFolderAssignments = assignments
    }

    // MARK: Независимые подборки тредов

    @discardableResult
    func createThreadCollection(_ rawName: String) -> ThreadCollection? {
        guard let name = ThreadCollection.normalizedName(rawName),
              !threadCollections.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        let collection = ThreadCollection(name: name)
        threadCollections.append(collection)
        return collection
    }

    @discardableResult
    func renameThreadCollection(_ id: String, to rawName: String) -> Bool {
        guard let name = ThreadCollection.normalizedName(rawName),
              !threadCollections.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              let index = threadCollections.firstIndex(where: { $0.id == id }) else { return false }
        threadCollections[index].name = name
        return true
    }

    func deleteThreadCollection(_ id: String) {
        threadCollections.removeAll { $0.id == id }
    }

    func addThreadsToCollection(_ threads: [FavThread], collectionID: String) {
        guard let index = threadCollections.firstIndex(where: { $0.id == collectionID }),
              !threads.isEmpty else { return }
        var collection = threadCollections[index]
        var knownIDs = Set(collection.threads.map(\.id))
        for thread in threads where knownIDs.insert(thread.id).inserted {
            collection.threads.append(thread)
        }
        threadCollections[index] = collection
    }

    func addThreadToCollection(_ ref: ThreadRef, collectionID: String) {
        addThreadsToCollection(
            [FavThread(board: ref.board, num: ref.num, title: ref.title)],
            collectionID: collectionID
        )
    }

    func removeThreadsFromCollection(_ threadIDs: Set<String>, collectionID: String) {
        guard let index = threadCollections.firstIndex(where: { $0.id == collectionID }),
              !threadIDs.isEmpty else { return }
        threadCollections[index].threads.removeAll { threadIDs.contains($0.id) }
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