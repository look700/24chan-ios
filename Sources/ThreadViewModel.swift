import SwiftUI
import UIKit

private struct ThreadDerivedData: Sendable {
    let hasChanges: Bool
    let mediaFiles: [MediaFile]
    let lookup: PostLookup

    init(loaded: [Post], previous: [Post]) {
        hasChanges = loaded != previous
        mediaFiles = loaded.flatMap { $0.files }
        lookup = PostLookup(posts: loaded)
    }
}

struct LoadGeneration {
    private(set) var current = 0

    mutating func begin() -> Int {
        current += 1
        return current
    }

    func isCurrent(_ value: Int) -> Bool { value == current }
}

@MainActor
final class ThreadVM: ObservableObject {
    @Published var posts: [Post] = []
    @Published private(set) var postsRevision = 0
    @Published private(set) var mediaCount = 0
    @Published private(set) var mediaFiles: [MediaFile] = []
    @Published private(set) var supportsReactions = false
    @Published var loading = false
    @Published var error: String?
    @Published var status: String?
    @Published var lookup = PostLookup()
    @Published var newCount = 0
    @Published var firstNew: Int?
    @Published var notice: String?
    @Published private(set) var isDownloading = false
    private var downloadTask: Task<Void, Never>?
    private var threadLoadTask: Task<[Post], Error>?
    private var derivedTask: Task<ThreadDerivedData?, Never>?
    private var readProgressTask: Task<Void, Never>?

    var gone = false
    var restoreTarget: Int?
    private var firstLoad = true
    private var maxSeen = 0

    private var showingCached = false
    private var loadGeneration = LoadGeneration()
    private var statusTask: Task<Void, Never>?
    private var loadedThreadKey: String?
    private var loadedCapabilitiesBoardKey: String?
    private var boardCapabilitiesTask: Task<Void, Never>?

    /// Останавливает работу, принадлежащую закрываемому экрану треда.
    /// Пользовательскую загрузку вложений намеренно не отменяем: она сохраняется
    /// как самостоятельное действие и должна завершиться после ухода с экрана.
    func cancelPendingLoad() {
        _ = loadGeneration.begin()
        boardCapabilitiesTask?.cancel()
        boardCapabilitiesTask = nil
        loadedCapabilitiesBoardKey = nil
        threadLoadTask?.cancel()
        threadLoadTask = nil
        derivedTask?.cancel()
        derivedTask = nil
        readProgressTask?.cancel()
        readProgressTask = nil
        statusTask?.cancel()
        statusTask = nil
        status = nil
        loading = false
    }

    func load(_ ref: ThreadRef, forceFullRefresh: Bool = false) async {
        // Не держим старый запрос, если пользователь уже запустил обновление ещё раз.
        threadLoadTask?.cancel()
        threadLoadTask = nil
        derivedTask?.cancel()
        derivedTask = nil
        let request = loadGeneration.begin()
        let threadKey = API.shared.cacheStorageKey(board: ref.board, resource: String(ref.num))
            + (ref.isOffline ? ":offline" : ":online")
        if loadedThreadKey != threadKey {
            readProgressTask?.cancel()
            readProgressTask = nil
            threadLoadTask?.cancel()
            threadLoadTask = nil
            loadedThreadKey = threadKey
            boardCapabilitiesTask?.cancel()
            boardCapabilitiesTask = nil
            loadedCapabilitiesBoardKey = nil
            supportsReactions = false
            statusTask?.cancel()
            statusTask = nil
            posts = []
            mediaCount = 0
            mediaFiles = []
            postsRevision += 1
            lookup = PostLookup()
            error = nil
            status = nil
            notice = nil
            newCount = 0
            firstNew = nil
            restoreTarget = nil
            maxSeen = 0
            firstLoad = true
            showingCached = false
            gone = false
        }
        // Board capabilities are independent from a particular post refresh.
        // A same-thread refresh must not invalidate an in-flight capabilities lookup.
        let capabilitiesBoardKey = ref.isOffline || FourChan.isFour(ref.board) ? nil : ref.board
        if let capabilitiesBoardKey,
           loadedCapabilitiesBoardKey != capabilitiesBoardKey,
           boardCapabilitiesTask == nil {
            let expectedThreadKey = threadKey
            boardCapabilitiesTask = Task { [weak self] in
                let cached = await API.shared.cachedBoardsAsync(isFourChan: false)
                let boards: [Board]?
                if let cached { boards = cached } else { boards = await API.shared.boards() }
                guard !Task.isCancelled, let self,
                      self.loadedThreadKey == expectedThreadKey else { return }
                self.supportsReactions = boards?.first(where: { $0.id == capabilitiesBoardKey })?.enableLikes ?? false
                self.loadedCapabilitiesBoardKey = capabilitiesBoardKey
                self.boardCapabilitiesTask = nil
            }
        }

        loading = true
        defer {
            if loadGeneration.isCurrent(request) { loading = false }
        }

        // Скачанный тред — самостоятельная локальная копия. Не делаем даже
        // фонового запроса к сайту: исходный тред мог быть удалён.
        if ref.isOffline {
            let archived = await API.shared.cachedArchivedThreadAsync(board: ref.board, num: ref.num)
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            if let archived, !archived.isEmpty {
                await apply(archived, ref: ref, request: request)
                guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
                showingCached = true
                gone = false
                error = nil
                notice = nil
            } else {
                error = "Локальная копия треда не найдена или повреждена."
            }
            return
        }

        // Сначала показываем сохранённую копию, пока грузится свежая
        if posts.isEmpty {
            let cached = await API.shared.cachedThreadAsync(board: ref.board, num: ref.num)
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            if let cached {
                await apply(cached, ref: ref, request: request)
                guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
                showingCached = true
            }
        }

        do {
            let task = Task { try await API.shared.thread(board: ref.board, num: ref.num, forceFullRefresh: forceFullRefresh) }
            threadLoadTask = task
            let loaded = try await task.value
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            threadLoadTask = nil
            await apply(loaded, ref: ref, request: request)
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            showingCached = false
            gone = false
            notice = nil
            error = nil
        } catch {
            if loadGeneration.isCurrent(request) { threadLoadTask = nil }
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if error.isNotFound { gone = true }
            if posts.isEmpty {
                self.error = error.localizedDescription
            } else if showingCached {
                notice = error.isNotFound
                    ? "Тред удалён или утонул. Показана сохранённая копия."
                    : "Нет связи. Показана сохранённая копия."
            } else {
                notice = error.isNotFound
                    ? "Тред удалён или утонул. Показаны ранее загруженные сообщения."
                    : "Не удалось обновить тред: \(error.localizedDescription). Показаны ранее загруженные сообщения."
            }
        }
    }

    /// Посты приходят по возрастанию номера: бинарный поиск избавляет от
    /// создания временного массива всех непрочитанных сообщений при каждом обновлении.
    private func firstPostIndex(after number: Int, in posts: [Post]) -> Int {
        var lower = 0
        var upper = posts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if posts[middle].num <= number {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    private func apply(_ loaded: [Post], ref: ThreadRef, request: Int) async {
        let previousPosts = posts
        // Сравнение снимков, сбор медиа и построение индекса ответов всегда
        // выполняются вне MainActor. Даже средние треды могут содержать тяжёлый
        // HTML/медиа-массив, а переход назад не должен ждать эту работу на UI.
        let worker = Task.detached(priority: .userInitiated) { () -> ThreadDerivedData? in
            guard !Task.isCancelled else { return nil }
            let result = ThreadDerivedData(loaded: loaded, previous: previousPosts)
            return Task.isCancelled ? nil : result
        }
        derivedTask = worker
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if loadGeneration.isCurrent(request) { derivedTask = nil }
        guard let result else { return }
        let derived = result
        guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }

        let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num)
            ?? 0
        if derived.hasChanges {
            posts = loaded
            mediaFiles = derived.mediaFiles
            mediaCount = derived.mediaFiles.count
            postsRevision += 1
            lookup = derived.lookup
        }
        if lastRead > 0 {
            let firstFreshIndex = firstPostIndex(after: lastRead, in: loaded)
            newCount = loaded.count - firstFreshIndex
            firstNew = firstFreshIndex < loaded.count ? loaded[firstFreshIndex].num : nil
            if firstLoad, lastRead > (loaded.first?.num ?? 0) {
                restoreTarget = lastRead
            }
        } else {
            newCount = 0
            firstNew = nil
        }
        OpenThreadStore.shared.updateActivity(ref, posts: loaded)
        MyPosts.recordReplies(board: ref.board, threadNum: ref.num, posts: loaded)
        firstLoad = false
    }

    /// Запоминает, до какого поста дочитали.
    func markSeen(_ num: Int, ref: ThreadRef) {
        guard num > maxSeen else { return }
        maxSeen = num
        ReadStore.shared.setLastRead(board: ref.board, num: ref.num, post: num)
        scheduleReadProgressUpdate(ref: ref)
        if let f = firstNew, num >= f {
            firstNew = nil
            newCount = 0
        }
    }

    /// Сведения о непрочитанных ответах нужны вкладкам, но пересчитывать и
    /// публиковать их на каждый появившийся пост слишком дорого при прокрутке.
    /// Объединяем частые события в одно обновление после короткой паузы.
    private func scheduleReadProgressUpdate(ref: ThreadRef) {
        readProgressTask?.cancel()
        readProgressTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            OpenThreadStore.shared.updateReadProgress(ref, posts: self.posts)
            AppStore.shared.updateBookmarkActivity(ref, posts: self.posts)
            self.readProgressTask = nil
        }
    }

    func flushReadProgress(ref: ThreadRef) {
        readProgressTask?.cancel()
        readProgressTask = nil
        OpenThreadStore.shared.updateReadProgress(ref, posts: posts)
        AppStore.shared.updateBookmarkActivity(ref, posts: posts)
    }

    func toggleDownloadAll(ref: ThreadRef) {
        if isDownloading {
            downloadTask?.cancel()
            return
        }
        downloadTask = Task { [weak self] in
            guard let self else { return }
            await self.downloadAll(ref: ref)
            self.downloadTask = nil
        }
    }

    func downloadAll(ref: ThreadRef) async {
        guard !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false }

        // Отменяем таймер предыдущего сообщения: он не должен очистить прогресс загрузки.
        statusTask?.cancel()
        statusTask = nil
        status = nil

        let allFiles = posts.flatMap { $0.files }
        var seen = Set<String>()
        let files = allFiles.filter { seen.insert($0.id).inserted }
        guard !files.isEmpty else {
            await flash("В треде нет файлов")
            return
        }

        var seenURLs = Set<String>()
        let urls = files.compactMap { file -> URL? in
            guard let url = API.shared.url(file.path),
                  seenURLs.insert(url.absoluteString).inserted else { return nil }
            return url
        }
        let invalid = files.count - urls.count
        let result = await Downloader.saveBatchToDocuments(
            urls,
            folder: "\(ref.board)-\(ref.num)",
            maxConcurrent: 3
        ) { completed, total in
            self.status = "Скачиваю \(completed) из \(total)…"
        }

        if Task.isCancelled {
            await flash("Загрузка отменена. Успело сохраниться: \(result.saved)")
            return
        }
        let done = result.saved
        let failed = result.failed + invalid
        var message = "Готово: \(done) из \(files.count). Файлы → На iPhone → \(AppInfo.name)"
        if failed > 0 { message += " (ошибок: \(failed))" }
        await flash(message)
    }

    private func flash(_ text: String) async {
        statusTask?.cancel()
        status = text
        statusTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 6_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.status = nil
        }
    }
}