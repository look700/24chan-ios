import SwiftUI

private struct MediaLibraryThreadRequest: Sendable {
    let board: String
    let number: Int
    let title: String
    let isDownloaded: Bool
    let isBookmarked: Bool
    let isInCollection: Bool
    let isInHistory: Bool
    let isOpen: Bool
}

private struct MediaLibraryArchiveRequest: Sendable {
    let board: String
    let number: Int
    let title: String
}

private struct MediaLibraryScannedFile: Sendable {
    let id: String
    let file: MediaFile
    let source: MediaLibrarySource
    let localURL: URL?
}

struct MediaLibrarySource: Hashable, Identifiable, Sendable {
    let board: String
    let threadNumber: Int
    let threadTitle: String
    let postNumber: Int
    let timestamp: Int
    let isDownloaded: Bool
    let isBookmarked: Bool
    let isInCollection: Bool
    let isInHistory: Bool
    let isOpen: Bool

    var id: String { "\(board)/\(threadNumber)/\(postNumber)" }
    var sourcePriority: Int {
        if isDownloaded { return 0 }
        if isBookmarked { return 1 }
        if isInCollection { return 2 }
        if isInHistory { return 3 }
        if isOpen { return 4 }
        return 5
    }
}

struct MediaLibraryItem: Identifiable, Sendable {
    let id: String
    let file: MediaFile
    var sources: [MediaLibrarySource]
    var lastTimestamp: Int
    var hasOfflineCopy: Bool
    /// Локальный оригинал офлайн-архива или фактически закэшированное изображение.
    var cachedURL: URL?
}

@MainActor
final class MediaLibraryIndex: ObservableObject {
    @Published private(set) var downloadedItems: [MediaLibraryItem] = []
    @Published private(set) var cachedItems: [MediaLibraryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var indexedThreadCount = 0
    @Published private(set) var totalThreadCount = 0
    @Published private(set) var lastUpdated: Date?

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        indexedThreadCount = 0
        defer { isLoading = false }

        let threadRequests = SavedThreadLibrary.snapshot().records.map {
            MediaLibraryThreadRequest(
                board: $0.board,
                number: $0.number,
                title: $0.title,
                isDownloaded: $0.isDownloaded,
                isBookmarked: $0.isBookmarked,
                isInCollection: $0.isInCollection,
                isInHistory: $0.isInHistory,
                isOpen: $0.isOpen
            )
        }
        let archiveRequests = OfflineArchiveStore.shared.entries.map {
            MediaLibraryArchiveRequest(board: $0.board, number: $0.num, title: $0.title)
        }
        totalThreadCount = threadRequests.count + archiveRequests.count

        var downloaded: [String: MediaLibraryItem] = [:]
        var cached: [String: MediaLibraryItem] = [:]
        var processed = 0

        // Вкладка «Скачанные треды» строится только по постоянным архивам.
        // JSON и проверка наличия вложений читаются на ограниченном числе worker-задач,
        // чтобы тысячи файлов не блокировали главный поток при открытии медиатеки.
        for start in stride(from: 0, to: archiveRequests.count, by: 4) {
            guard !Task.isCancelled else { return }
            let batch = Array(archiveRequests[start..<min(start + 4, archiveRequests.count)])
            let results = await withTaskGroup(of: (MediaLibraryArchiveRequest, [MediaLibraryScannedFile]).self) { group in
                for request in batch {
                    group.addTask {
                        guard let posts = await API.shared.cachedArchivedThreadAsync(
                            board: request.board,
                            num: request.number
                        ) else { return (request, []) }

                        let scanned = posts.flatMap { post in
                            post.files.compactMap { file -> MediaLibraryScannedFile? in
                                guard MediaLibraryStoragePolicy.includesDownloadedMedia(kind: file.kind, hasArchiveEntry: true),
                                      let url = API.shared.url(file.path) else { return nil }
                                let source = MediaLibrarySource(
                                    board: request.board,
                                    threadNumber: request.number,
                                    threadTitle: request.title,
                                    postNumber: post.num,
                                    timestamp: post.timestamp,
                                    isDownloaded: true,
                                    isBookmarked: false,
                                    isInCollection: false,
                                    isInHistory: false,
                                    isOpen: false
                                )
                                return MediaLibraryScannedFile(
                                    id: url.absoluteString,
                                    file: file,
                                    source: source,
                                    localURL: DiskCache.localURL("archiveMedia", key: url.absoluteString)
                                )
                            }
                        }
                        return (request, scanned)
                    }
                }
                var values: [(MediaLibraryArchiveRequest, [MediaLibraryScannedFile])] = []
                for await value in group { values.append(value) }
                return values
            }

            for (_, scanned) in results {
                processed += 1
                for value in scanned {
                    let key = value.id
                    var item = downloaded[key] ?? MediaLibraryItem(
                        id: key,
                        file: value.file,
                        sources: [],
                        lastTimestamp: 0,
                        hasOfflineCopy: false,
                        cachedURL: nil
                    )
                    if !item.sources.contains(where: { $0.id == value.source.id }) {
                        item.sources.append(value.source)
                    }
                    item.lastTimestamp = max(item.lastTimestamp, value.source.timestamp)
                    item.hasOfflineCopy = item.hasOfflineCopy || value.localURL != nil
                    item.cachedURL = item.cachedURL ?? value.localURL
                    downloaded[key] = item
                }
            }
            indexedThreadCount = processed
        }

        // Вкладка «Кэш» включает только изображения с реальными файлами в img-кэше.
        // Сканирование URL и файловой системы выполняется в worker-задачах, максимум по 4 треда.
        for start in stride(from: 0, to: threadRequests.count, by: 4) {
            guard !Task.isCancelled else { return }
            let batch = Array(threadRequests[start..<min(start + 4, threadRequests.count)])
            let results = await withTaskGroup(of: (MediaLibraryThreadRequest, [MediaLibraryScannedFile]).self) { group in
                for request in batch {
                    group.addTask {
                        guard let posts = await API.shared.cachedThreadAsync(
                            board: request.board,
                            num: request.number
                        ) else { return (request, []) }

                        let scanned = posts.flatMap { post in
                            post.files.compactMap { file -> MediaLibraryScannedFile? in
                                guard let url = API.shared.url(file.path) else { return nil }
                                let key = url.absoluteString
                                // Архивные вложения относятся к отдельному разделу.
                                let offlineURL = DiskCache.localURL("archiveMedia", key: key)
                                let originalCache = DiskCache.localURL("img", key: key)
                                guard MediaLibraryStoragePolicy.includesCachedMedia(
                                    kind: file.kind,
                                    hasOriginalCache: originalCache != nil,
                                    hasOfflineArchive: offlineURL != nil
                                ), let localURL = originalCache else { return nil }

                                let source = MediaLibrarySource(
                                    board: request.board,
                                    threadNumber: request.number,
                                    threadTitle: request.title,
                                    postNumber: post.num,
                                    timestamp: post.timestamp,
                                    isDownloaded: request.isDownloaded,
                                    isBookmarked: request.isBookmarked,
                                    isInCollection: request.isInCollection,
                                    isInHistory: request.isInHistory,
                                    isOpen: request.isOpen
                                )
                                return MediaLibraryScannedFile(
                                    id: key,
                                    file: file,
                                    source: source,
                                    localURL: localURL
                                )
                            }
                        }
                        return (request, scanned)
                    }
                }
                var values: [(MediaLibraryThreadRequest, [MediaLibraryScannedFile])] = []
                for await value in group { values.append(value) }
                return values
            }

            for (_, scanned) in results {
                processed += 1
                for value in scanned {
                    let key = value.id
                    var item = cached[key] ?? MediaLibraryItem(
                        id: key,
                        file: value.file,
                        sources: [],
                        lastTimestamp: 0,
                        hasOfflineCopy: false,
                        cachedURL: value.localURL
                    )
                    if !item.sources.contains(where: { $0.id == value.source.id }) {
                        item.sources.append(value.source)
                    }
                    item.lastTimestamp = max(item.lastTimestamp, value.source.timestamp)
                    item.cachedURL = item.cachedURL ?? value.localURL
                    cached[key] = item
                }
            }
            indexedThreadCount = processed
        }

        guard !Task.isCancelled else { return }
        func ordered(_ values: Dictionary<String, MediaLibraryItem>) -> [MediaLibraryItem] {
            values.values.sorted {
                if $0.lastTimestamp != $1.lastTimestamp {
                    return $0.lastTimestamp > $1.lastTimestamp
                }
                let order = $0.file.name.localizedCaseInsensitiveCompare($1.file.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
        downloadedItems = ordered(downloaded)
        cachedItems = ordered(cached)
        lastUpdated = Date()
    }
}

enum MediaLibrarySection: String, CaseIterable, Identifiable {
    case saved, downloadedThreads, cache
    var id: String { rawValue }

    var title: String {
        switch self {
        case .saved: return "Скачанные"
        case .downloadedThreads: return "Скачанные треды"
        case .cache: return "Кэш"
        }
    }
}

private enum MediaLibraryFilter: String, CaseIterable, Identifiable {
    case all, images, videos, audio, other, favorites
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Все типы"
        case .images: return "Изображения"
        case .videos: return "Видео"
        case .audio: return "Аудио"
        case .other: return "Другие"
        case .favorites: return "Избранное"
        }
    }

    func includes(_ file: MediaFile) -> Bool {
        switch self {
        case .all, .favorites: return true
        case .images: return file.kind == .image || file.kind == .gif
        case .videos: return file.kind == .video || file.kind == .vlc
        case .audio: return file.kind == .audio
        case .other: return file.kind == .other
        }
    }
}

enum MediaLibrarySort: String, CaseIterable, Identifiable {
    case newest, oldest, largest, name, source
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: return "Сначала новые"
        case .oldest: return "Сначала старые"
        case .largest: return "Сначала большие"
        case .name: return "По имени"
        case .source: return "По источнику"
        }
    }
}

private struct MediaLibraryThreadDestination: Identifiable {
    let ref: ThreadRef
    var id: String { "\(ref.board)/\(ref.num)/\(ref.targetPost ?? 0)" }
}

private enum MediaLibrarySheet: Identifiable {
    case thread(MediaLibraryThreadDestination)
    case detail(MediaLibraryItem)

    var id: String {
        switch self {
        case .thread(let destination): return "thread-\(destination.id)"
        case .detail(let item): return "media-\(item.id)"
        }
    }
}

struct MediaLibraryView: View {
    @Environment(\.readerAppearance) private var appearance
    @Environment(\.isActiveAppTab) private var isActiveAppTab
    @StateObject private var index = MediaLibraryIndex()
    @ObservedObject private var savedMedia = SavedMediaStore.shared
    @State private var section: MediaLibrarySection = .saved
    @State private var searchText = ""
    @State private var filter: MediaLibraryFilter = .all
    @State private var selectedBoard = ""
    @AppStorage("mediaLibraryShowSaved") private var showSavedSection = true
    @AppStorage("mediaLibraryShowDownloadedThreads") private var showDownloadedThreadsSection = true
    @AppStorage("mediaLibraryShowCache") private var showCacheSection = true
    @AppStorage("mediaLibraryRememberLastSection") private var rememberLastSection = true
    @AppStorage("mediaLibraryDefaultSection") private var defaultSectionRaw = "saved"
    @AppStorage("mediaLibraryLastSection") private var lastSectionRaw = "saved"
    @AppStorage("mediaLibraryDefaultSort") private var defaultSortRaw = "newest"
    @AppStorage("mediaLibraryGridSize") private var gridSize = 112.0
    @AppStorage("mediaLibraryShowFileNames") private var showFileNames = true
    @AppStorage("mediaLibraryShowSourceInfo") private var showSourceInfo = true
    @State private var favorites = Set(UserDefaults.standard.stringArray(forKey: "mediaLibraryFavorites") ?? [])
    @State private var sheet: MediaLibrarySheet?
    @State private var pendingRemoval: SavedMediaEntry?
    // Файловый менеджер «Скачанных»
    @State private var savedFolderID: String?
    @State private var savedSelecting = false
    @State private var savedSelection = Set<String>()
    @State private var folderPick: SavedFolderPickRequest?
    @State private var savedPrompt: SavedPrompt?
    @State private var promptText = ""
    @State private var pendingFolderDeletion: SavedMediaFolder?
    @State private var pendingBulkRemoval = false
    @AppStorage("disableMedia") private var disableMedia = false

    private var visibleSections: [MediaLibrarySection] {
        MediaLibrarySection.allCases.filter { section in
            switch section {
            case .saved: return showSavedSection
            case .downloadedThreads: return showDownloadedThreadsSection
            case .cache: return showCacheSection
            }
        }
    }

    private var sort: MediaLibrarySort {
        MediaLibrarySort(rawValue: defaultSortRaw) ?? .newest
    }

    private var sortSelection: Binding<MediaLibrarySort> {
        Binding(
            get: { sort },
            set: { defaultSortRaw = $0.rawValue }
        )
    }

    private func normalizeVisibleSections() {
        if !showSavedSection && !showDownloadedThreadsSection && !showCacheSection {
            showSavedSection = true
        }
        if !visibleSections.contains(where: { $0.rawValue == defaultSectionRaw }) {
            defaultSectionRaw = visibleSections.first?.rawValue ?? MediaLibrarySection.saved.rawValue
        }
    }

    private func preferredInitialSection() -> MediaLibrarySection {
        normalizeVisibleSections()
        let preferred = rememberLastSection ? lastSectionRaw : defaultSectionRaw
        return visibleSections.first(where: { $0.rawValue == preferred })
            ?? visibleSections.first
            ?? .saved
    }

    private func ensureVisibleSection() {
        normalizeVisibleSections()
        guard !visibleSections.contains(section) else { return }
        section = preferredInitialSection()
    }

    private func namePrecedes(_ lhs: MediaLibraryItem, _ rhs: MediaLibraryItem) -> Bool {
        let order = lhs.file.name.localizedCaseInsensitiveCompare(rhs.file.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private var indexedSource: [MediaLibraryItem] {
        section == .downloadedThreads ? index.downloadedItems : index.cachedItems
    }

    private var visibleItems: [MediaLibraryItem] {
        var result = indexedSource.filter { item in
            filter.includes(item.file)
                && (filter != .favorites || favorites.contains(item.id))
                && (selectedBoard.isEmpty || item.sources.contains { $0.board == selectedBoard })
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { item in
                item.file.name.localizedCaseInsensitiveContains(query)
                    || item.sources.contains {
                        $0.board.localizedCaseInsensitiveContains(query)
                            || $0.threadTitle.localizedCaseInsensitiveContains(query)
                            || String($0.threadNumber).contains(query)
                            || String($0.postNumber).contains(query)
                    }
            }
        }

        switch sort {
        case .newest:
            result.sort {
                if $0.lastTimestamp != $1.lastTimestamp { return $0.lastTimestamp > $1.lastTimestamp }
                return namePrecedes($0, $1)
            }
        case .oldest:
            result.sort {
                let lhs = $0.lastTimestamp == 0 ? Int.max : $0.lastTimestamp
                let rhs = $1.lastTimestamp == 0 ? Int.max : $1.lastTimestamp
                if lhs != rhs { return lhs < rhs }
                return namePrecedes($0, $1)
            }
        case .largest:
            result.sort {
                if $0.file.size != $1.file.size { return $0.file.size > $1.file.size }
                return namePrecedes($0, $1)
            }
        case .name:
            result.sort(by: namePrecedes)
        case .source:
            result.sort {
                let left = $0.sources.map(\.sourcePriority).min() ?? Int.max
                let right = $1.sources.map(\.sourcePriority).min() ?? Int.max
                if left != right { return left < right }
                if $0.lastTimestamp != $1.lastTimestamp { return $0.lastTimestamp > $1.lastTimestamp }
                return namePrecedes($0, $1)
            }
        }
        return result
    }

    /// Папки показываются только при обычном просмотре; поиск и фильтры ищут по всем файлам.
    private var isBrowsingSavedFolders: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && filter == .all && selectedBoard.isEmpty
    }

    private var visibleSavedFolders: [SavedMediaFolder] {
        isBrowsingSavedFolders ? savedMedia.subfolders(in: savedFolderID) : []
    }

    private var visibleSavedItems: [SavedMediaEntry] {
        var result = savedMedia.entries.filter { entry in
            filter.includes(entry.file)
                && (filter != .favorites || favorites.contains(entry.id))
                && (selectedBoard.isEmpty || entry.board == selectedBoard)
                && (!isBrowsingSavedFolders || entry.folderID == savedFolderID)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { entry in
                entry.displayName.localizedCaseInsensitiveContains(query)
                    || entry.name.localizedCaseInsensitiveContains(query)
                    || (entry.board?.localizedCaseInsensitiveContains(query) ?? false)
                    || (entry.threadTitle?.localizedCaseInsensitiveContains(query) ?? false)
                    || (entry.threadNumber.map { String($0).contains(query) } ?? false)
                    || (entry.postNumber.map { String($0).contains(query) } ?? false)
            }
        }
        switch sort {
        case .newest, .source:
            result.sort { $0.savedAt > $1.savedAt }
        case .oldest:
            result.sort { $0.savedAt < $1.savedAt }
        case .largest:
            result.sort { $0.file.size > $1.file.size }
        case .name:
            result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return result
    }

    private var availableBoards: [String] {
        let values: [String]
        if section == .saved {
            values = savedMedia.entries.compactMap(\.board)
        } else {
            values = indexedSource.flatMap { $0.sources.map(\.board) }
        }
        return Array(Set(values)).sorted {
            displayBoard($0).localizedStandardCompare(displayBoard($1)) == .orderedAscending
        }
    }

    private var searchPrompt: String {
        switch section {
        case .saved: return "Имя файла, доска или тред"
        case .downloadedThreads: return "Файл, доска или номер треда"
        case .cache: return "Имя файла, доска или номер треда"
        }
    }

    var embedsInNavigationStack = true
    @State private var navigationPath = NavigationPath()

    var body: some View {
        if embedsInNavigationStack {
            NavigationStack(path: $navigationPath) {
                libraryContent
                    .onReceive(NotificationCenter.default.publisher(for: .chan24TabReselected)) { notification in
                        guard notification.object as? String == AppTab.media.rawValue else { return }
                        navigationPath = NavigationPath()
                    }
            }
        } else {
            libraryContent
        }
    }

    private var libraryContent: some View {
        VStack(spacing: 0) {
            if visibleSections.count > 1 {
                Picker("Раздел медиатеки", selection: $section) {
                    ForEach(visibleSections) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)
            }

            if section == .saved {
                savedContent
            } else {
                indexedContent
            }
        }
        .navigationTitle("Медиатека")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: searchPrompt)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    Picker("Тип файла", selection: $filter) {
                        ForEach(MediaLibraryFilter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    if !availableBoards.isEmpty {
                        Picker("Доска", selection: $selectedBoard) {
                            Text("Все доски").tag("")
                            ForEach(availableBoards, id: \.self) { board in
                                Text("/\(board)/").tag(board)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Фильтры медиатеки")
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Сортировка", selection: sortSelection) {
                        ForEach(MediaLibrarySort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                if section == .saved {
                    Button {
                        promptText = ""
                        savedPrompt = .newFolder(parent: savedFolderID)
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("Новая папка")
                    Button {
                        savedSelecting.toggle()
                        savedSelection = []
                    } label: {
                        Image(systemName: savedSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .accessibilityLabel(savedSelecting ? "Завершить выбор" : "Выбрать файлы")
                }
                if section != .saved {
                    Button {
                        Task { await index.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(index.isLoading)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                if section == .saved {
                    Text("Сохранено: \(savedMedia.entries.count)")
                } else if index.isLoading {
                    ProgressView().controlSize(.small)
                    Text("Проверено тредов: \(index.indexedThreadCount) из \(index.totalThreadCount)")
                } else {
                    Text("Файлов: \(indexedSource.count)")
                }
                Spacer()
                if section != .saved, let lastUpdated = index.lastUpdated {
                    Text("Обновлено: \(lastUpdated.formatted(date: .omitted, time: .shortened))")
                }
            }
            .font(.caption)
            .foregroundStyle(appearance.palette.secondaryText)
            .padding(.horizontal)
            .padding(.vertical, 7)
            .background(appearance.palette.barSurface)
        }
        .sheet(item: $sheet) { destination in
            Group {
                switch destination {
                case .thread(let thread):
                    MediaLibraryThreadSheet(ref: thread.ref)
                case .detail(let item):
                    MediaLibraryDetailSheet(item: item) { source in
                        sheet = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            sheet = .thread(MediaLibraryThreadDestination(
                                ref: ThreadRef(
                                    board: source.board,
                                    num: source.threadNumber,
                                    title: source.threadTitle,
                                    targetPost: source.postNumber,
                                    isOffline: source.isDownloaded
                                )
                            ))
                        }
                    }
                }
            }
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            "Удалить файл из скачанных медиа?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let entry = pendingRemoval {
                    pendingRemoval = nil
                    savedMedia.remove(entry)
                }
            }
            Button("Отмена", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Будет удалена только отдельная копия в медиатеке. Исходный тред и его офлайн-архив не затрагиваются.")
        }
        .sheet(item: $folderPick) { request in
            SavedFolderPicker(request: request) { target in
                applyFolderPick(request, target: target)
            }
        }
        .alert(savedPromptTitle, isPresented: Binding(
            get: { savedPrompt != nil },
            set: { if !$0 { savedPrompt = nil } }
        )) {
            TextField("Название", text: $promptText)
            Button("Готово") { applySavedPrompt() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog(
            "Удалить папку «\(pendingFolderDeletion?.name ?? "")»?",
            isPresented: Binding(
                get: { pendingFolderDeletion != nil },
                set: { if !$0 { pendingFolderDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить папку", role: .destructive) {
                if let folder = pendingFolderDeletion {
                    if savedFolderID == folder.id { savedFolderID = folder.parentID }
                    savedMedia.deleteFolder(folder.id)
                }
                pendingFolderDeletion = nil
            }
            Button("Отмена", role: .cancel) { pendingFolderDeletion = nil }
        } message: {
            Text("Файлы не удаляются: они переедут на уровень выше.")
        }
        .confirmationDialog(
            "Удалить выбранные файлы (\(savedSelection.count))?",
            isPresented: $pendingBulkRemoval,
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                let ids = savedSelection
                for entry in savedMedia.entries where ids.contains(entry.id) { savedMedia.remove(entry) }
                savedSelection = []
                savedSelecting = false
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут удалены только копии в «Скачанных». Исходные треды не затрагиваются.")
        }
        .onChange(of: savedMedia.folders) { _ in
            if let id = savedFolderID, savedMedia.folder(id) == nil { savedFolderID = nil }
        }
        .onChange(of: section) { _ in
            savedSelecting = false
            savedSelection = []
        }
        .onAppear {
            ensureVisibleSection()
            section = preferredInitialSection()
        }
        .onChange(of: showSavedSection) { _ in ensureVisibleSection() }
        .onChange(of: showDownloadedThreadsSection) { _ in ensureVisibleSection() }
        .onChange(of: showCacheSection) { _ in ensureVisibleSection() }
        .onChange(of: section) { nextSection in
            searchText = ""
            filter = .all
            selectedBoard = ""
            if rememberLastSection {
                lastSectionRaw = nextSection.rawValue
            }
            if nextSection != .saved && index.lastUpdated == nil {
                Task { await index.refresh() }
            }
        }
        .task {
            await savedMedia.reconcileMissingFiles()
            if section != .saved && index.lastUpdated == nil {
                await index.refresh()
            }
        }
        .background(appearance.palette.canvas.ignoresSafeArea())
        .background(TabBarAutoHide(suspended: !isActiveAppTab).id(section.rawValue))
    }

    private var savedContent: some View {
        VStack(spacing: 0) {
            if isBrowsingSavedFolders && (savedFolderID != nil || !savedMedia.folders.isEmpty) {
                SavedFolderBreadcrumbs(currentID: savedFolderID) { target in
                    savedFolderID = target
                    savedSelection = []
                }
            }
            if visibleSavedItems.isEmpty && visibleSavedFolders.isEmpty {
                EmptyStateView(
                    icon: savedFolderID != nil && isBrowsingSavedFolders ? "folder" : "arrow.down.circle",
                    title: savedMedia.entries.isEmpty && savedMedia.folders.isEmpty
                        ? "Пока ничего не скачано"
                        : (savedFolderID != nil && isBrowsingSavedFolders ? "Папка пуста" : "Ничего не найдено"),
                    message: savedMedia.entries.isEmpty && savedMedia.folders.isEmpty
                        ? "Сохраняй отдельные файлы кнопкой «В медиа» в просмотрщике или галерее. Здесь их можно разложить по папкам."
                        : (savedFolderID != nil && isBrowsingSavedFolders
                            ? "Перенеси сюда файлы через «Выбрать» или контекстное меню файла."
                            : "Измени поиск или фильтры.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(gridSize)), spacing: appearance.metrics.catalogGridSpacing)], spacing: appearance.metrics.catalogGridSpacing) {
                        ForEach(visibleSavedFolders) { folder in
                            savedFolderCell(folder)
                        }
                        ForEach(visibleSavedItems) { entry in
                            savedMediaCell(entry, displayed: visibleSavedItems)
                        }
                    }
                    .padding(8)
                }
                .refreshable { await refreshFromPull() }
            }
            if savedSelecting { savedSelectionBar }
        }
    }

    private func savedFolderCell(_ folder: SavedMediaFolder) -> some View {
        Button {
            savedFolderID = folder.id
            savedSelection = []
        } label: {
            SavedFolderTile(
                folder: folder,
                fileCount: savedMedia.entryCount(in: folder.id),
                subfolderCount: savedMedia.subfolders(in: folder.id).count,
                height: CGFloat(gridSize) * 0.8
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                promptText = folder.name
                savedPrompt = .renameFolder(folder)
            } label: { Label("Переименовать", systemImage: "pencil") }
            Button {
                folderPick = SavedFolderPickRequest(action: .move, entryIDs: [], folderID: folder.id)
            } label: { Label("Переместить в…", systemImage: "folder") }
            Button(role: .destructive) {
                pendingFolderDeletion = folder
            } label: { Label("Удалить папку", systemImage: "trash") }
        }
    }

    private var savedSelectionBar: some View {
        HStack(spacing: 14) {
            Button(savedSelection.count == visibleSavedItems.count && !visibleSavedItems.isEmpty ? "Снять всё" : "Выбрать всё") {
                if savedSelection.count == visibleSavedItems.count {
                    savedSelection = []
                } else {
                    savedSelection = Set(visibleSavedItems.map(\.id))
                }
            }
            .font(.footnote)
            Spacer()
            Text("Выбрано: \(savedSelection.count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(appearance.palette.secondaryText)
            Button { folderPick = SavedFolderPickRequest(action: .move, entryIDs: savedSelection) } label: {
                Image(systemName: "folder")
            }
            .accessibilityLabel("Переместить")
            Button { folderPick = SavedFolderPickRequest(action: .copy, entryIDs: savedSelection) } label: {
                Image(systemName: "doc.on.doc")
            }
            .accessibilityLabel("Копировать")
            Button(role: .destructive) { pendingBulkRemoval = true } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Удалить")
        }
        .disabled(false)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(appearance.palette.barSurface)
        .overlay(alignment: .top) { appearance.palette.separator.frame(height: 0.5) }
        .tint(appearance.palette.accent)
    }

    private func applyFolderPick(_ request: SavedFolderPickRequest, target: String?) {
        if let folderID = request.folderID {
            savedMedia.moveFolder(folderID, to: target)
            return
        }
        switch request.action {
        case .move:
            savedMedia.move(request.entryIDs, to: target)
            savedSelection = []
            savedSelecting = false
            Haptics.success()
        case .saveCopy:
            // Копия файла из скачанного треда/кэша в «Скачанные» (в выбранную папку).
            let ids = request.entryIDs
            let items = (indexedSource).filter { ids.contains($0.id) }
            Task {
                var saved = 0
                for item in items {
                    guard let local = item.cachedURL, let source = preferredSource(for: item),
                          let remote = API.shared.url(item.file.path) else { continue }
                    let origin = MediaOrigin(
                        board: source.board,
                        threadNumber: source.threadNumber,
                        threadTitle: source.threadTitle,
                        postNumber: source.postNumber,
                        isDownloaded: source.isDownloaded
                    )
                    let req = SavedMediaRequest(file: item.file, remoteURL: remote, sourceURL: local, origin: origin)
                    _ = try? await savedMedia.save(req)
                    savedMedia.move([remote.absoluteString], to: target)
                    saved += 1
                }
                if saved > 0 { Haptics.success() }
            }
        case .copy:
            let ids = request.entryIDs
            Task {
                let created = await savedMedia.copy(ids, to: target)
                if created > 0 { Haptics.success() }
                savedSelection = []
                savedSelecting = false
            }
        }
    }

    private var savedPromptTitle: String { savedPrompt?.title ?? "" }

    private func applySavedPrompt() {
        guard let prompt = savedPrompt else { return }
        switch prompt {
        case .newFolder(let parent):
            savedMedia.createFolder(name: promptText, parent: parent)
        case .renameFolder(let folder):
            savedMedia.renameFolder(folder.id, to: promptText)
        case .renameFile(let entry):
            savedMedia.rename(entry.id, to: promptText)
        }
    }

    /// Обновление жестом. Работа запускается отдельной (неструктурной) задачей:
    /// при смене содержимого экрана SwiftUI отменяет задачу `.refreshable`, и раньше
    /// обновление обрывалось — крутилка показывалась, а данные не менялись.
    /// Кнопка в панели работала, потому что тоже запускала отдельную задачу.
    private func refreshFromPull() async {
        let current = section
        await Task { @MainActor in
            if current == .saved {
                await savedMedia.reconcileMissingFiles()
            } else {
                await index.refresh()
            }
        }.value
    }

    private var indexedContent: some View {
        Group {
            if index.isLoading && indexedSource.isEmpty {
                ProgressView("Проверяю локальные медиа…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty {
                let isDownloaded = section == .downloadedThreads
                EmptyStateView(
                    icon: isDownloaded ? "arrow.down.circle" : "internaldrive",
                    title: isDownloaded ? "Нет медиа из скачанных тредов" : "В кэше пока нет медиа",
                    message: isDownloaded
                        ? "Скачай тред для офлайн-доступа — его вложения появятся здесь."
                        : "Здесь показываются только изображения, для которых приложение действительно сохранило локальные данные. Обычные ссылки на файлы не отображаются."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(gridSize)), spacing: appearance.metrics.catalogGridSpacing)], spacing: appearance.metrics.catalogGridSpacing) {
                        ForEach(visibleItems) { item in
                            mediaCell(item, displayed: visibleItems)
                        }
                    }
                    .padding(8)
                }
                .refreshable { await refreshFromPull() }
            }
        }
    }

    private func savedMediaCell(
        _ entry: SavedMediaEntry,
        displayed: [SavedMediaEntry]
    ) -> some View {
        Button {
            if savedSelecting {
                if !savedSelection.insert(entry.id).inserted { savedSelection.remove(entry.id) }
                return
            }
            guard !disableMedia, entry.localURL != nil else { return }
            let files = displayed.map(\.file)
            let localURLs = displayed.map { $0.localURL }
            let origins = displayed.map(\.origin)
            let postNumbers = displayed.map { $0.origin?.postNumber ?? 0 }
            let startIndex = displayed.firstIndex(where: { $0.id == entry.id }) ?? 0
            ViewerPresenter.present(
                ViewerState(
                    files: files,
                    index: startIndex,
                    postNumbers: postNumbers,
                    origins: origins,
                    localURLs: localURLs,
                    onOpenPost: { postNumber, origin in
                        guard let origin else { return }
                        sheet = .thread(MediaLibraryThreadDestination(
                            ref: ThreadRef(
                                board: origin.board,
                                num: origin.threadNumber,
                                title: origin.threadTitle,
                                targetPost: postNumber,
                                isOffline: origin.isDownloaded
                            )
                        ))
                    }
                )
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    savedMediaThumbnail(entry)
                        .frame(height: CGFloat(gridSize) * 1.1)
                        .frame(maxWidth: .infinity)
                        .clipped()
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(5)
                    if favorites.contains(entry.id) {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(6)
                    }
                    if savedSelecting {
                        Image(systemName: savedSelection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(savedSelection.contains(entry.id) ? appearance.palette.accent : Color.white)
                            .shadow(radius: 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(6)
                    }
                }
                if showFileNames {
                    Text(entry.displayName)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(appearance.palette.primaryText)
                }
                if showSourceInfo {
                    Text(entry.board.map { "/\($0)/" } ?? "Сохранено \(entry.savedAt.formatted(date: .numeric, time: .shortened))")
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(appearance.palette.secondaryText)
                }
            }
            .contentShape(Rectangle())
            .padding(appearance.metrics.cardPadding)
            .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth)
            }
        }
        .buttonStyle(.plain)
        .disabled(entry.localURL == nil)
        .contextMenu {
            Button {
                toggleFavorite(id: entry.id)
            } label: {
                Label(
                    favorites.contains(entry.id) ? "Убрать из избранного" : "В избранное",
                    systemImage: favorites.contains(entry.id) ? "heart.slash" : "heart"
                )
            }
            Button {
                promptText = entry.displayName
                savedPrompt = .renameFile(entry)
            } label: {
                Label("Переименовать", systemImage: "pencil")
            }
            Button {
                folderPick = SavedFolderPickRequest(action: .move, entryIDs: [entry.id])
            } label: {
                Label("Переместить в…", systemImage: "folder")
            }
            Button {
                folderPick = SavedFolderPickRequest(action: .copy, entryIDs: [entry.id])
            } label: {
                Label("Копировать в…", systemImage: "doc.on.doc")
            }
            Button {
                savedSelecting = true
                savedSelection = [entry.id]
            } label: {
                Label("Выбрать", systemImage: "checkmark.circle")
            }
            Button(role: .destructive) {
                pendingRemoval = entry
            } label: {
                Label("Удалить из скачанных", systemImage: "trash")
            }
            if let origin = entry.origin {
                Button {
                    sheet = .thread(MediaLibraryThreadDestination(
                        ref: ThreadRef(
                            board: origin.board,
                            num: origin.threadNumber,
                            title: origin.threadTitle,
                            targetPost: origin.postNumber,
                            isOffline: origin.isDownloaded
                        )
                    ))
                } label: {
                    Label("Открыть исходный тред", systemImage: "text.bubble")
                }
            }
        }
    }

    @ViewBuilder
    private func savedMediaThumbnail(_ entry: SavedMediaEntry) -> some View {
        Thumb(
            file: entry.file,
            size: CGFloat(gridSize),
            localOnly: true,
            localFileURL: entry.localURL
        )
    }

    private func mediaCell(
        _ item: MediaLibraryItem,
        displayed: [MediaLibraryItem]
    ) -> some View {
        Button {
            guard !disableMedia,
                  let source = preferredSource(for: item) else { return }
            // Единая галерея: листаются все показанные сейчас файлы, а не только
            // файлы одного треда (раньше пролистывание упиралось в границу треда).
            let pairs: [(item: MediaLibraryItem, source: MediaLibrarySource)] = displayed.compactMap { value in
                guard let src = preferredSource(for: value) else { return nil }
                return (value, src)
            }
            let files = pairs.map { $0.item.file }
            let postNumbers = pairs.map { $0.source.postNumber }
            let origins = pairs.map { pair -> MediaOrigin? in
                MediaOrigin(
                    board: pair.source.board,
                    threadNumber: pair.source.threadNumber,
                    threadTitle: pair.source.threadTitle,
                    postNumber: pair.source.postNumber,
                    isDownloaded: pair.source.isDownloaded
                )
            }
            let localURLs = pairs.map { $0.item.cachedURL }
            let startIndex = pairs.firstIndex(where: { $0.item.id == item.id }) ?? 0
            ViewerPresenter.present(
                ViewerState(
                    files: files,
                    index: startIndex,
                    isOffline: false,
                    postNumbers: postNumbers,
                    origins: origins,
                    localURLs: localURLs,
                    onOpenPost: { postNumber, origin in
                        let target = origin ?? MediaOrigin(
                            board: source.board,
                            threadNumber: source.threadNumber,
                            threadTitle: source.threadTitle,
                            postNumber: postNumber,
                            isDownloaded: source.isDownloaded
                        )
                        sheet = .thread(MediaLibraryThreadDestination(
                            ref: ThreadRef(
                                board: target.board,
                                num: target.threadNumber,
                                title: target.threadTitle,
                                targetPost: postNumber,
                                isOffline: target.isDownloaded
                            )
                        ))
                    }
                )
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Thumb(
                        file: item.file,
                        size: CGFloat(gridSize),
                        isOffline: false,
                        localOnly: true,
                        localFileURL: item.cachedURL
                    )
                    .frame(height: CGFloat(gridSize) * 1.1)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    if favorites.contains(item.id) {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(6)
                    }
                    if item.hasOfflineCopy {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(5)
                    }
                }
                if showFileNames {
                    Text(item.file.name)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(appearance.palette.primaryText)
                }
                if showSourceInfo {
                    Text(sourceCaption(item))
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(appearance.palette.secondaryText)
                }
            }
            .contentShape(Rectangle())
            .padding(appearance.metrics.cardPadding)
            .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                toggleFavorite(item)
            } label: {
                Label(
                    favorites.contains(item.id) ? "Убрать из избранного" : "В избранное",
                    systemImage: favorites.contains(item.id) ? "heart.slash" : "heart"
                )
            }
            if item.cachedURL != nil, !PrivacyMode.isEnabled, item.file.kind != .other {
                Button {
                    folderPick = SavedFolderPickRequest(action: .saveCopy, entryIDs: [item.id])
                } label: {
                    Label("Копировать в «Скачанные»…", systemImage: "square.and.arrow.down.on.square")
                }
            }
            if let source = preferredSource(for: item) {
                Button {
                    sheet = .thread(MediaLibraryThreadDestination(
                        ref: ThreadRef(
                            board: source.board,
                            num: source.threadNumber,
                            title: source.threadTitle,
                            targetPost: source.postNumber,
                            isOffline: source.isDownloaded
                        )
                    ))
                } label: {
                    Label("Открыть исходный пост", systemImage: "text.bubble")
                }
                Button {
                    sheet = .detail(item)
                } label: {
                    Label("Сведения", systemImage: "info.circle")
                }
            }
        }
    }

    private func preferredSource(for item: MediaLibraryItem) -> MediaLibrarySource? {
        if item.hasOfflineCopy, let offline = item.sources.first(where: \.isDownloaded) {
            return offline
        }
        return item.sources.first(where: { !$0.isDownloaded }) ?? item.sources.first
    }

    private func sourceCaption(_ item: MediaLibraryItem) -> String {
        guard let source = preferredSource(for: item) else { return item.file.sizeText }
        let extra = item.sources.count > 1 ? " · +\(item.sources.count - 1)" : ""
        return "/\(source.board)/ · \(source.threadNumber) · пост \(source.postNumber)\(extra)"
    }

    private func toggleFavorite(_ item: MediaLibraryItem) {
        toggleFavorite(id: item.id)
    }

    private func toggleFavorite(id: String) {
        if favorites.contains(id) {
            favorites.remove(id)
        } else {
            favorites.insert(id)
        }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: "mediaLibraryFavorites")
    }
}

private struct MediaLibraryThreadSheet: View {
    let ref: ThreadRef

    var body: some View {
        NavigationStack {
            ThreadView(ref: ref, showsCloseButton: true)
                .appDestinations()
        }
        .presentationDetents([.large])
    }
}

private struct MediaLibraryDetailSheet: View {
    @Environment(\.readerAppearance) private var appearance
    let item: MediaLibraryItem
    let onOpenSource: (MediaLibrarySource) -> Void
    @Environment(\.dismiss) private var dismiss

    private var kindTitle: String {
        switch item.file.kind {
        case .image: return "Изображение"
        case .gif: return "GIF"
        case .video: return "Видео"
        case .vlc: return "Медиа (VLC)"
        case .audio: return "Аудио"
        case .other: return "Другой файл"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Файл") {
                    LabeledContent("Имя", value: item.file.name)
                    LabeledContent("Тип", value: kindTitle)
                    LabeledContent("Размер", value: item.file.sizeText)
                    LabeledContent("Локальная копия", value: item.cachedURL != nil ? "Есть" : "Нет")
                    LabeledContent("Источников", value: String(item.sources.count))
                }
                Section("Исходные посты") {
                    ForEach(item.sources.sorted {
                        if $0.isDownloaded != $1.isDownloaded { return $0.isDownloaded }
                        return $0.timestamp > $1.timestamp
                    }) { source in
                        Button {
                            onOpenSource(source)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("/\(source.board)/ · тред \(source.threadNumber)")
                                    .font(.body)
                                    .foregroundStyle(appearance.palette.primaryText)
                                Text(source.threadTitle.isEmpty ? "Пост №\(source.postNumber)" : "\(source.threadTitle) · пост №\(source.postNumber)")
                                    .font(.subheadline)
                                    .foregroundStyle(appearance.palette.secondaryText)
                                HStack(spacing: 8) {
                                    if source.isDownloaded {
                                        Label("Офлайн", systemImage: "arrow.down.circle.fill")
                                    }
                                    if source.isBookmarked {
                                        Label("Закладки", systemImage: "bookmark.fill")
                                    }
                                    if source.isInCollection {
                                        Label("Коллекция", systemImage: "folder.fill")
                                    }
                                    if source.isInHistory {
                                        Label("История", systemImage: "clock")
                                    }
                                    if source.isOpen {
                                        Label("Открыт", systemImage: "rectangle.stack")
                                    }
                                    if source.timestamp > 0 {
                                        Text(Date(timeIntervalSince1970: TimeInterval(source.timestamp)).formatted(date: .numeric, time: .shortened))
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(appearance.palette.secondaryText)
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
            .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
            .navigationTitle("Сведения о медиа")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}


/// Что именно вводит пользователь в окне ввода названия.
enum SavedPrompt: Identifiable {
    case newFolder(parent: String?)
    case renameFolder(SavedMediaFolder)
    case renameFile(SavedMediaEntry)

    var id: String {
        switch self {
        case .newFolder(let parent): return "new-\(parent ?? "root")"
        case .renameFolder(let folder): return "folder-\(folder.id)"
        case .renameFile(let entry): return "file-\(entry.id)"
        }
    }

    var title: String {
        switch self {
        case .newFolder: return "Новая папка"
        case .renameFolder: return "Переименовать папку"
        case .renameFile: return "Переименовать файл"
        }
    }
}
