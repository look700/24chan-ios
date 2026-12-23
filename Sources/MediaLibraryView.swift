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

struct MediaLibrarySource: Hashable, Identifiable {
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
    var threadRef: ThreadRef { ThreadRef(board: board, num: threadNumber, title: threadTitle, isOffline: isDownloaded) }
}

struct MediaLibraryItem: Identifiable {
    let id: String
    let file: MediaFile
    var sources: [MediaLibrarySource]
    var lastTimestamp: Int
    var hasOfflineCopy: Bool
}

@MainActor
final class MediaLibraryIndex: ObservableObject {
    @Published private(set) var items: [MediaLibraryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var indexedThreadCount = 0
    @Published private(set) var totalThreadCount = 0
    @Published private(set) var lastUpdated: Date?

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        indexedThreadCount = 0
        defer { isLoading = false }

        let requests = SavedThreadLibrary.snapshot().records.map {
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
        totalThreadCount = requests.count

        var collected: [String: MediaLibraryItem] = [:]
        var processed = 0

        // Ограничиваем число одновременных чтений больших JSON-архивов.
        // Сетевых запросов здесь нет: читаются только уже существующие локальные копии.
        for start in stride(from: 0, to: requests.count, by: 4) {
            if Task.isCancelled { return }
            let batch = Array(requests[start..<min(start + 4, requests.count)])
            let results = await withTaskGroup(of: (MediaLibraryThreadRequest, [Post]?).self) { group in
                for request in batch {
                    group.addTask {
                        let posts = await API.shared.cachedThreadAsync(
                            board: request.board,
                            num: request.number
                        )
                        return (request, posts)
                    }
                }
                var values: [(MediaLibraryThreadRequest, [Post]?)] = []
                for await value in group { values.append(value) }
                return values
            }

            for (request, posts) in results {
                processed += 1
                guard let posts else { continue }
                for post in posts {
                    guard !Task.isCancelled else { return }
                    for file in post.files {
                        guard file.kind != .other,
                              let url = API.shared.url(file.path) else { continue }
                        let key = url.absoluteString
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
                        var item = collected[key] ?? MediaLibraryItem(
                            id: key,
                            file: file,
                            sources: [],
                            lastTimestamp: 0,
                            hasOfflineCopy: false
                        )
                        if !item.sources.contains(where: { $0.id == source.id }) {
                            item.sources.append(source)
                        }
                        item.lastTimestamp = max(item.lastTimestamp, post.timestamp)
                        collected[key] = item
                    }
                }
            }
            indexedThreadCount = processed
        }

        guard !Task.isCancelled else { return }
        // Проверяем офлайн-файл один раз при индексации, а не при каждом пересчёте SwiftUI body.
        items = collected.values.map { value in
            var item = value
            item.hasOfflineCopy = item.sources.contains(where: \.isDownloaded)
                && DiskCache.localURL("archiveMedia", key: item.id) != nil
            return item
        }.sorted {
            if $0.lastTimestamp != $1.lastTimestamp {
                return $0.lastTimestamp > $1.lastTimestamp
            }
            let nameOrder = $0.file.name.localizedCaseInsensitiveCompare($1.file.name)
            return nameOrder == .orderedSame ? $0.id < $1.id : nameOrder == .orderedAscending
        }
        lastUpdated = Date()
    }
}

private enum MediaLibraryFilter: String, CaseIterable, Identifiable {
    case all, images, videos, audio, offline, favorites
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Всё"
        case .images: return "Изображения"
        case .videos: return "Видео"
        case .audio: return "Аудио"
        case .offline: return "Офлайн"
        case .favorites: return "Избранное"
        }
    }

    func includes(_ file: MediaFile) -> Bool {
        switch self {
        case .all, .offline, .favorites: return true
        case .images: return file.kind == .image || file.kind == .gif
        case .videos: return file.kind == .video || file.kind == .vlc
        case .audio: return file.kind == .audio
        }
    }
}

private enum MediaLibrarySort: String, CaseIterable, Identifiable {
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
    @StateObject private var index = MediaLibraryIndex()
    @State private var searchText = ""
    @State private var filter: MediaLibraryFilter = .all
    @State private var sort: MediaLibrarySort = .newest
    @State private var favorites = Set(UserDefaults.standard.stringArray(forKey: "mediaLibraryFavorites") ?? [])
    @State private var sheet: MediaLibrarySheet?
    @AppStorage("disableMedia") private var disableMedia = false

    private func namePrecedes(_ lhs: MediaLibraryItem, _ rhs: MediaLibraryItem) -> Bool {
        let order = lhs.file.name.localizedCaseInsensitiveCompare(rhs.file.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private var visibleItems: [MediaLibraryItem] {
        var result = index.items.filter { item in
            filter.includes(item.file)
                && (filter != .offline || item.hasOfflineCopy)
                && (filter != .favorites || favorites.contains(item.id))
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
                if $0.lastTimestamp != $1.lastTimestamp {
                    return $0.lastTimestamp > $1.lastTimestamp
                }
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
                if $0.lastTimestamp != $1.lastTimestamp {
                    return $0.lastTimestamp > $1.lastTimestamp
                }
                return namePrecedes($0, $1)
            }
        }
        return result
    }

    var embedsInNavigationStack = true

    var body: some View {
        let displayed = visibleItems
        if embedsInNavigationStack {
            NavigationStack {
                libraryContent(displayed: displayed)
            }
        } else {
            libraryContent(displayed: displayed)
        }
    }

    private func libraryContent(displayed: [MediaLibraryItem]) -> some View {
        Group {
            if index.isLoading && index.items.isEmpty {
                ProgressView("Собираю медиатеку…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayed.isEmpty {
                EmptyStateView(
                    icon: "photo.on.rectangle.angled",
                    title: index.items.isEmpty ? "Пока нет медиа" : "Ничего не найдено",
                    message: index.items.isEmpty
                        ? "Медиа появятся здесь из доступных локальных копий сохранённых и недавно открывавшихся тредов."
                        : "Попробуйте изменить фильтр или поисковый запрос."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 112), spacing: 8)],
                        spacing: 12
                    ) {
                        ForEach(displayed) { item in
                            mediaCell(item, displayed: displayed)
                        }
                    }
                    .padding(8)
                }
                .refreshable { await index.refresh() }
            }
        }
        .navigationTitle("Медиатека")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Файл, доска или номер треда")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    Picker("Тип", selection: $filter) {
                        ForEach(MediaLibraryFilter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Сортировка", selection: $sort) {
                        ForEach(MediaLibrarySort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                Button {
                    Task { await index.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(index.isLoading)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if index.isLoading || index.lastUpdated != nil {
                HStack {
                    if index.isLoading {
                        ProgressView().controlSize(.small)
                        Text("Проверено тредов: \(index.indexedThreadCount) из \(index.totalThreadCount)")
                    } else {
                        Text("Файлов: \(index.items.count)")
                        Spacer()
                        Text("Обновлено: \(index.lastUpdated?.formatted(date: .omitted, time: .shortened) ?? "—")")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.vertical, 7)
                .background(.bar)
            }
        }
        .sheet(item: $sheet) { destination in
            switch destination {
            case .thread(let thread):
                ThreadView(ref: thread.ref)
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
        .task {
            if index.lastUpdated == nil { await index.refresh() }
        }
    }

    private func mediaCell(
        _ item: MediaLibraryItem,
        displayed: [MediaLibraryItem]
    ) -> some View {
        Button {
            guard !disableMedia else { return }
            // Не смешиваем посты разных тредов: номера постов могут совпадать.
            guard let source = preferredSource(for: item) else { return }
            let threadItems = displayed.filter {
                $0.sources.contains { $0.board == source.board && $0.threadNumber == source.threadNumber }
            }
            let files = threadItems.map(\.file)
            let postNumbers = threadItems.map {
                $0.sources.first(where: { $0.board == source.board && $0.threadNumber == source.threadNumber })?.postNumber ?? 0
            }
            let startIndex = threadItems.firstIndex(where: { $0.id == item.id }) ?? 0
            ViewerPresenter.present(
                ViewerState(
                    files: files,
                    index: startIndex,
                    isOffline: source.isDownloaded,
                    postNumbers: postNumbers,
                    onOpenPost: { postNumber in
                        sheet = .thread(MediaLibraryThreadDestination(
                            ref: ThreadRef(
                                board: source.board,
                                num: source.threadNumber,
                                title: source.threadTitle,
                                targetPost: postNumber,
                                isOffline: source.isDownloaded
                            )
                        ))
                    }
                )
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Thumb(file: item.file, size: 112, isOffline: false, localOnly: true)
                        .frame(height: 124)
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
                Text(item.file.name)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Text(sourceCaption(item))
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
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
            }
            Button {
                sheet = .detail(item)
            } label: {
                Label("Сведения о файле", systemImage: "info.circle")
            }
        }
    }

    private func preferredSource(for item: MediaLibraryItem) -> MediaLibrarySource? {
        if item.hasOfflineCopy, let offline = item.sources.first(where: \.isDownloaded) {
            return offline
        }
        // Если архивная копия треда неполная, не открываем просмотрщик в offline-режиме:
        // выбираем живой источник, чтобы он мог получить отсутствующий файл из сети.
        return item.sources.first(where: { !$0.isDownloaded }) ?? item.sources.first
    }

    private func sourceCaption(_ item: MediaLibraryItem) -> String {
        guard let source = preferredSource(for: item) else { return item.file.sizeText }
        let extra = item.sources.count > 1 ? " · +\(item.sources.count - 1)" : ""
        return "/\(source.board)/ · \(source.threadNumber) · пост \(source.postNumber)\(extra)"
    }

    private func toggleFavorite(_ item: MediaLibraryItem) {
        if favorites.contains(item.id) {
            favorites.remove(item.id)
        } else {
            favorites.insert(item.id)
        }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: "mediaLibraryFavorites")
    }
}


private struct MediaLibraryDetailSheet: View {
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
                    LabeledContent("Локальная копия", value: item.hasOfflineCopy ? "Есть" : "Нет")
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
                                    .foregroundStyle(.primary)
                                Text(source.threadTitle.isEmpty ? "Пост №\(source.postNumber)" : "\(source.threadTitle) · пост №\(source.postNumber)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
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
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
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
