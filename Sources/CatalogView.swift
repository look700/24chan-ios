import SwiftUI

enum CatalogQuickFilter: Int, CaseIterable, Sendable {
    case all = 0
    case unread = 1
    case withMedia = 2

    var title: String {
        switch self {
        case .all: return "Все треды"
        case .unread: return "Не открытые"
        case .withMedia: return "С медиа"
        }
    }

    func matches(isVisited: Bool, hasMedia: Bool) -> Bool {
        switch self {
        case .all: return true
        case .unread: return !isVisited
        case .withMedia: return hasMedia
        }
    }
}

enum CatalogSort: Int, CaseIterable, Sendable {
    case bump = 0
    case newest = 1
    case replies = 2
    case files = 3
    case views = 4

    var title: String {
        switch self {
        case .bump: return "По бампу"
        case .newest: return "Новые"
        case .replies: return "По ответам"
        case .files: return "По файлам"
        case .views: return "По просмотрам"
        }
    }

    func ordered(_ threads: [CatalogThread], ascending: Bool = false) -> [CatalogThread] {
        let result: [CatalogThread]
        switch self {
        case .bump, .newest:
            result = threads
        case .replies:
            result = threads.sorted {
                $0.postsCount == $1.postsCount ? $0.num > $1.num : $0.postsCount > $1.postsCount
            }
        case .files:
            result = threads.sorted {
                $0.filesCount == $1.filesCount ? $0.num > $1.num : $0.filesCount > $1.filesCount
            }
        case .views:
            result = threads.sorted {
                $0.views == $1.views ? $0.num > $1.num : $0.views > $1.views
            }
        }
        return ascending ? Array(result.reversed()) : result
    }
}

@MainActor
final class CatalogVM: ObservableObject {
    @Published var threads: [CatalogThread] = []
    @Published private(set) var threadsRevision = 0

    private func setThreads(_ value: [CatalogThread]) {
        guard threads != value else { return }
        threads = value
        threadsRevision += 1
    }
    @Published var loading = false
    @Published var error: String?
    @Published var offline = false
    private var loadGeneration = LoadGeneration()
    private var loadedCatalogKey: String?
    private var lastSuccessfulCatalogKey: String?

    func load(board: String, byNum: Bool, force: Bool = false) async {
        let resource = byNum ? "catalog_num.json" : "catalog.json"
        let catalogKey = API.shared.cacheStorageKey(board: board, resource: resource)
        let isNewCatalog = loadedCatalogKey != catalogKey

        // Повторное появление экрана не должно само по себе перезагружать каталог.
        // Сохраняем состав и порядок списка, пока пользователь не запросит обновление.
        guard isNewCatalog || force || lastSuccessfulCatalogKey != catalogKey else { return }

        let request = loadGeneration.begin()
        loading = true
        defer {
            if loadGeneration.isCurrent(request) { loading = false }
        }

        if isNewCatalog {
            loadedCatalogKey = catalogKey
            lastSuccessfulCatalogKey = nil
            setThreads([])
            error = nil
            offline = false
            let cached = await API.shared.cachedCatalogAsync(board: board, byNum: byNum)
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            if let cached {
                setThreads(cached)
                offline = true
            }
        }

        do {
            let loaded = try await API.shared.catalog(board: board, byNum: byNum)
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            setThreads(loaded)
            lastSuccessfulCatalogKey = catalogKey
            error = nil
            offline = false
        } catch {
            guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
            if threads.isEmpty,
               let cached = await API.shared.cachedCatalogAsync(board: board, byNum: byNum),
               !Task.isCancelled, loadGeneration.isCurrent(request) {
                setThreads(cached)
                self.error = nil
                offline = true
            } else if threads.isEmpty {
                self.error = error.localizedDescription
            } else {
                // Сохраняем предыдущий список и его порядок при сетевой ошибке.
                offline = true
            }
        }
    }
}

struct CatalogView: View {
    @Environment(\.readerAppearance) private var appearance
    let board: Board
    let onOpenThread: ((ThreadRef) -> Void)?
    @Environment(\.isActiveAppTab) private var isActiveAppTab
    @StateObject private var vm = CatalogVM()
    @ObservedObject private var store = AppStore.shared
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @State private var search = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var filterTask: Task<Void, Never>?
    @State private var filterGeneration = 0
    @State private var isFilteringCatalog = false
    @State private var tick = 0
    @State private var isScreenVisible = false
    @AppStorage("autoRefreshCatalog") private var autoRefreshCatalog = false
    @AppStorage("slowConnection") private var slowConnection = false
    @State private var composing = false
    @State private var pendingThreadToOpen: ThreadRef?
    @AppStorage("catalogSort") private var sort = 0
    @AppStorage("catalogSortAscending") private var sortAscending = false
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("catalogGrid") private var catalogGrid = false
    @AppStorage("catalogColumns") private var catalogColumns = 2
    @AppStorage("catalogQuickFilter") private var quickFilter = CatalogQuickFilter.all.rawValue

    init(board: Board, onOpenThread: ((ThreadRef) -> Void)? = nil) {
        self.board = board
        self.onOpenThread = onOpenThread
    }

    private func composerDidDismiss() {
        guard let thread = pendingThreadToOpen else { return }
        pendingThreadToOpen = nil
        onOpenThread?(thread)
    }

    @State private var cachedFilteredThreads: [CatalogThread] = []
    @State private var bookmarkedThreadIDs: Set<String> = []
    @State private var collapsedThreadIDs: Set<String> = []

    private var filtered: [CatalogThread] { cachedFilteredThreads }

    /// Фильтрация и сортировка выполняются только при изменении исходных данных
    /// или параметров, а не при каждом обновлении SwiftUI body.
    private func rebuildFilteredThreads() {
        filterGeneration &+= 1
        let request = filterGeneration
        filterTask?.cancel()
        filterTask = nil

        let source = vm.threads
        let boardID = board.id
        let words = store.hiddenWords
        let hidden = store.hiddenThreads
        let rules = store.filterRules
        let bookmarks = Set(store.bookmarkedThreads.map { "\($0.board)/\($0.num)" })
        collapsedThreadIDs = store.collapsedThreads
        let visited = Set(source.compactMap { thread in
            ReadStore.shared.isVisited(board: boardID, num: thread.num) ? thread.num : nil
        })
        let filter = CatalogQuickFilter(rawValue: quickFilter) ?? .all
        let ordering = CatalogSort(rawValue: sort) ?? .bump
        let ascending = sortAscending
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !source.isEmpty else {
            isFilteringCatalog = false
            bookmarkedThreadIDs = bookmarks
            cachedFilteredThreads = []
            return
        }
        isFilteringCatalog = true

        let worker = Task.detached(priority: .userInitiated) { () -> (threads: [CatalogThread], bookmarks: Set<String>) in
            guard !Task.isCancelled else { return ([], bookmarks) }
            let evaluator = ContentFilterEvaluator(
                board: boardID,
                hiddenWords: words,
                hiddenThreads: hidden,
                exceptions: [],
                rules: rules
            )
            var matching: [CatalogThread] = []
            matching.reserveCapacity(source.count)
            for thread in source {
                guard !Task.isCancelled else { return ([], bookmarks) }
                if !query.isEmpty
                    && !thread.subject.localizedCaseInsensitiveContains(query)
                    && !thread.plain.localizedCaseInsensitiveContains(query) {
                    continue
                }
                guard filter.matches(
                    isVisited: visited.contains(thread.num),
                    hasMedia: !thread.files.isEmpty
                ), !evaluator.isHidden(thread) else { continue }
                matching.append(thread)
            }
            guard !Task.isCancelled else { return ([], bookmarks) }
            return (ordering.ordered(matching, ascending: ascending), bookmarks)
        }

        filterTask = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, filterGeneration == request else { return }
            bookmarkedThreadIDs = result.bookmarks
            cachedFilteredThreads = result.threads
            isFilteringCatalog = false
            filterTask = nil
        }
    }

    private func ref(_ t: CatalogThread) -> ThreadRef {
        ThreadRef(board: board.id, num: t.num, title: t.title)
    }

    private func isCollapsed(_ thread: CatalogThread) -> Bool {
        collapsedThreadIDs.contains("\(board.id)/\(thread.num)")
    }

    private func collapsedRow(_ thread: CatalogThread) -> some View {
        let source = thread.plain.isEmpty ? thread.subject : thread.plain
        let preview = source.split(whereSeparator: { $0.isWhitespace }).prefix(3).joined(separator: " ")
        return HStack(spacing: 7) {
            Image(systemName: "eye.slash")
                .font(.caption2)
                .foregroundStyle(appearance.palette.secondaryText.opacity(0.7))
            Text(preview.isEmpty ? "Тред свёрнут" : preview)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(appearance.palette.secondaryText.opacity(0.65))
            Spacer(minLength: 4)
            Text("№ \(thread.num)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.palette.secondaryText)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .background {
            if appearance.style == .modern {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .fill(appearance.palette.surface)
            }
        }
        .overlay(alignment: .bottom) {
            if appearance.style != .modern {
                Rectangle().fill(appearance.palette.separator).frame(height: 1)
            }
        }
        .contentShape(Rectangle())
    }

    private func visited(_ t: CatalogThread) -> Bool {
        ReadStore.shared.isVisited(board: board.id, num: t.num) || tick < 0
    }

    @ViewBuilder
    private var catalogContent: some View {
        if catalogGrid {
            gridView(threads: filtered)
        } else {
            listView(threads: filtered)
        }
    }

    @ViewBuilder
    private var catalogLoadingOverlay: some View {
        if vm.threads.isEmpty && vm.loading {
            ProgressView("Загрузка…")
        } else if vm.threads.isEmpty, let message = vm.error {
            ErrorView(text: message) {
                Task { await reload(force: true) }
            }
        }
    }

    @ViewBuilder
    private var catalogEmptyOverlay: some View {
        if !vm.loading && vm.error == nil && !vm.threads.isEmpty && filtered.isEmpty {
            if isFilteringCatalog {
                ProgressView("Применяю фильтры…")
            } else {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "Ничего не найдено",
                    message: "Попробуйте изменить поисковый запрос или проверьте скрытые слова в настройках."
                )
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var catalogOfflineOverlay: some View {
        if vm.offline {
            Text("Нет связи. Показана сохранённая копия каталога.")
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(appearance.palette.surface, in: Capsule())
                .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                .padding(.top, 6)
        }
    }

    /// Отдельный уровень представления уменьшает сложность SwiftUI-выражения
    /// и не заставляет компилятор проверять всю цепочку модификаторов целиком.
    private var catalogDecoratedContent: some View {
        catalogContent
            .overlay { catalogLoadingOverlay }
            .overlay { catalogEmptyOverlay }
            .overlay(alignment: .top) { catalogOfflineOverlay }
    }

    private var catalogLifecycleContent: some View {
        catalogDecoratedContent
            .refreshable { await reload(force: true) }
            .task(id: "\(board.id)-\(sort == CatalogSort.newest.rawValue)") {
                await reload()
            }
            .task(id: "\(autoRefreshCatalog)-\(slowConnection)-\(isActiveAppTab)-\(isScreenVisible)") {
                guard autoRefreshCatalog && !slowConnection && isActiveAppTab && isScreenVisible else { return }
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    await reload(force: true)
                }
            }
            .onAppear {
                isScreenVisible = true
                tick += 1
                rebuildFilteredThreads()
            }
            .onChange(of: vm.threadsRevision) { _ in rebuildFilteredThreads() }
            .onChange(of: search) { _ in
                searchDebounceTask?.cancel()
                searchDebounceTask = Task { @MainActor in
                    do {
                        try await Task.sleep(nanoseconds: 150_000_000)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    rebuildFilteredThreads()
                    searchDebounceTask = nil
                }
            }
            .onDisappear {
                isScreenVisible = false
                searchDebounceTask?.cancel()
                searchDebounceTask = nil
                filterGeneration += 1
                filterTask?.cancel()
                filterTask = nil
                isFilteringCatalog = false
            }
            .onChange(of: sort) { _ in rebuildFilteredThreads() }
            .onChange(of: sortAscending) { _ in rebuildFilteredThreads() }
            .onChange(of: quickFilter) { _ in rebuildFilteredThreads() }
            .onChange(of: store.bookmarkedThreads) { _ in rebuildFilteredThreads() }
            .onChange(of: store.collapsedThreads) { value in collapsedThreadIDs = value }
            .onChange(of: store.hiddenThreads) { _ in rebuildFilteredThreads() }
            .onChange(of: store.hiddenWords) { _ in rebuildFilteredThreads() }
            .onChange(of: store.filterRules) { _ in rebuildFilteredThreads() }
    }

    private var catalogNavigationContent: some View {
        catalogLifecycleContent
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .compactSearch(text: $search, prompt: "Поиск по тредам")
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            RefreshButton { await reload(force: true) }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Button {
                composing = true
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .accessibilityLabel("Создать новый тред")
        }
        ToolbarItem(placement: .principal) {
            Menu {
                Picker("Сортировка", selection: $sort) {
                    ForEach(CatalogSort.allCases, id: \.rawValue) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                Toggle("Обратный порядок", isOn: $sortAscending)
                Picker("Показать", selection: $quickFilter) {
                    ForEach(CatalogQuickFilter.allCases, id: \.rawValue) { filter in
                        Text(filter.title).tag(filter.rawValue)
                    }
                }
                Toggle("Режим сетки", isOn: $catalogGrid)
                if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        store.saveSearch(search, board: board.id)
                    } label: {
                        Label("Сохранить поиск", systemImage: "bookmark")
                    }
                }
                if !store.savedSearches.isEmpty {
                    Menu("Сохранённые поиски") {
                        ForEach(store.savedSearches) { item in
                            Button(item.title) { search = item.query }
                        }
                        Menu("Удалить сохранённый поиск") {
                            ForEach(store.savedSearches) { item in
                                Button(item.title, role: .destructive) {
                                    store.deleteSavedSearch(item)
                                }
                            }
                        }
                    }
                }
                Button {
                    store.toggleFavBoard(board.id)
                } label: {
                    Label(
                        store.isFavBoard(board.id) ? "Убрать доску из избранного" : "Доска в избранное",
                        systemImage: store.isFavBoard(board.id) ? "star.slash" : "star"
                    )
                }
            } label: {
                HStack(spacing: 5) {
                    Text("\(displayBoard(board.id)) \(board.name)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.palette.secondaryText)
                }
                .frame(maxWidth: 150)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Меню доски")
        }
    }

    var body: some View {
        catalogNavigationContent
            .sheet(isPresented: $composing, onDismiss: composerDidDismiss) {
                Group {
                    if FourChan.isFour(board.id) {
                        FourChanComposeView(board: FourChan.raw(board.id), thread: 0, initialText: "") { number in
                            Task { await reload() }
                            if onOpenThread != nil {
                                pendingThreadToOpen = ThreadRef(board: board.id, num: number, title: "Новый тред")
                                composing = false
                            }
                        }
                    } else {
                        ComposeView(board: board.id, thread: 0, initialText: "") { number in
                            Task { await reload(force: true) }
                            // Номер OP одновременно является номером нового треда.
                            // При отсутствии подтверждённого номера остаёмся в каталоге.
                            guard number > 0, onOpenThread != nil else { return }
                            pendingThreadToOpen = ThreadRef(
                                board: board.id,
                                num: number,
                                title: "Новый тред"
                            )
                            composing = false
                        }
                    }
                }
                .presentationDragIndicator(.visible)
            }
            .toolbar { toolbarItems }
            .confirmationDialog(
                offlineDownloads.pendingConfirmation?.isUpdate == true ? "Обновить скачанный тред?" : "Скачать тред?",
                isPresented: Binding(
                    get: { offlineDownloads.pendingConfirmation != nil },
                    set: { if !$0 { offlineDownloads.dismissPendingConfirmation() } }
                ),
                titleVisibility: .visible
            ) {
                Button(offlineDownloads.pendingConfirmation?.isUpdate == true ? "Обновить" : "Скачать") {
                    offlineDownloads.confirmPendingDownload()
                }
                Button("Отмена", role: .cancel) { offlineDownloads.dismissPendingConfirmation() }
            } message: {
                Text(offlineDownloads.pendingConfirmation?.message ?? "")
            }
            .alert(
                "Не удалось подготовить скачивание",
                isPresented: Binding(
                    get: { offlineDownloads.preparationError != nil },
                    set: { if !$0 { offlineDownloads.dismissPreparationError() } }
                )
            ) {
                Button("ОК") { offlineDownloads.dismissPreparationError() }
            } message: {
                Text(offlineDownloads.preparationError ?? "")
            }
    }

    private func listView(threads: [CatalogThread]) -> some View {
        Group {
            if appearance.style == .modern {
                List(threads) { thread in
                    modernCatalogRow(thread)
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .readableWidth()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(threads) { thread in
                            catalogRow(thread)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.visible)
                .background(appearance.palette.canvas)
            }
        }
        .background(appearance.palette.canvas)
        .background(TabBarAutoHide(suspended: !isActiveAppTab))
    }

    /// Исходная строка каталога до внедрения тем — оставлена отдельной,
    /// чтобы изменения остальных стилей не могли затронуть Modern.
    @ViewBuilder
    private func modernCatalogRow(_ t: CatalogThread) -> some View {
        let r = ref(t)
        HStack(spacing: 8) {
            if isCollapsed(t) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleCollapsedThread(board: r.board, num: r.num)
                    }
                } label: {
                    collapsedRow(t)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Развернуть тред № \(t.num)")
            } else {
                NavigationLink(value: r) {
                    ThreadCard(thread: t, visited: visited(t), thumb: CGFloat(thumbSize) * 0.75)
                        .padding(.top, 29)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isCollapsed(t) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleCollapsedThread(board: r.board, num: r.num)
                    }
                } label: {
                    Image(systemName: "eye")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 23, height: 23)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Развернуть тред")
                .contextMenu {
                    Button(role: .destructive) {
                        store.hideThread(board: r.board, num: t.num)
                    } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                }
                .padding(.top, 2)
                .padding(.trailing, 2)
            } else {
                HStack(spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.toggleCollapsedThread(board: r.board, num: r.num)
                        }
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 23, height: 23)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Свернуть тред")
                    .contextMenu {
                        Button(role: .destructive) {
                            store.hideThread(board: r.board, num: t.num)
                        } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                    }
                    Button {
                        store.toggleBookmarkedThread(r)
                    } label: {
                        Image(systemName: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.fill" : "bookmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? Color.accentColor : Color.secondary)
                            .frame(width: 23, height: 23)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки")
                    Button {
                        offlineDownloads.request(r)
                    } label: {
                        Image(systemName: offlineDownloads.isPreparing(r) ? "hourglass" : offlineDownloads.isActive(r) ? "arrow.down.circle.fill" : offlineDownloads.isDownloaded(r) ? "checkmark.circle.fill" : "arrow.down.circle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(offlineDownloads.isDownloaded(r) ? Color.green : Color.secondary)
                            .frame(width: 23, height: 23)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(offlineDownloads.isActive(r) || offlineDownloads.isPreparing(r) || PrivacyMode.isEnabled)
                    .accessibilityLabel(offlineDownloads.isDownloaded(r) ? "Обновить скачанный тред" : "Скачать тред")
                }
                .padding(.top, 2)
                .padding(.trailing, 2)
            }
        }
        .contextMenu {
            Button {
                store.toggleBookmarkedThread(r)
            } label: {
                Label(
                    bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки",
                    systemImage: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.slash" : "bookmark"
                )
            }
        }
    }

    /// Полноширинные строки классических тем и крупные скруглённые поверхности остальных тем.
    private func catalogRow(_ t: CatalogThread) -> some View {
        let r = ref(t)
        return HStack(spacing: 8) {
            if isCollapsed(t) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleCollapsedThread(board: r.board, num: r.num)
                    }
                } label: {
                    collapsedRow(t)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Развернуть тред № \(t.num)")
            } else {
                NavigationLink(value: r) {
                    ThreadCard(thread: t, visited: visited(t), thumb: CGFloat(thumbSize) * 0.75)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isCollapsed(t) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleCollapsedThread(board: r.board, num: r.num)
                    }
                } label: {
                    Image(systemName: "eye")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.palette.secondaryText)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Развернуть тред")
                .contextMenu {
                    Button(role: .destructive) {
                        store.hideThread(board: r.board, num: t.num)
                    } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                }
                .padding(.top, 2)
                .padding(.trailing, appearance.metrics.cardPadding)
            } else {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.toggleCollapsedThread(board: r.board, num: r.num)
                        }
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.palette.secondaryText)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Свернуть тред")
                    .contextMenu {
                        Button(role: .destructive) {
                            store.hideThread(board: r.board, num: t.num)
                        } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                    }

                    Button {
                        store.toggleBookmarkedThread(r)
                    } label: {
                        Image(systemName: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.fill" : "bookmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? appearance.palette.accent : appearance.palette.secondaryText)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки")

                    Button {
                        offlineDownloads.request(r)
                    } label: {
                        Image(systemName: offlineDownloads.isPreparing(r) ? "hourglass" : offlineDownloads.isActive(r) ? "arrow.down.circle.fill" : offlineDownloads.isDownloaded(r) ? "checkmark.circle.fill" : "arrow.down.circle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(offlineDownloads.isDownloaded(r) ? appearance.palette.accent : appearance.palette.secondaryText)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(offlineDownloads.isActive(r) || offlineDownloads.isPreparing(r) || PrivacyMode.isEnabled)
                    .accessibilityLabel(offlineDownloads.isDownloaded(r) ? "Обновить скачанный тред" : "Скачать тред")
                }
                .padding(.top, 2)
                .padding(.trailing, appearance.metrics.cardPadding)
            }
        }
        .contextMenu {
            Button {
                store.toggleBookmarkedThread(r)
            } label: {
                Label(
                    bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки",
                    systemImage: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.slash" : "bookmark"
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, appearance.style.isClassicBoardTheme ? 0 : 6)
        .padding(.vertical, appearance.style.isClassicBoardTheme ? 0 : 3)
        .background {
            if appearance.style.isClassicBoardTheme {
                appearance.palette.opPostSurface
            } else {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .fill(appearance.palette.opPostSurface)
            }
        }
        .overlay(alignment: .bottom) {
            if appearance.style.isClassicBoardTheme {
                Rectangle()
                    .fill(appearance.palette.separator)
                    .frame(height: 1)
            }
        }
    }

    private func gridView(threads: [CatalogThread]) -> some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: appearance.metrics.catalogGridSpacing, alignment: .top),
                               count: min(max(catalogColumns, 2), 4)),
                spacing: appearance.metrics.catalogGridSpacing
            ) {
                ForEach(threads) { t in
                    let r = ref(t)
                    ZStack(alignment: .topTrailing) {
                        if isCollapsed(t) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    store.toggleCollapsedThread(board: r.board, num: r.num)
                                }
                            } label: {
                                collapsedRow(t)
                                    .frame(minHeight: 48)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Развернуть тред № \(t.num)")
                        } else {
                            NavigationLink(value: r) {
                                GridCard(thread: t, visited: visited(t))
                                    .padding(.top, 29)
                            }
                            .buttonStyle(.plain)
                        }
                        if isCollapsed(t) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    store.toggleCollapsedThread(board: r.board, num: t.num)
                                }
                            } label: {
                                Image(systemName: "eye")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(appearance.palette.secondaryText)
                                    .frame(width: 23, height: 23)
                                    .background {
                                        if appearance.style == .modern {
                                            Circle().fill(appearance.palette.surface)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Развернуть тред")
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.hideThread(board: r.board, num: t.num)
                                } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                            }
                            .padding(4)
                        } else {
                            HStack(spacing: 3) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        store.toggleCollapsedThread(board: r.board, num: t.num)
                                    }
                                } label: {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(appearance.palette.secondaryText)
                                        .frame(width: 23, height: 23)
                                        .background {
                                        if appearance.style == .modern {
                                            Circle().fill(appearance.palette.surface)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Свернуть тред")
                                .contextMenu {
                                    Button(role: .destructive) {
                                        store.hideThread(board: r.board, num: t.num)
                                    } label: { Label("Скрыть тред совсем", systemImage: "eye.slash") }
                                }
                                Button {
                                    store.toggleBookmarkedThread(r)
                                } label: {
                                    Image(systemName: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.fill" : "bookmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? appearance.palette.accent : appearance.palette.primaryText)
                                        .frame(width: 23, height: 23)
                                        .background {
                                        if appearance.style == .modern {
                                            Circle().fill(appearance.palette.surface)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки")
                                Button {
                                    offlineDownloads.request(r)
                                } label: {
                                    Image(systemName: offlineDownloads.isPreparing(r) ? "hourglass" : offlineDownloads.isActive(r) ? "arrow.down.circle.fill" : offlineDownloads.isDownloaded(r) ? "checkmark.circle.fill" : "arrow.down.circle")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(offlineDownloads.isDownloaded(r) ? appearance.palette.accent : appearance.palette.secondaryText)
                                        .frame(width: 23, height: 23)
                                        .background {
                                        if appearance.style == .modern {
                                            Circle().fill(appearance.palette.surface)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(offlineDownloads.isActive(r) || offlineDownloads.isPreparing(r) || PrivacyMode.isEnabled)
                                .accessibilityLabel(offlineDownloads.isDownloaded(r) ? "Обновить скачанный тред" : "Скачать тред")
                            }
                            .padding(4)
                        }
                    }
                    .contextMenu {
                        Button {
                            store.toggleBookmarkedThread(r)
                        } label: {
                            Label(
                                bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "Убрать из закладок" : "Добавить в закладки",
                                systemImage: bookmarkedThreadIDs.contains("\(r.board)/\(r.num)") ? "bookmark.slash" : "bookmark"
                            )
                        }
                    }
                }
            }
            .padding(appearance.style == .modern ? 10 : appearance.style.isClassicBoardTheme ? 0 : 6)
            .readableWidth(for: appearance.style)
        }
    }

    private func reload(force: Bool = false) async {
        await vm.load(board: board.id, byNum: sort == CatalogSort.newest.rawValue, force: force)
    }
}

/// Карточка треда в режиме сетки.
struct GridCard: View {
    @Environment(\.readerAppearance) private var appearance
    let thread: CatalogThread
    var visited: Bool = false

    @ViewBuilder
    var body: some View {
        if appearance.style == .modern {
            VStack(alignment: .leading, spacing: 4) {
                if let f = thread.files.first {
                    Thumb(file: f)
                } else {
                    Color.gray.opacity(0.15)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(Image(systemName: "text.alignleft").foregroundStyle(.secondary))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Text(thread.title)
                    .font(.caption.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Label("\(thread.postsCount)", systemImage: "bubble.left")
                    Label("\(thread.filesCount)", systemImage: "photo")
                    if thread.views > 0 {
                        Label("\(thread.views)", systemImage: "eye")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .opacity(visited ? 0.6 : 1)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let f = thread.files.first {
                    Thumb(file: f)
                } else {
                    appearance.palette.separator.opacity(0.15)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(Image(systemName: "text.alignleft").foregroundStyle(appearance.palette.secondaryText))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Text(thread.title)
                    .font(.caption.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Label("\(thread.postsCount)", systemImage: "bubble.left")
                    Label("\(thread.filesCount)", systemImage: "photo")
                    if thread.views > 0 {
                        Label("\(thread.views)", systemImage: "eye")
                    }
                }
                .font(.caption2)
                .foregroundStyle(appearance.palette.secondaryText)
            }
            .foregroundStyle(appearance.palette.primaryText)
            .padding(appearance.metrics.cardPadding)
            .background {
                if appearance.style.isClassicBoardTheme {
                    appearance.palette.opPostSurface
                } else {
                    RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                        .fill(appearance.palette.opPostSurface)
                }
            }
            .overlay(alignment: .bottom) {
                if appearance.style.isClassicBoardTheme {
                    Rectangle().fill(appearance.palette.separator).frame(height: 1)
                }
            }
            .opacity(visited ? 0.6 : 1)
        }
    }
}

struct ThreadCard: View {
    @Environment(\.readerAppearance) private var appearance
    let thread: CatalogThread
    var visited: Bool = false
    var thumb: CGFloat = 84

    @ViewBuilder
    var body: some View {
        if appearance.style == .modern {
            // Дословно сохраняем прежнюю компоновку каталога до появления тем.
            VStack(alignment: .leading, spacing: 8) {
                if !thread.subject.isEmpty {
                    Text(thread.subject)
                        .font(.headline)
                        .lineLimit(2)
                }
                if !thread.files.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(thread.files.prefix(4)) { f in
                            Thumb(file: f)
                                .frame(maxWidth: thumb)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !thread.plain.isEmpty {
                    Text(thread.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.left")
                        Text("\(thread.postsCount)").monospacedDigit()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    HStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle")
                        Text("\(thread.filesCount)").monospacedDigit()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    if thread.views > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "eye")
                            Text("\(thread.views)").monospacedDigit()
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    if visited {
                        Image(systemName: "checkmark.circle.fill")
                            .accessibilityLabel("Тред просмотрен")
                            .fixedSize()
                    }
                    Spacer(minLength: 4)
                    Text("№ \(String(thread.num))")
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .opacity(visited ? 0.6 : 1)
        } else {
            VStack(alignment: .leading, spacing: appearance.metrics.postSpacing(readingDensity: 1)) {
                HStack {
                    Text("№ \(thread.num)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(appearance.palette.secondaryText)
                    Spacer(minLength: 0)
                }
                .frame(height: 24)

                if !thread.subject.isEmpty {
                    Text(thread.subject)
                        .font(.headline.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !thread.files.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(thread.files.prefix(4)) { f in
                            Thumb(file: f)
                                .frame(maxWidth: thumb)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !thread.plain.isEmpty {
                    Text(thread.plain)
                        .font(.subheadline)
                        .foregroundStyle(appearance.palette.secondaryText)
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Label("\(thread.postsCount)", systemImage: "bubble.left")
                        .fixedSize(horizontal: true, vertical: false)
                    Label("\(thread.filesCount)", systemImage: "photo.on.rectangle")
                        .fixedSize(horizontal: true, vertical: false)
                    if thread.views > 0 {
                        Label("\(thread.views)", systemImage: "eye")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if visited {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(appearance.palette.accent)
                            .accessibilityLabel("Тред просмотрен")
                    }
                    Spacer(minLength: 4)
                }
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(appearance.palette.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(appearance.palette.primaryText)
            .padding(.horizontal, appearance.metrics.cardPadding)
            .padding(.vertical, appearance.metrics.cardPadding)
            .opacity(visited ? 0.68 : 1)
        }
    }
}

struct GridCard: View {
    @Environment(\.readerAppearance) private var appearance
    let thread: CatalogThread
    var visited: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let f = thread.files.first {
                Thumb(file: f)
            } else {
                appearance.palette.separator.opacity(0.15)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(Image(systemName: "text.alignleft").foregroundStyle(appearance.palette.secondaryText))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text(thread.title)
                .font(.caption.bold())
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                Label("\(thread.postsCount)", systemImage: "bubble.left")
                Label("\(thread.filesCount)", systemImage: "photo")
                if thread.views > 0 {
                    Label("\(thread.views)", systemImage: "eye")
                }
            }
            .font(.caption2)
            .foregroundStyle(appearance.palette.secondaryText)
        }
        .foregroundStyle(appearance.palette.primaryText)
        .padding(appearance.metrics.cardPadding)
        .background {
            if appearance.style == .modern {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .fill(appearance.palette.opPostSurface)
            } else {
                appearance.palette.opPostSurface
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(appearance.palette.separator.opacity(0.9))
                .frame(height: appearance.style == .modern ? 0.5 : 1)
        }
        .opacity(visited ? 0.6 : 1)
    }
}

struct ThreadCard: View {
    @Environment(\.readerAppearance) private var appearance
    let thread: CatalogThread
    var visited: Bool = false
    var thumb: CGFloat = 84

    private var isModern: Bool { appearance.style == .modern }

    var body: some View {
        VStack(alignment: .leading, spacing: appearance.metrics.postSpacing(readingDensity: 1)) {
            if isModern {
                Color.clear.frame(height: 25)
            } else {
                HStack {
                    Text("№ \(thread.num)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(appearance.palette.secondaryText)
                    Spacer(minLength: 0)
                }
                .frame(height: 24)
            }

            if !thread.subject.isEmpty {
                Text(thread.subject)
                    .font(.headline.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !thread.files.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(thread.files.prefix(4)) { f in
                        Thumb(file: f)
                            .frame(maxWidth: thumb)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !thread.plain.isEmpty {
                Text(thread.plain)
                    .font(.subheadline)
                    .foregroundStyle(appearance.palette.secondaryText)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Label("\(thread.postsCount)", systemImage: "bubble.left")
                    .fixedSize(horizontal: true, vertical: false)
                Label("\(thread.filesCount)", systemImage: "photo.on.rectangle")
                    .fixedSize(horizontal: true, vertical: false)
                if thread.views > 0 {
                    Label("\(thread.views)", systemImage: "eye")
                        .fixedSize(horizontal: true, vertical: false)
                }
                if visited {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(appearance.palette.accent)
                        .accessibilityLabel("Тред просмотрен")
                }
                Spacer(minLength: 4)
                if isModern {
                    Text("№ \(thread.num)")
                        .font(.caption.monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(appearance.palette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(appearance.palette.primaryText)
        .padding(.horizontal, appearance.metrics.cardPadding)
        .padding(.vertical, appearance.metrics.cardPadding)
        .background {
            if isModern {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .fill(appearance.palette.opPostSurface)
            } else {
                appearance.palette.opPostSurface
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(appearance.palette.separator.opacity(isModern ? 0.8 : 0.9))
                .frame(height: isModern ? 0.5 : 1)
        }
        .opacity(visited ? 0.68 : 1)
    }
}
