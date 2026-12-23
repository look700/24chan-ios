import SwiftUI

private struct CombinedCatalogItem: Identifiable, Sendable {
    let board: Board
    let thread: CatalogThread
    var id: String { "\(board.id)/\(thread.num)" }

    var ref: ThreadRef {
        ThreadRef(board: board.id, num: thread.num, title: thread.title)
    }
}

private struct SavedCombinedCatalog: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var boardIDs: [String]
    var sort: Int
}

private struct CombinedCatalogResult: Sendable {
    let board: Board
    let threads: [CatalogThread]
    let error: String?
    let usedCache: Bool
}

@MainActor
private final class CombinedCatalogVM: ObservableObject {
    @Published var boards: [Board] = []
    @Published var items: [CombinedCatalogItem] = []
    @Published private(set) var itemsRevision = 0
    @Published var loadingBoards = false
    @Published var loadingCatalogs = false
    @Published var boardLoadOffline = false
    @Published var failedBoards: [String] = []
    @Published var usedOfflineCache = false

    private var generation = 0
    private var boardsGeneration = 0
    private var loadedBoardIDs: Set<String> = []

    func loadBoards() async {
        boardsGeneration += 1
        let request = boardsGeneration
        loadingBoards = true
        defer {
            if request == boardsGeneration { loadingBoards = false }
        }

        async let twoTask = API.shared.boards()
        async let fourTask = API.shared.fourBoards()
        let (two, four) = await (twoTask, fourTask)
        guard !Task.isCancelled, request == boardsGeneration else { return }

        let twoBoards: [Board]
        if let two {
            twoBoards = two
        } else {
            twoBoards = await API.shared.cachedBoardsAsync(isFourChan: false) ?? Board.fallback
        }
        let fourBoards: [Board]
        if let four {
            fourBoards = four
        } else {
            fourBoards = await API.shared.cachedBoardsAsync(isFourChan: true) ?? []
        }
        guard !Task.isCancelled, request == boardsGeneration else { return }
        var seen = Set<String>()
        boards = (twoBoards + fourBoards).filter { seen.insert($0.id).inserted }
        boardLoadOffline = two == nil || four == nil
    }

    func loadCatalogs(for selected: [Board]) async {
        generation += 1
        let request = generation
        let selectedIDs = Set(selected.map(\.id))
        if selectedIDs != loadedBoardIDs {
            loadedBoardIDs = selectedIDs
            items = []
            itemsRevision += 1
        }
        guard !selected.isEmpty else {
            failedBoards = []
            usedOfflineCache = false
            loadingCatalogs = false
            return
        }

        loadingCatalogs = true
        defer {
            if request == generation { loadingCatalogs = false }
        }
        failedBoards = []
        usedOfflineCache = false
        var collectedResults: [CombinedCatalogResult] = []
        var collectedFailedBoards: [String] = []
        var loadedOfflineCache = false

        await withTaskGroup(of: CombinedCatalogResult.self) { group in
            var iterator = selected.makeIterator()

            func enqueue(_ board: Board, into group: inout TaskGroup<CombinedCatalogResult>) {
                group.addTask {
                    do {
                        let threads = try await API.shared.catalog(board: board.id, byNum: false)
                        return CombinedCatalogResult(board: board, threads: threads, error: nil, usedCache: false)
                    } catch {
                        guard !Task.isCancelled else {
                            return CombinedCatalogResult(board: board, threads: [], error: nil, usedCache: false)
                        }
                        if let cached = await API.shared.cachedCatalogAsync(board: board.id, byNum: false),
                           !Task.isCancelled {
                            return CombinedCatalogResult(board: board, threads: cached, error: nil, usedCache: true)
                        }
                        guard !Task.isCancelled else {
                            return CombinedCatalogResult(board: board, threads: [], error: nil, usedCache: false)
                        }
                        return CombinedCatalogResult(
                            board: board,
                            threads: [],
                            error: error.localizedDescription,
                            usedCache: false
                        )
                    }
                }
            }

            for _ in 0..<min(3, selected.count) {
                guard let board = iterator.next() else { break }
                enqueue(board, into: &group)
            }

            while let result = await group.next() {
                guard request == generation, !Task.isCancelled else {
                    group.cancelAll()
                    break
                }

                collectedResults.append(result)
                if result.error != nil {
                    collectedFailedBoards.append(result.board.id)
                }
                if result.usedCache { loadedOfflineCache = true }

                if let next = iterator.next() {
                    enqueue(next, into: &group)
                }
            }
        }

        guard request == generation, !Task.isCancelled else { return }
        let processingTask = Task.detached(priority: .userInitiated) { () -> [CombinedCatalogItem] in
            var result: [CombinedCatalogItem] = []
            let total = collectedResults.reduce(0) { $0 + $1.threads.count }
            result.reserveCapacity(total)
            for boardResult in collectedResults {
                guard !Task.isCancelled else { return [] }
                result.append(contentsOf: boardResult.threads.map {
                    CombinedCatalogItem(board: boardResult.board, thread: $0)
                })
            }
            result.sort {
                if $0.thread.timestamp != $1.thread.timestamp {
                    return $0.thread.timestamp > $1.thread.timestamp
                }
                return $0.thread.num > $1.thread.num
            }
            return result
        }
        let processedItems = await withTaskCancellationHandler {
            await processingTask.value
        } onCancel: {
            processingTask.cancel()
        }
        guard request == generation, !Task.isCancelled else { return }
        // Тяжёлое преобразование и сортировка не блокируют главный поток.
        // В SwiftUI публикуем итог одним обновлением после проверки поколения.
        items = processedItems
        itemsRevision += 1
        failedBoards = collectedFailedBoards
        usedOfflineCache = loadedOfflineCache
    }
}

struct CombinedCatalogView: View {
    init(
        selectionKey: String = "combinedCatalogBoards",
        catalogTitle: String = "Общий каталог",
        preselectFavorites: Bool = true
    ) {
        self.selectionKey = selectionKey
        self.catalogTitle = catalogTitle
        self.preselectFavorites = preselectFavorites
    }

    @StateObject private var vm = CombinedCatalogVM()
    @ObservedObject private var store = AppStore.shared
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @State private var savedSelection = ""
    let selectionKey: String
    let catalogTitle: String
    let preselectFavorites: Bool
    @State private var selectedBoardIDs: Set<String> = []
    @State private var showingBoardPicker = false
    @State private var boardsReady = false
    @State private var search = ""
    @State private var rebuildTask: Task<Void, Never>?
    @State private var filterTask: Task<Void, Never>?
    @State private var filterGeneration = 0
    @State private var sort = 0
    @State private var savedCatalogs: [SavedCombinedCatalog] = []
    @State private var activeCatalogID: String?
    @State private var showingCatalogName = false
    @State private var catalogName = ""
    @State private var renamingCatalogID: String?

    private var activeCatalog: SavedCombinedCatalog? {
        savedCatalogs.first { $0.id == activeCatalogID }
    }

    private func persistCatalogs() {
        guard let data = try? JSONEncoder().encode(savedCatalogs) else { return }
        UserDefaults.standard.set(data, forKey: "savedCombinedCatalogs.v1")
        UserDefaults.standard.set(activeCatalogID, forKey: "activeCombinedCatalogID.v1")
    }

    private func requestNewCatalog() {
        renamingCatalogID = nil
        catalogName = ""
        showingCatalogName = true
    }

    private func requestRename(_ catalog: SavedCombinedCatalog) {
        renamingCatalogID = catalog.id
        catalogName = catalog.name
        showingCatalogName = true
    }

    private func confirmCatalogName() {
        let name = catalogName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let id = renamingCatalogID,
           let index = savedCatalogs.firstIndex(where: { $0.id == id }) {
            savedCatalogs[index].name = name
        } else {
            let catalog = SavedCombinedCatalog(
                id: UUID().uuidString,
                name: name,
                boardIDs: selectedBoardIDs.sorted(),
                sort: sort
            )
            savedCatalogs.append(catalog)
            activeCatalogID = catalog.id
        }
        persistCatalogs()
        renamingCatalogID = nil
    }

    private func updateActiveCatalog() {
        guard let id = activeCatalogID,
              let index = savedCatalogs.firstIndex(where: { $0.id == id }) else { return }
        savedCatalogs[index].boardIDs = selectedBoardIDs.sorted()
        savedCatalogs[index].sort = sort
        persistCatalogs()
    }

    private func selectCatalog(_ catalog: SavedCombinedCatalog) {
        activeCatalogID = catalog.id
        selectedBoardIDs = Set(catalog.boardIDs)
        sort = min(3, max(0, catalog.sort))
        UserDefaults.standard.set(activeCatalogID, forKey: "activeCombinedCatalogID.v1")
        guard boardsReady else { return }
        Task { await vm.loadCatalogs(for: selectedBoards) }
    }

    private func deleteCatalog(_ catalog: SavedCombinedCatalog) {
        savedCatalogs.removeAll { $0.id == catalog.id }
        if activeCatalogID == catalog.id { activeCatalogID = nil }
        persistCatalogs()
    }

    private var selectedBoards: [Board] {
        vm.boards.filter { selectedBoardIDs.contains($0.id) }
    }

    @State private var cachedVisibleItems: [CombinedCatalogItem] = []

    private var visibleItems: [CombinedCatalogItem] { cachedVisibleItems }

    /// Фильтрация и сортировка большого объединённого каталога выполняются
    /// в фоне; старый результат не применяется после смены запроса или настроек.
    private func rebuildVisibleItems() {
        filterGeneration &+= 1
        let request = filterGeneration
        filterTask?.cancel()
        filterTask = nil

        let source = vm.items
        guard !source.isEmpty else {
            cachedVisibleItems = []
            return
        }

        let words = store.hiddenWords
        let hidden = store.hiddenThreads
        let rules = store.filterRules
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let ordering = sort

        let worker = Task.detached(priority: .userInitiated) { () -> [CombinedCatalogItem] in
            var evaluators: [String: ContentFilterEvaluator] = [:]
            for boardID in Set(source.map { $0.board.id }) {
                evaluators[boardID] = ContentFilterEvaluator(
                    board: boardID,
                    hiddenWords: words,
                    hiddenThreads: hidden,
                    exceptions: [],
                    rules: rules
                )
            }

            var matching: [CombinedCatalogItem] = []
            matching.reserveCapacity(source.count)
            for item in source {
                guard !Task.isCancelled else { return [] }
                if evaluators[item.board.id]?.isHidden(item.thread) == true { continue }
                if !query.isEmpty
                    && !item.thread.subject.localizedCaseInsensitiveContains(query)
                    && !item.thread.plain.localizedCaseInsensitiveContains(query)
                    && !item.board.id.localizedCaseInsensitiveContains(query)
                    && !item.board.name.localizedCaseInsensitiveContains(query)
                    && !String(item.thread.num).contains(query) {
                    continue
                }
                matching.append(item)
            }

            guard !Task.isCancelled else { return [] }
            switch ordering {
            case 1:
                matching.sort {
                    $0.thread.postsCount == $1.thread.postsCount
                        ? $0.thread.timestamp > $1.thread.timestamp
                        : $0.thread.postsCount > $1.thread.postsCount
                }
            case 2:
                matching.sort {
                    $0.thread.filesCount == $1.thread.filesCount
                        ? $0.thread.timestamp > $1.thread.timestamp
                        : $0.thread.filesCount > $1.thread.filesCount
                }
            case 3:
                matching.sort {
                    $0.thread.views == $1.thread.views
                        ? $0.thread.timestamp > $1.thread.timestamp
                        : $0.thread.views > $1.thread.views
                }
            default:
                matching.sort {
                    $0.thread.timestamp == $1.thread.timestamp
                        ? $0.thread.num > $1.thread.num
                        : $0.thread.timestamp > $1.thread.timestamp
                }
            }
            return matching
        }

        filterTask = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, filterGeneration == request else { return }
            cachedVisibleItems = result
            filterTask = nil
        }
    }

    private func scheduleVisibleItemsRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            rebuildVisibleItems()
            rebuildTask = nil
        }
    }

    @ViewBuilder
    private var catalogContent: some View {
            if vm.loadingBoards && vm.boards.isEmpty {
                ProgressView("Загрузка списка досок…")
            } else if selectedBoardIDs.isEmpty {
                EmptyStateView(
                    icon: "square.stack.3d.up",
                    title: "Выберите доски",
                    message: "Общий каталог объединяет треды выбранных досок 2ch и 4chan в одной ленте."
                )
            } else if vm.loadingCatalogs && vm.items.isEmpty {
                ProgressView("Загрузка каталогов…")
            } else if visibleItems.isEmpty && !vm.loadingCatalogs {
                EmptyStateView(
                    icon: "text.magnifyingglass",
                    title: "Нет тредов",
                    message: "Проверьте выбранные доски, поисковый запрос или подключение к интернету."
                )
            } else {
                List {
                    if !vm.failedBoards.isEmpty {
                        Section {
                            Label(
                                "Не удалось загрузить: " + vm.failedBoards.map { displayBoard($0) }.joined(separator: ", "),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(visibleItems) { item in
                        HStack(spacing: 8) {
                            NavigationLink(value: item.ref) {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(displayBoard(item.board.id))
                                            .font(.system(.caption, design: .monospaced).bold())
                                            .foregroundStyle(.tint)
                                        Text(item.board.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    ThreadCard(
                                        thread: item.thread,
                                        visited: ReadStore.shared.isVisited(board: item.board.id, num: item.thread.num),
                                        thumb: 76
                                    )
                                    .padding(.top, 29)
                                }
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .topTrailing) {
                                HStack(spacing: 4) {
                                    Button {
                                        store.toggleBookmarkedThread(item.ref)
                                    } label: {
                                        Image(systemName: store.isBookmarkedThread(item.ref) ? "bookmark.fill" : "bookmark")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(store.isBookmarkedThread(item.ref) ? Color.accentColor : Color.secondary)
                                            .frame(width: 23, height: 23)
                                            .background(.regularMaterial, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(store.isBookmarkedThread(item.ref) ? "Убрать из закладок" : "Добавить в закладки")
                                    Button {
                                        offlineDownloads.request(item.ref)
                                    } label: {
                                        Image(systemName: offlineDownloads.isPreparing(item.ref) ? "hourglass" : offlineDownloads.isActive(item.ref) ? "arrow.down.circle.fill" : offlineDownloads.isDownloaded(item.ref) ? "checkmark.circle.fill" : "arrow.down.circle")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(offlineDownloads.isDownloaded(item.ref) ? Color.green : Color.secondary)
                                            .frame(width: 23, height: 23)
                                            .background(.regularMaterial, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(offlineDownloads.isActive(item.ref) || offlineDownloads.isPreparing(item.ref) || PrivacyMode.isEnabled)
                                    .accessibilityLabel(offlineDownloads.isDownloaded(item.ref) ? "Обновить скачанный тред" : "Скачать тред")
                                }
                                .padding(.top, 2)
                                .padding(.trailing, 2)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .overlay(alignment: .top) {
                    if vm.usedOfflineCache || vm.boardLoadOffline {
                        Text("Часть данных загружена из сохранённой копии или недоступна")
                            .font(.footnote)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 5)
                    }
                }
            }
    }

    var body: some View {
        catalogContent
        .onAppear { scheduleVisibleItemsRebuild() }
        .onChange(of: vm.itemsRevision) { _ in scheduleVisibleItemsRebuild() }
        .onChange(of: vm.loadingCatalogs) { loading in
            if !loading { scheduleVisibleItemsRebuild() }
        }
        .onChange(of: search) { _ in scheduleVisibleItemsRebuild() }
        .onDisappear {
            rebuildTask?.cancel()
            rebuildTask = nil
            filterGeneration &+= 1
            filterTask?.cancel()
            filterTask = nil
        }
        .onChange(of: sort) { _ in scheduleVisibleItemsRebuild() }
        .onChange(of: store.hiddenThreads) { _ in scheduleVisibleItemsRebuild() }
        .onChange(of: store.hiddenWords) { _ in scheduleVisibleItemsRebuild() }
        .onChange(of: store.filterRules) { _ in scheduleVisibleItemsRebuild() }
        .navigationTitle(activeCatalog?.name ?? catalogTitle)
        .navigationBarTitleDisplayMode(.inline)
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
        .compactSearch(text: $search, prompt: "Поиск по тредам и доскам")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                RefreshButton {
                    await vm.loadCatalogs(for: selectedBoards)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    if !savedCatalogs.isEmpty {
                        Menu("Мои подборки") {
                            ForEach(savedCatalogs) { catalog in
                                Button {
                                    selectCatalog(catalog)
                                } label: {
                                    if catalog.id == activeCatalogID {
                                        Label(catalog.name, systemImage: "checkmark")
                                    } else {
                                        Text(catalog.name)
                                    }
                                }
                            }
                        }
                        Menu("Управление подборками") {
                            ForEach(savedCatalogs) { catalog in
                                Menu(catalog.name) {
                                    Button("Переименовать") { requestRename(catalog) }
                                    Button("Удалить", role: .destructive) { deleteCatalog(catalog) }
                                }
                            }
                        }
                        if activeCatalogID != nil {
                            Button {
                                updateActiveCatalog()
                            } label: {
                                Label("Обновить текущую подборку", systemImage: "square.and.arrow.down")
                            }
                        }
                        Divider()
                    }
                    Button {
                        requestNewCatalog()
                    } label: {
                        Label("Сохранить текущую подборку как новую", systemImage: "bookmark")
                    }
                    Divider()
                    Picker("Сортировка", selection: $sort) {
                        Text("Сначала новые").tag(0)
                        Text("По ответам").tag(1)
                        Text("По файлам").tag(2)
                        Text("По просмотрам").tag(3)
                    }
                    if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            store.saveSearch(search)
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
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingBoardPicker = true
                } label: {
                    Image(systemName: "square.stack.3d.up")
                }
                .accessibilityLabel("Выбрать доски каталога")
            }
        }
        .sheet(isPresented: $showingBoardPicker, onDismiss: reloadSelected) {
            CombinedBoardPicker(boards: vm.boards, selection: $selectedBoardIDs)
        }
        .alert(renamingCatalogID == nil ? "Сохранить подборку" : "Переименовать подборку", isPresented: $showingCatalogName) {
            TextField("Название", text: $catalogName)
            Button("Сохранить") { confirmCatalogName() }
            Button("Отмена", role: .cancel) { renamingCatalogID = nil }
        } message: {
            Text("Подборка сохранит выбранные доски и порядок сортировки.")
        }
        .refreshable { await vm.loadCatalogs(for: selectedBoards) }
        .task {
            if let data = UserDefaults.standard.data(forKey: "savedCombinedCatalogs.v1"),
               let decoded = try? JSONDecoder().decode([SavedCombinedCatalog].self, from: data) {
                savedCatalogs = decoded
            }
            activeCatalogID = UserDefaults.standard.string(forKey: "activeCombinedCatalogID.v1")
            if let active = activeCatalog, selectedBoardIDs.isEmpty {
                selectedBoardIDs = Set(active.boardIDs)
                sort = min(3, max(0, active.sort))
            }
            savedSelection = UserDefaults.standard.string(forKey: selectionKey) ?? ""
            if selectedBoardIDs.isEmpty, !savedSelection.isEmpty {
                selectedBoardIDs = Set(savedSelection.split(separator: ",").map(String.init))
            }
            await vm.loadBoards()
            boardsReady = true
            if selectedBoardIDs.isEmpty && preselectFavorites {
                let favorites = store.favBoards.filter { id in vm.boards.contains { $0.id == id } }
                selectedBoardIDs = Set(favorites.prefix(5))
            }
            if selectedBoardIDs.isEmpty {
                showingBoardPicker = true
            } else {
                await vm.loadCatalogs(for: selectedBoards)
            }
        }
        .onChange(of: selectedBoardIDs) { value in
            savedSelection = value.sorted().joined(separator: ",")
            UserDefaults.standard.set(savedSelection, forKey: selectionKey)
        }
    }


    private func reloadSelected() {
        guard boardsReady, !selectedBoardIDs.isEmpty else { return }
        Task { await vm.loadCatalogs(for: selectedBoards) }
    }
}

private struct CombinedBoardPicker: View {
    let boards: [Board]
    @Binding var selection: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [Board] {
        guard !search.isEmpty else { return boards }
        return boards.filter {
            $0.id.localizedCaseInsensitiveContains(search)
                || $0.name.localizedCaseInsensitiveContains(search)
                || $0.category.localizedCaseInsensitiveContains(search)
        }
    }

    private var groups: [(String, [Board])] {
        let grouped = Dictionary(grouping: filtered, by: \.category)
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Отметьте несколько досок. Их каталоги будут объединены в общую ленту.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("Выбрано: \(selection.count)")
                        Spacer()
                        Button("Снять все") { selection.removeAll() }
                            .font(.footnote)
                    }
                }
                ForEach(groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { board in
                            Button {
                                if selection.contains(board.id) {
                                    selection.remove(board.id)
                                } else {
                                    selection.insert(board.id)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(displayBoard(board.id))
                                            .font(.system(.subheadline, design: .monospaced))
                                        Text(board.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selection.contains(board.id) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.tint)
                                    } else {
                                        Image(systemName: "circle")
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Доски каталога")
            .navigationBarTitleDisplayMode(.inline)
            .compactSearch(text: $search, prompt: "Поиск доски")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}
