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
    @Published var loading = false
    @Published var error: String?
    @Published var status: String?
    @Published var lookup = PostLookup()
    @Published var newCount = 0
    @Published var firstNew: Int?
    @Published var notice: String?
    @Published private(set) var isDownloading = false
    @Published private(set) var isArchiving = false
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

    func load(_ ref: ThreadRef) async {
        // Не держим старый запрос, если пользователь уже запустил обновление ещё раз.
        threadLoadTask?.cancel()
        threadLoadTask = nil
        derivedTask?.cancel()
        derivedTask = nil
        let request = loadGeneration.begin()
        let threadKey = API.shared.cacheStorageKey(board: ref.board, resource: String(ref.num))
        if loadedThreadKey != threadKey {
            readProgressTask?.cancel()
            readProgressTask = nil
            threadLoadTask?.cancel()
            threadLoadTask = nil
            loadedThreadKey = threadKey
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
        loading = true
        defer {
            if loadGeneration.isCurrent(request) { loading = false }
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
            let task = Task { try await API.shared.thread(board: ref.board, num: ref.num) }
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
                notice = "Не удалось обновить тред: \(error.localizedDescription). Показаны ранее загруженные сообщения."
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
        let derived: ThreadDerivedData
        if loaded.count >= 100 {
            // Сравнение больших массивов, сбор медиа и построение индекса ответов
            // не должны занимать главный поток во время открытия длинного треда.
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
            derived = result
        } else {
            derived = ThreadDerivedData(loaded: loaded, previous: previousPosts)
        }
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
            self.readProgressTask = nil
        }
    }

    func flushReadProgress(ref: ThreadRef) {
        readProgressTask?.cancel()
        readProgressTask = nil
        OpenThreadStore.shared.updateReadProgress(ref, posts: posts)
    }

    func archiveOffline(ref: ThreadRef) async {
        guard !isArchiving else { return }
        isArchiving = true
        defer { isArchiving = false }
        do {
            let result = try await API.shared.archiveThread(board: ref.board, num: ref.num)
            OfflineArchiveStore.shared.add(ref)
            if result.missingFiles == 0 {
                await flash("Тред и все вложения сохранены офлайн (\(DiskCache.sizeText(result.bytes))).")
            } else {
                await flash("Тред сохранён, но не удалось загрузить вложений: \(result.missingFiles). Повторите сохранение для дозагрузки.")
            }
        } catch {
            await flash("Не удалось сохранить тред: \(error.localizedDescription)")
        }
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

struct ViewerState: Identifiable {
    let id = UUID()
    let files: [MediaFile]
    let index: Int
}

enum ThreadSheet: Identifiable {
    case branch(BranchNode)
    case gallery
    case compose(String)

    var id: String {
        switch self {
        case .branch(let n): return "branch-\(n.id)"
        case .gallery: return "gallery"
        case .compose: return "compose"
        }
    }
}

struct ThreadView: View {
    let ref: ThreadRef
    @StateObject private var vm = ThreadVM()
    @ObservedObject private var store = AppStore.shared
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("slowConnection") private var slow = false
    @AppStorage("hideTopBar") private var hideTopBar = true
    @AppStorage("expandThreads") private var expandThreads = false
    @State private var viewer: ViewerState?
    @State private var sheet: ThreadSheet?
    @State private var search = ""
    @State private var searchIndex = 0
    @State private var mediaOnly = false
    @State private var showFilteredPosts = false
    @AppStorage("readingDensity") private var readingDensity = 1
    @AppStorage("readingHideMedia") private var readingHideMedia = false
    @State private var position = 0
    @State private var translations: [Int: String] = [:]
    @State private var plans: [Int: [TPiece]] = [:]
    @State private var pendingRequests: [String: String] = [:]
    @State private var showTranslation = false
    @State private var transTrigger = 0
    @State private var pendingTranslationThread: String?
    @State private var transNote: String?
    @State private var scrubbing = false
    @State private var scrubIndex = 0
    @State private var searchDebounceTask: Task<Void, Never>?

    private var threadSearchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Поиск по тексту, автору и файлам", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Очистить поиск")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var translationKey: String { "\(ref.board)-\(ref.num)" }

    // Derived once when source data or filter settings change, not on every SwiftUI body pass.
    @State private var cachedVisiblePosts: [Post] = []
    @State private var visiblePostPositions: [Int: Int] = [:]
    @State private var filteredPostIDs: Set<Int> = []
    @State private var filterTask: Task<Void, Never>?
    @State private var filterGeneration = 0
    @State private var isFilteringPosts = false

    private var visiblePosts: [Post] { cachedVisiblePosts }

    private func setVisiblePosts(_ posts: [Post]) {
        cachedVisiblePosts = posts
        var positions: [Int: Int] = [:]
        positions.reserveCapacity(posts.count)
        for (index, post) in posts.enumerated() {
            positions[post.num] = index
        }
        visiblePostPositions = positions
    }

    private func rebuildVisiblePosts() {
        filterGeneration &+= 1
        let request = filterGeneration
        filterTask?.cancel()
        filterTask = nil

        let sourcePosts = vm.posts
        guard !sourcePosts.isEmpty else {
            isFilteringPosts = false
            filteredPostIDs = []
            setVisiblePosts([])
            return
        }
        isFilteringPosts = true

        // Снимок настроек передаём worker-у: массовая фильтрация длинного треда
        // не должна занимать главный поток и мешать прокрутке.
        let board = ref.board
        let hiddenWords = store.hiddenWords
        let hiddenThreads = store.hiddenThreads
        let exceptions = store.filterExceptions
        let rules = store.filterRules
        let includeHidden = showFilteredPosts
        let onlyMedia = mediaOnly
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)

        let worker = Task.detached(priority: .userInitiated) { () -> (posts: [Post], hiddenIDs: Set<Int>) in
            guard !Task.isCancelled else { return ([], []) }
            let evaluator = ContentFilterEvaluator(
                board: board,
                hiddenWords: hiddenWords,
                hiddenThreads: hiddenThreads,
                exceptions: exceptions,
                rules: rules
            )
            var hiddenIDs = Set<Int>()
            hiddenIDs.reserveCapacity(sourcePosts.count / 8)
            var base: [Post] = []
            base.reserveCapacity(sourcePosts.count)

            for post in sourcePosts {
                guard !Task.isCancelled else { return ([], []) }
                let hidden = evaluator.isHidden(post)
                if hidden { hiddenIDs.insert(post.num) }
                if includeHidden || !hidden {
                    if !onlyMedia || !post.files.isEmpty {
                        base.append(post)
                    }
                }
            }

            guard !Task.isCancelled else { return ([], []) }
            guard !query.isEmpty else { return (base, hiddenIDs) }

            var visible: [Post] = []
            visible.reserveCapacity(base.count)
            for post in base {
                guard !Task.isCancelled else { return ([], []) }
                let matches = post.plain.localizedCaseInsensitiveContains(query)
                    || post.subject.localizedCaseInsensitiveContains(query)
                    || post.name.localizedCaseInsensitiveContains(query)
                    || post.files.contains {
                        $0.path.localizedCaseInsensitiveContains(query)
                            || $0.id.localizedCaseInsensitiveContains(query)
                    }
                if matches { visible.append(post) }
            }
            return (visible, hiddenIDs)
        }

        filterTask = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, filterGeneration == request else { return }
            filteredPostIDs = result.hiddenIDs
            setVisiblePosts(result.posts)
            isFilteringPosts = false
            filterTask = nil
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    threadSearchField
                }
                .overlay(alignment: .bottomTrailing) {
                    if let f = vm.firstNew, vm.newCount > 0 {
                        Button {
                            withAnimation { proxy.scrollTo(f, anchor: .top) }
                        } label: {
                            Label("\(vm.newCount) новых", systemImage: "arrow.down")
                                .font(.footnote.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.thinMaterial, in: Capsule())
                        }
                        .padding(.leading)
                        .padding(.vertical)
                        .padding(.trailing, 44)
                    }
                }
                .overlay(alignment: .trailing) { scrubber(proxy) }
                .overlay(alignment: .bottomLeading) {
                    if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !visiblePosts.isEmpty {
                        HStack(spacing: 10) {
                            Text("\(min(searchIndex + 1, visiblePosts.count)) из \(visiblePosts.count)")
                                .font(.caption.monospacedDigit().bold())
                            Button { moveSearch(-1, proxy: proxy) } label: { Image(systemName: "chevron.up") }
                                .accessibilityLabel("Предыдущее совпадение")
                            Button { moveSearch(1, proxy: proxy) } label: { Image(systemName: "chevron.down") }
                                .accessibilityLabel("Следующее совпадение")
                        }
                        .buttonStyle(.bordered)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.leading, 14)
                        .padding(.bottom, 12)
                    }
                }
                .background {
                    if FourChan.isFour(ref.board) {
                        if #available(iOS 18.0, *) {
                            TranslateHost(
                                requests: pendingRequests,
                                trigger: transTrigger,
                                onResult: { result in
                                    guard FourChan.isFour(ref.board),
                                          pendingTranslationThread == translationKey else { return }
                                    for (num, pieces) in plans {
                                        translations[num] = TranslationPlan.assemble(pieces, num: num, results: result)
                                    }
                                    plans = [:]
                                    pendingRequests = [:]
                                    pendingTranslationThread = nil
                                    showTranslation = true
                                    transNote = nil
                                },
                                onFail: { message in
                                    guard pendingTranslationThread == translationKey else { return }
                                    AppLog.add("перевод", message)
                                    plans = [:]
                                    pendingRequests = [:]
                                    pendingTranslationThread = nil
                                    flashNote("Не удалось перевести: \(message)")
                                }
                            )
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        RefreshButton { await vm.load(ref) }
                    }
                    if !FourChan.isFour(ref.board) {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button {
                                sheet = .compose("")
                            } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .disabled(vm.gone)
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        Menu {
                            Button {
                                sheet = .gallery
                            } label: {
                                Label("Галерея (\(vm.mediaCount))", systemImage: "photo.on.rectangle")
                            }
                            .disabled(vm.mediaCount == 0)

                            Button {
                                mediaOnly.toggle()
                            } label: {
                                Label(
                                    mediaOnly ? "Показать весь тред" : "Только медиа",
                                    systemImage: mediaOnly ? "text.justify" : "photo.stack"
                                )
                            }

                            Picker("Плотность постов", selection: $readingDensity) {
                                Text("Компактно").tag(0)
                                Text("Обычно").tag(1)
                                Text("Подробно").tag(2)
                            }
                            Toggle(isOn: $readingHideMedia) {
                                Label("Скрывать медиа при чтении", systemImage: "eye.slash")
                            }
                            Toggle(isOn: $showFilteredPosts) {
                                Label("Показывать скрытые фильтрами", systemImage: "eye")
                            }

                            if FourChan.isFour(ref.board) {
                                Button {
                                    toggleTranslation()
                                } label: {
                                    Label(
                                        showTranslation ? "Показать оригинал" : "Перевести на русский",
                                        systemImage: "character.bubble"
                                    )
                                }
    
    
                            }

                            Button {
                                store.toggleBookmarkedThread(ref)
                            } label: {
                                Label(
                                    store.isBookmarkedThread(ref) ? "Убрать из закладок" : "Добавить в закладки",
                                    systemImage: store.isBookmarkedThread(ref) ? "bookmark.fill" : "bookmark"
                                )
                            }
                            Button {
                                store.toggleFavThread(ref)
                            } label: {
                                Label(
                                    store.isFavThread(ref) ? "Убрать из избранного" : "В избранное",
                                    systemImage: store.isFavThread(ref) ? "star.slash" : "star"
                                )
                            }

                            if let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num),
                               vm.posts.contains(where: { $0.num == lastRead }) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(lastRead, anchor: .top)
                                    }
                                } label: {
                                    Label("К последнему прочитанному", systemImage: "bookmark")
                                }
                            }

                            Button {
                                if let f = vm.posts.first { proxy.scrollTo(f.num, anchor: .top) }
                            } label: { Label("В начало", systemImage: "arrow.up.to.line") }

                            Button {
                                if let l = vm.posts.last { proxy.scrollTo(l.num, anchor: .bottom) }
                            } label: { Label("К последнему посту", systemImage: "arrow.down.to.line") }

                            Button {
                                Task { await vm.archiveOffline(ref: ref) }
                            } label: {
                                Label(
                                    vm.isArchiving ? "Сохраняю тред…" : "Сохранить тред офлайн",
                                    systemImage: "archivebox"
                                )
                            }
                            .disabled(vm.isArchiving || vm.posts.isEmpty)

                            Button {
                                vm.toggleDownloadAll(ref: ref)
                            } label: {
                                Label(
                                    vm.isDownloading ? "Отменить загрузку" : "Скачать все файлы",
                                    systemImage: vm.isDownloading ? "xmark.circle" : "square.and.arrow.down"
                                )
                            }
                            .disabled(vm.mediaCount == 0 && !vm.isDownloading)

                            if let url = API.shared.webURL(board: ref.board, num: ref.num) {
                                Link(destination: url) {
                                    Label("Открыть в браузере", systemImage: "safari")
                                }
                                ShareLink(item: url) {
                                    Label("Поделиться ссылкой", systemImage: "link")
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(ref.title.isEmpty ? "Тред №\(ref.num)" : ref.title)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Меню треда")
                    }
                }
                .task(id: "\(ref.board)-\(ref.num)") {
                    OpenThreadStore.shared.open(ref)
                    await start(proxy)
                }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        
        .onAppear { rebuildVisiblePosts() }
        .onChange(of: vm.postsRevision) { _ in rebuildVisiblePosts() }
        .onChange(of: store.filterRules) { _ in rebuildVisiblePosts() }
        .onChange(of: store.hiddenWords) { _ in rebuildVisiblePosts() }
        .onChange(of: store.hiddenThreads) { _ in rebuildVisiblePosts() }
        .onChange(of: store.filterExceptions) { _ in rebuildVisiblePosts() }
        .onChange(of: showFilteredPosts) { _ in rebuildVisiblePosts() }
        .onChange(of: mediaOnly) { _ in rebuildVisiblePosts() }
        .onChange(of: search) { _ in
            searchIndex = 0
            searchDebounceTask?.cancel()
            searchDebounceTask = Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: 180_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                rebuildVisiblePosts()
                searchDebounceTask = nil
            }
        }
        .refreshable { await vm.load(ref) }
        .onDisappear {
            scrubbing = false
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            filterGeneration &+= 1
            filterTask?.cancel()
            filterTask = nil
            isFilteringPosts = false
            vm.flushReadProgress(ref: ref)
            ReadStore.shared.flush()
            // Не оставляем незавершённый перевод жить после закрытия треда.
            plans = [:]
            pendingRequests = [:]
            pendingTranslationThread = nil
            transNote = nil
        }
        .onChange(of: ref.board) { _ in resetTranslation() }
        .onChange(of: ref.num) { _ in resetTranslation() }
        .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
        .sheet(item: $sheet) { s in
            switch s {
            case .branch(let node):
                BranchSheet(initial: node, lookup: vm.lookup)
            case .gallery:
                GalleryView(files: vm.mediaFiles, folder: "\(ref.board)-\(ref.num)")
            case .compose(let text):
                ComposeView(board: ref.board, thread: ref.num, initialText: text) { _ in
                    Task { await vm.load(ref) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let t = transNote {
                Text(t)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.bottom, 60)
            }
        }
        .overlay(alignment: .top) {
            if let n = vm.notice {
                Text(n)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 6)
            }
        }
        .overlay(alignment: .bottom) {
            if let s = vm.status {
                Text(s)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if vm.posts.isEmpty && vm.loading {
            ProgressView("Загрузка…")
        } else if vm.posts.isEmpty, let e = vm.error {
            VStack(spacing: 8) {
                ErrorView(text: e) { Task { await vm.load(ref) } }
                if let url = API.shared.webURL(board: ref.board, num: ref.num) {
                    Link("Открыть на сайте (там может быть архив)", destination: url)
                        .font(.footnote)
                }
            }
        } else if visiblePosts.isEmpty && isFilteringPosts {
            ProgressView("Применяю фильтры…")
        } else if visiblePosts.isEmpty {
            VStack(spacing: 8) {
                EmptyStateView(
                    icon: "line.3.horizontal.decrease.circle",
                    title: "Нет подходящих постов",
                    message: "Попробуйте изменить поиск или отключить фильтр «Только с медиа». Посты также могут скрываться правилами фильтрации."
                )
                Button("Сбросить поиск и фильтр") {
                    search = ""
                    mediaOnly = false
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
        } else {
            ScrollView(showsIndicators: visiblePosts.count <= 25) {
                LazyVStack(alignment: .leading, spacing: readingDensity == 0 ? 5 : (readingDensity == 2 ? 14 : 10)) {
                    ForEach(visiblePosts) { post in
                        let idx = visiblePostPositions[post.num] ?? 0
                        PostView(
                            post: post,
                            replyCount: vm.lookup.replies[post.num]?.count ?? 0,
                            lookup: vm.lookup,
                            mediaOnly: mediaOnly,
                            expand: expandThreads,
                            density: readingDensity,
                            hideMedia: readingHideMedia,
                            onOpen: { idx in openViewer(post: post, idx: idx) },
                            onReplies: { sheet = .branch(BranchNode(num: post.num, mode: .replies)) },
                            onLink: { sheet = .branch(BranchNode(num: $0, mode: .post)) },
                            onReply: FourChan.isFour(ref.board) ? nil : { sheet = .compose(">>\(post.num)\n") },
                            translated: FourChan.isFour(ref.board) && showTranslation ? translations[post.num] : nil,
                            mine: MyPosts.contains(board: ref.board, num: post.num),
                            toMine: post.refs.contains { MyPosts.contains(board: ref.board, num: $0) },
                            filtered: showFilteredPosts && filteredPostIDs.contains(post.num),
                            onAllowPost: { store.addFilterException(post, board: ref.board) },
                            onHideAuthor: {
                                let name = post.name.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty else { return }
                                let exists = store.filterRules.contains {
                                    $0.isEnabled && $0.field == .author
                                        && $0.board == ref.board
                                        && $0.pattern.caseInsensitiveCompare(name) == .orderedSame
                                }
                                if !exists {
                                    store.filterRules.append(ContentFilterRule(pattern: name, field: .author, board: ref.board))
                                }
                            }
                        )
                        .id(post.num)
                        .onAppear {
                            vm.markSeen(post.num, ref: ref)
                            if !scrubbing {
                                position = idx
                                ReadStore.shared.setScrollPosition(
                                    board: ref.board,
                                    num: ref.num,
                                    post: post.num
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .readableWidth()
                
                .background(TabBarAutoHide(navBar: hideTopBar, suspended: scrubbing))
            }
        }
    }

    // MARK: Перевод

    private func toggleTranslation() {
        guard FourChan.isFour(ref.board) else { return }
        if !plans.isEmpty && pendingTranslationThread == translationKey {
            flashNote("Перевод уже выполняется")
            return
        }
        if showTranslation {
            showTranslation = false
            return
        }
        guard #available(iOS 18.0, *) else {
            flashNote("Перевод работает на iOS 18 и новее")
            return
        }
        // Посты, которых ещё нет в переводе
        var newPlans: [Int: [TPiece]] = [:]
        var reqs: [String: String] = [:]
        for p in vm.posts where translations[p.num] == nil && !p.plain.isEmpty {
            let pieces = TranslationPlan.pieces(html: p.html)
            newPlans[p.num] = pieces
            reqs.merge(TranslationPlan.requests(num: p.num, pieces: pieces)) { a, _ in a }
        }
        if newPlans.isEmpty {
            if !translations.isEmpty { showTranslation = true }
            return
        }
        if reqs.isEmpty {
            // нечего переводить (только ссылки и числа)
            for (num, pieces) in newPlans {
                translations[num] = TranslationPlan.assemble(pieces, num: num, results: [:])
            }
            showTranslation = true
            return
        }
        plans = newPlans
        pendingRequests = reqs
        pendingTranslationThread = translationKey
        transNote = "Перевожу тред…"
        transTrigger += 1
    }

    private func resetTranslation() {
        translations = [:]
        plans = [:]
        pendingRequests = [:]
        pendingTranslationThread = nil
        showTranslation = false
        transNote = nil
    }

    private func flashNote(_ text: String) {
        transNote = text
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if transNote == text { transNote = nil }
        }
    }

    private func moveSearch(_ delta: Int, proxy: ScrollViewProxy) {
        let count = visiblePosts.count
        guard count > 0 else { return }
        searchIndex = (searchIndex + delta + count) % count
        let target = visiblePosts[searchIndex].num
        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .top) }
    }

    /// Бегунок у правого края для быстрой прокрутки больших тредов.
    @ViewBuilder
    private func scrubber(_ proxy: ScrollViewProxy) -> some View {
        let posts = visiblePosts
        if posts.count > 25 {
            GeometryReader { geo in
                let h = geo.size.height
                let thumbH: CGFloat = 44
                let idx = scrubbing ? min(scrubIndex, posts.count - 1) : min(position, posts.count - 1)
                let frac = CGFloat(idx) / CGFloat(max(posts.count - 1, 1))
                let y = frac * max(h - thumbH, 0)
                ZStack(alignment: .topTrailing) {
                    Capsule()
                        .fill(Color.secondary.opacity(scrubbing ? 0.9 : 0.4))
                        .frame(width: scrubbing ? 8 : 5, height: thumbH)
                        .padding(.trailing, 3)
                        .offset(y: y)
                        .allowsHitTesting(false)
                    if scrubbing {
                        Text("№ \(String(posts[idx].num))  ·  \(idx + 1) / \(posts.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .offset(x: -22, y: y + 8)
                            .allowsHitTesting(false)
                    }
                    Color.clear
                        .frame(width: 28, height: h)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    scrubbing = true
                                    let f = min(max((v.location.y - thumbH / 2) / max(h - thumbH, 1), 0), 1)
                                    let i = Int((f * CGFloat(posts.count - 1)).rounded())
                                    if i != scrubIndex {
                                        scrubIndex = i
                                    }
                                    if i != position {
                                        position = i
                                        proxy.scrollTo(posts[i].num, anchor: .top)
                                    }
                                }
                                .onEnded { _ in
                                    scrubbing = false
                                }
                        )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
    }

    /// Открывает просмотрщик по всем медиа треда, начиная с нажатого файла:
    /// когда файлы поста заканчиваются, листание идёт к следующему посту.
    private func openViewer(post: Post, idx: Int) {
        var all: [MediaFile] = []
        var start = idx
        for p in visiblePosts {
            if p.num == post.num { start = all.count + idx }
            all.append(contentsOf: p.files)
        }
        viewer = ViewerState(files: all, index: start)
    }

    /// Загрузка, возврат на место чтения и автообновление.
    private func start(_ proxy: ScrollViewProxy) async {
        let savedPosition = ref.targetPost
            ?? ReadStore.shared.scrollPosition(board: ref.board, num: ref.num)
        store.addHistory(ref)
        ReadStore.shared.visit(board: ref.board, num: ref.num)
        await vm.load(ref)
        // Если сохранённый пост удалили/скрыли при обновлении треда,
        // возвращаемся к ближайшему существующему посту, а не в начало.
        let restorePost = savedPosition.flatMap { saved in
            vm.posts.first(where: { $0.num == saved })?.num
                ?? vm.posts.filter { $0.num <= saved }.max(by: { $0.num < $1.num })?.num
                ?? vm.posts.first?.num
        } ?? vm.restoreTarget

        if let target = restorePost {
            try? await Task.sleep(nanoseconds: 350_000_000)
            proxy.scrollTo(target, anchor: .top)
        }

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled { break }
            if autoRefresh && !slow && !vm.gone { await vm.load(ref) }
        }
    }
}

struct PostView: View {
    let post: Post
    var replyCount: Int = 0
    var lookup: PostLookup? = nil
    var mediaOnly = false
    var expand = false
    var density = 1
    var hideMedia = false
    let onOpen: (Int) -> Void
    var onReplies: () -> Void = {}
    var onLink: (Int) -> Void = { _ in }
    var onReply: (() -> Void)? = nil
    var translated: String? = nil
    var mine = false
    var toMine = false
    var filtered = false
    var onAllowPost: (() -> Void)? = nil
    var onHideAuthor: (() -> Void)? = nil

    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("lightFont") private var lightFont = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("videoInline") private var videoInline = false
    @AppStorage("playerMuted") private var muted = false
    @AppStorage("muteVideosByDefault") private var muteVideosByDefault = false
    @State private var inlineMuted = false
    // читаются, чтобы дата в посте обновлялась после смены настроек
    @AppStorage("relativeTime") private var relativeTime = false
    @AppStorage("dateUS") private var dateUS = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @State private var revealed = false
    @State private var inlineIdx: Int?

    private func openFile(_ idx: Int, _ f: MediaFile) {
        if videoInline && f.kind == .video {
            inlineMuted = muteVideosByDefault || muted
            inlineIdx = idx
        } else {
            onOpen(idx)
        }
    }

    private var isOP: Bool { post.isOP || lookup?.firstNum == post.num }

    private var hasSpoiler: Bool { post.html.contains("spoiler") }

    var body: some View {
        VStack(alignment: .leading, spacing: density == 0 ? 5 : (density == 2 ? 12 : 8)) {
            HStack {
                HStack(spacing: 6) {
                    Text("№ \(String(post.num))")
                        .font(.caption.monospacedDigit())
                    if isOP {
                        Text("# OP")
                            .font(.caption.bold())
                            .foregroundStyle(Color.green)
                    }
                    if mine {
                        Text("# Вы")
                            .font(.caption.bold())
                            .foregroundStyle(Color.blue)
                    }
                    if toMine {
                        Text("→ вам")
                            .font(.caption.bold())
                            .foregroundStyle(Color.purple)
                    }
                    if filtered {
                        Text("Скрыт фильтром")
                            .font(.caption2.bold())
                            .foregroundStyle(Color.orange)
                    }
                }
                Spacer()
                if density != 0 {
                    Text(post.dateText)
                        .font(.caption)
                }
                if let reply = onReply {
                    Button(action: reply) {
                        Image(systemName: "arrowshape.turn.up.left")
                            .font(.caption)
                            .padding(.leading, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.secondary)

            if !post.subject.isEmpty && !mediaOnly {
                Text(post.subject).font(.headline)
            }

            if videoInline, let i = inlineIdx, post.files.indices.contains(i),
               let url = API.shared.url(post.files[i].path) {
                ZStack(alignment: .topTrailing) {
                    VideoPage(url: url, isActive: true, muted: inlineMuted)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    HStack(spacing: 8) {
                        Button { inlineMuted.toggle() } label: {
                            Image(systemName: inlineMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.footnote)
                                .padding(8)
                                .background(Color.black.opacity(0.6), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel(inlineMuted ? "Включить звук" : "Выключить звук")
                        Button { onOpen(i) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.footnote)
                                .padding(8)
                                .background(Color.black.opacity(0.6), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Открыть видео на весь экран")
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                }
            }

            if !post.files.isEmpty && !hideMedia {
                if expand && !disableMedia {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(post.files.enumerated()), id: \.element.id) { idx, f in
                            ExpandedMedia(file: f) { openFile(idx, f) }
                        }
                    }
                } else {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(
                                minimum: CGFloat(thumbSize) * (mediaOnly ? 1.6 : 0.9),
                                maximum: CGFloat(thumbSize) * (mediaOnly ? 2.4 : 1.4)
                            ),
                            spacing: 8
                        )],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(Array(post.files.enumerated()), id: \.element.id) { idx, f in
                            Thumb(file: f)
                                .contentShape(Rectangle())
                                .onTapGesture { openFile(idx, f) }
                        }
                    }
                }
            }

            if !post.plain.isEmpty && !mediaOnly {
                if translated != nil {
                    Text("перевод")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                SelectableText(
                    html: translated ?? post.html,
                    revealed: revealed,
                    hasSpoiler: translated == nil && hasSpoiler,
                    size: CGFloat(postFontSize) * bodyScale / 17,
                    light: lightFont,
                    onReveal: { revealed = true },
                    onLink: onLink
                )
            }

            if replyCount > 0 && !mediaOnly {
                HStack {
                    Spacer()
                    Button(action: onReplies) {
                        Text(repliesText(replyCount))
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(density == 0 ? 7 : (density == 2 ? 14 : 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button {
                UIPasteboard.general.string = ">>\(post.num)"
            } label: {
                Label("Копировать цитату >>\(post.num)", systemImage: "number")
            }
            Button {
                let content = [post.subject, post.plain].filter { !$0.isEmpty }.joined(separator: "\n")
                UIPasteboard.general.string = content
            } label: {
                Label("Копировать текст поста", systemImage: "doc.on.doc")
            }

            if let hideAuthor = onHideAuthor, !post.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(role: .destructive, action: hideAuthor) {
                    Label("Скрыть автора «\(post.name)»", systemImage: "person.crop.circle.badge.xmark")
                }
            }

            if filtered, let allowPost = onAllowPost {
                Button(action: allowPost) {
                    Label("Не скрывать этот пост", systemImage: "eye")
                }
            }
        }
    }
}

/// Картинка на всю ширину вместо миниатюры (режим «Раскрывать картинки»).
struct ExpandedMedia: View {
    let file: MediaFile
    let tap: () -> Void
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("blurThumbs") private var blur = false

    private var ratio: CGFloat {
        file.width > 0 && file.height > 0 ? CGFloat(file.width) / CGFloat(file.height) : 1
    }

    var body: some View {
        Group {
            if file.kind == .image, let url = API.shared.url(file.path) {
                RemoteImage(url: url, contentMode: .fit, maxPixelSize: 3072)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .blur(radius: blur ? 14 : 0)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Thumb(file: file, size: CGFloat(thumbSize))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
    }
}

/// «1 ответ», «2 ответа», «5 ответов».
func repliesText(_ n: Int) -> String {
    let last2 = n % 100
    let last = n % 10
    if last2 >= 11 && last2 <= 14 { return "\(n) ответов" }
    if last == 1 { return "\(n) ответ" }
    if last >= 2 && last <= 4 { return "\(n) ответа" }
    return "\(n) ответов"
}

/// Все файлы треда одной сеткой. Можно выбрать файлы и сохранить их в Фото.
private enum GalleryFilter: String, CaseIterable, Identifiable {
    case all, images, video, audio, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Все"
        case .images: return "Изображения и GIF"
        case .video: return "Видео"
        case .audio: return "Аудио"
        case .other: return "Другие"
        }
    }
}

struct GalleryView: View {
    let files: [MediaFile]
    let folder: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @State private var viewer: ViewerState?
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var status: String?
    @State private var saving = false
    @State private var filter: GalleryFilter = .all
    @AppStorage("expandGallery") private var expandGallery = false
    @AppStorage("disableMedia") private var disableMedia = false

    private var expand: Bool { expandGallery && !disableMedia }

    private var visibleFiles: [MediaFile] {
        switch filter {
        case .all: return files
        case .images: return files.filter { $0.kind == .image || $0.kind == .gif }
        case .video: return files.filter { $0.kind == .video || ($0.kind == .vlc && !["ogg", "opus", "flac"].contains($0.ext)) }
        case .audio: return files.filter { $0.kind == .audio || ($0.kind == .vlc && ["ogg", "opus", "flac"].contains($0.ext)) }
        case .other: return files.filter { $0.kind == .other }
        }
    }

    private func tapped(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) {
        if selecting {
            guard f.kind == .image || f.kind == .gif || f.kind == .video else { return }
            if selected.contains(f.id) { selected.remove(f.id) } else { selected.insert(f.id) }
        } else {
            viewer = ViewerState(files: visible, index: idx)
        }
    }

    @ViewBuilder
    private func cell(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) -> some View {
        Group {
            if expand {
                ExpandedMedia(file: f) { tapped(idx, f, visible: visible) }
            } else {
                Thumb(file: f)
                    .contentShape(Rectangle())
                    .onTapGesture { tapped(idx, f, visible: visible) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if selecting && (f.kind == .image || f.kind == .gif || f.kind == .video) {
                Image(systemName: selected.contains(f.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(f.id) ? Color.blue : Color.white)
                    .shadow(radius: 2)
                    .padding(5)
            }
        }
    }

    private var savable: [MediaFile] {
        files.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
    }

    var body: some View {
        let displayedFiles = visibleFiles
        let savableFiles = savable
        return NavigationStack {
            ScrollView {
                if displayedFiles.isEmpty {
                    EmptyStateView(
                        icon: "photo.on.rectangle.angled",
                        title: "Нет файлов этого типа",
                        message: "Выберите другой фильтр, чтобы посмотреть остальные вложения."
                    )
                    .frame(minHeight: 280)
                } else if expand {
                    LazyVStack(spacing: 8) {
                        ForEach(displayedFiles.indices, id: \.self) { idx in
                            cell(idx, displayedFiles[idx], visible: displayedFiles)
                        }
                    }
                    .padding(4)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize) * 0.8), spacing: 4)],
                        spacing: 4
                    ) {
                        ForEach(displayedFiles.indices, id: \.self) { idx in
                            cell(idx, displayedFiles[idx], visible: displayedFiles)
                        }
                    }
                    .padding(4)
                }
            }
            .navigationTitle(selecting ? "Выбрано: \(selected.count)" : "Файлы: \(displayedFiles.count) / \(files.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if selecting {
                        Button("Отмена") { selecting = false; selected = [] }
                    } else {
                        Menu {
                            Button { selecting = true } label: {
                                Label("Выбрать файлы", systemImage: "checkmark.circle")
                            }
                            Button {
                                Task { await save(savableFiles) }
                            } label: {
                                Label("Все в Фото (\(savableFiles.count))", systemImage: "square.and.arrow.down.on.square")
                            }
                            .disabled(savableFiles.isEmpty || saving)
                            Button {
                                Task { await saveToFiles(savableFiles) }
                            } label: {
                                Label("Все в Файлы (\(savable.count))", systemImage: "folder")
                            }
                            .disabled(savable.isEmpty || saving)
                        } label: {
                            Text("Сохранить")
                        }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Тип файлов", selection: $filter) {
                            ForEach(GalleryFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if selecting {
                        Button("Все") { selected = Set(visibleFiles.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }.map { $0.id }) }
                        Spacer()
                        Button("В Файлы (\(selected.count))") {
                            let picked = visibleFiles.filter { selected.contains($0.id) }
                            Task { await saveToFiles(picked) }
                        }
                        .disabled(selected.isEmpty || saving)
                        Button("В Фото (\(selected.count))") {
                            let picked = visibleFiles.filter { selected.contains($0.id) }
                            Task { await save(picked) }
                        }
                        .disabled(selected.isEmpty || saving)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let s = status {
                    Text(s)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.bottom, 60)
                        .padding(.horizontal)
                }
            }
            .onChange(of: filter) { _ in selected = [] }
            .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
        }
    }

    private func save(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Фото попадают картинки, GIF и mp4/mov")
            return
        }
        saving = true
        defer { saving = false }
        var done = 0
        var failed = 0
        var denied = false
        for f in items {
            status = "Сохраняю \(done + failed + 1) из \(items.count)…"
            guard let remoteURL = API.shared.url(f.path) else { failed += 1; continue }
            let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            do {
                try await Downloader.saveToPhotos(url, kind: f.kind, fileName: f.name)
                done += 1
            } catch SaveError.denied {
                denied = true
                break
            } catch {
                failed += 1
            }
        }
        if denied {
            await flash("Нет доступа к Фото. Разрешите добавление в Настройки → \(AppInfo.name) → Фото.")
            return
        }
        selecting = false
        selected = []
        var text = "В Фото сохранено: \(done) из \(items.count)"
        if failed > 0 { text += " (ошибок: \(failed))" }
        await flash(text)
    }

    private func saveToFiles(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Файлы попадают картинки, GIF и mp4/mov")
            return
        }

        saving = true
        defer { saving = false }
        let downloads = items.compactMap { file -> (url: URL, name: String)? in
            guard let remoteURL = API.shared.url(file.path) else { return nil }
            let localURL = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            return (localURL, file.name)
        }
        let urls = downloads.map(\.url)
        let names = downloads.map(\.name)
        let invalid = items.count - urls.count
        let result = await Downloader.saveBatchToDocuments(
            urls,
            folder: folder,
            maxConcurrent: 3,
            fileNames: names
        ) { completed, total in
            status = "Сохраняю в Файлы \(completed) из \(total)…"
        }

        selecting = false
        selected = []
        let failed = result.failed + invalid
        var message = "В Файлы сохранено: \(result.saved) из \(items.count)"
        if failed > 0 { message += " (ошибок: \(failed))" }
        await flash(message)
    }

    private func flash(_ text: String) async {
        status = text
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        status = nil
    }
}
