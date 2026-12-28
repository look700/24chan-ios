import SwiftUI

private struct CombinedCatalogItem: Identifiable, Sendable {
    let board: Board
    let thread: CatalogThread

    var id: String { "\(board.id)/\(thread.num)" }
    var ref: ThreadRef { ThreadRef(board: board.id, num: thread.num, title: thread.title) }
}

struct BoardThreadCatalog: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var boardIDs: [String]
}

/// All screens in the combined-catalog flow are pushed as values onto the
/// owning tab's NavigationStack. This avoids mixing destination-based links
/// with value-based thread navigation in the same stack.
enum CombinedCatalogNavigationRoute: Hashable {
    case catalog
    case feed(catalog: BoardThreadCatalog, availableBoards: [Board])
}

extension View {
    func combinedCatalogNavigationDestinations() -> some View {
        navigationDestination(for: CombinedCatalogNavigationRoute.self) { route in
            switch route {
            case .catalog:
                CombinedCatalogView()
            case let .feed(catalog, availableBoards):
                CombinedCatalogFeedView(catalog: catalog, availableBoards: availableBoards)
            }
        }
    }
}

private enum BoardThreadCatalogPersistence {
    private static let key = "boardThreadCatalogs.v1"

    static func load() -> [BoardThreadCatalog] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let catalogs = try? JSONDecoder().decode([BoardThreadCatalog].self, from: data) else {
            return []
        }
        return catalogs
    }

    static func save(_ catalogs: [BoardThreadCatalog]) {
        guard let data = try? JSONEncoder().encode(catalogs) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private struct CombinedCatalogResult: Sendable {
    let board: Board
    let threads: [CatalogThread]
    let error: String?
    let usedCache: Bool
}

private struct CombinedBoardSourceResult: Sendable {
    let isFourChan: Bool
    let boards: [Board]?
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
    private var hasLoadedCatalogs = false

    private nonisolated static func loadBoardSource(isFourChan: Bool) async -> [Board]? {
        await withTaskGroup(of: [Board]?.self) { group in
            group.addTask {
                if isFourChan {
                    return await API.shared.fourBoards()
                }
                return await API.shared.boards()
            }
            // A dead domain must not hold the catalog screen hostage while the
            // other source is already usable. Cancellation interrupts URLSession
            // and its retry loop when the deadline wins.
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: 12_000_000_000)
                } catch {
                    return nil
                }
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    func loadBoards() async {
        boardsGeneration += 1
        let request = boardsGeneration
        loadingBoards = true
        boards = []
        boardLoadOffline = false
        defer {
            if request == boardsGeneration { loadingBoards = false }
        }

        var twoBoards: [Board] = []
        var fourBoards: [Board] = []
        var twoUnavailable = false
        var fourUnavailable = false

        await withTaskGroup(of: CombinedBoardSourceResult.self) { group in
            group.addTask {
                CombinedBoardSourceResult(
                    isFourChan: false,
                    boards: await Self.loadBoardSource(isFourChan: false)
                )
            }
            group.addTask {
                CombinedBoardSourceResult(
                    isFourChan: true,
                    boards: await Self.loadBoardSource(isFourChan: true)
                )
            }

            for await result in group {
                guard !Task.isCancelled, request == boardsGeneration else {
                    group.cancelAll()
                    return
                }

                var sourceBoards = result.boards
                if sourceBoards == nil {
                    sourceBoards = await API.shared.cachedBoardsAsync(isFourChan: result.isFourChan)
                }

                if result.isFourChan {
                    fourBoards = sourceBoards ?? []
                    fourUnavailable = result.boards == nil
                } else {
                    twoBoards = sourceBoards ?? Board.fallback
                    twoUnavailable = result.boards == nil
                }

                var seen = Set<String>()
                boards = (twoBoards + fourBoards).filter { seen.insert($0.id).inserted }
                boardLoadOffline = twoUnavailable || fourUnavailable
            }
        }
    }

    func loadCatalogs(for selected: [Board], force: Bool = false) async {
        let selectedIDs = Set(selected.map(\.id))
        guard force || !hasLoadedCatalogs || selectedIDs != loadedBoardIDs else { return }
        generation += 1
        let request = generation
        if selectedIDs != loadedBoardIDs {
            loadedBoardIDs = selectedIDs
            items = []
            itemsRevision += 1
        }

        guard !selected.isEmpty else {
            items = []
            itemsRevision += 1
            failedBoards = []
            usedOfflineCache = false
            loadingCatalogs = false
            hasLoadedCatalogs = true
            return
        }

        loadingCatalogs = true
        defer {
            if request == generation { loadingCatalogs = false }
        }
        failedBoards = []
        usedOfflineCache = false

        var results: [CombinedCatalogResult] = []
        var failures: [String] = []
        var usedCache = false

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
                results.append(result)
                if result.error != nil { failures.append(result.board.id) }
                if result.usedCache { usedCache = true }
                if let next = iterator.next() { enqueue(next, into: &group) }
            }
        }

        guard request == generation, !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) { () -> [CombinedCatalogItem] in
            var combined: [CombinedCatalogItem] = []
            combined.reserveCapacity(results.reduce(0) { $0 + $1.threads.count })
            for result in results {
                guard !Task.isCancelled else { return [] }
                combined.append(contentsOf: result.threads.map {
                    CombinedCatalogItem(board: result.board, thread: $0)
                })
            }
            combined.sort {
                $0.thread.timestamp == $1.thread.timestamp
                    ? $0.thread.num > $1.thread.num
                    : $0.thread.timestamp > $1.thread.timestamp
            }
            return combined
        }
        let combined = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard request == generation, !Task.isCancelled else { return }
        items = combined
        itemsRevision += 1
        failedBoards = failures
        usedOfflineCache = usedCache
        hasLoadedCatalogs = true
    }
}

struct CombinedCatalogView: View {
    @Environment(\.readerAppearance) private var appearance
    @Environment(\.isActiveAppTab) private var isActiveAppTab
    @StateObject private var vm = CombinedCatalogVM()
    @State private var catalogs: [BoardThreadCatalog] = []
    @State private var showingCreate = false
    @State private var renamingCatalog: BoardThreadCatalog?
    @State private var renameText = ""
    @State private var deletingCatalog: BoardThreadCatalog?

    var body: some View {
        List {
            if vm.loadingBoards && vm.boards.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Загрузка списка досок…")
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if vm.boards.isEmpty {
                EmptyStateView(
                    icon: "wifi.slash",
                    title: "Не удалось загрузить доски",
                    message: "Проверьте соединение и нажмите кнопку обновления, чтобы повторить загрузку."
                )
                .listRowBackground(Color.clear)
            } else if catalogs.isEmpty {
                EmptyStateView(
                    icon: "square.stack.3d.up",
                    title: "Каталогов пока нет",
                    message: "Нажмите +, выберите доски и создайте свой общий каталог тредов."
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(catalogs) { catalog in
                    NavigationLink(
                        value: CombinedCatalogNavigationRoute.feed(
                            catalog: catalog,
                            availableBoards: catalog.boardIDs.compactMap { id in
                                vm.boards.first { $0.id == id }
                            }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(catalog.name)
                                .font(.headline)
                                .foregroundStyle(appearance.palette.primaryText)
                            Text(boardSummary(catalog))
                                .font(.subheadline)
                                .foregroundStyle(appearance.palette.secondaryText)
                                .lineLimit(2)
                            Text("Досок: \(catalog.boardIDs.count)")
                                .font(.caption)
                                .foregroundStyle(appearance.palette.secondaryText)
                        }
                        .padding(.vertical, 5)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            deletingCatalog = catalog
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                        Button {
                            renamingCatalog = catalog
                            renameText = catalog.name
                        } label: {
                            Label("Переименовать", systemImage: "pencil")
                        }
                        .tint(appearance.palette.accent)
                    }
                    .contextMenu {
                        Button {
                            renamingCatalog = catalog
                            renameText = catalog.name
                        } label: {
                            Label("Переименовать", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            deletingCatalog = catalog
                        } label: {
                            Label("Удалить каталог", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .background(TabBarAutoHide(suspended: !isActiveAppTab))
        .navigationTitle("Каталог тредов")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingCreate = true
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
                .disabled(vm.boards.isEmpty)
                .accessibilityLabel("Создать общий каталог")
            }
            ToolbarItem(placement: .navigationBarLeading) {
                RefreshButton { await vm.loadBoards() }
            }
        }
        .sheet(isPresented: $showingCreate) {
            CreateBoardThreadCatalogView(boards: vm.boards) { name, boardIDs in
                let catalog = BoardThreadCatalog(
                    id: UUID().uuidString,
                    name: name,
                    boardIDs: boardIDs.sorted()
                )
                catalogs.append(catalog)
                BoardThreadCatalogPersistence.save(catalogs)
            }
            .presentationDragIndicator(.visible)
        }
        .alert("Переименовать каталог", isPresented: Binding(
            get: { renamingCatalog != nil },
            set: { if !$0 { renamingCatalog = nil } }
        )) {
            TextField("Название", text: $renameText)
            Button("Сохранить") {
                guard let catalog = renamingCatalog,
                      let index = catalogs.firstIndex(where: { $0.id == catalog.id }) else { return }
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                catalogs[index].name = name
                BoardThreadCatalogPersistence.save(catalogs)
                renamingCatalog = nil
            }
            Button("Отмена", role: .cancel) { renamingCatalog = nil }
        }
        .confirmationDialog(
            "Удалить общий каталог «\(deletingCatalog?.name ?? "")»?",
            isPresented: Binding(
                get: { deletingCatalog != nil },
                set: { if !$0 { deletingCatalog = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                guard let catalog = deletingCatalog else { return }
                catalogs.removeAll { $0.id == catalog.id }
                BoardThreadCatalogPersistence.save(catalogs)
                deletingCatalog = nil
            }
            Button("Отмена", role: .cancel) { deletingCatalog = nil }
        } message: {
            Text("Удалится только этот каталог и сохранённый в нём список досок.")
        }
        .task {
            catalogs = BoardThreadCatalogPersistence.load()
            await vm.loadBoards()
        }
    }

    private func boardSummary(_ catalog: BoardThreadCatalog) -> String {
        let names = catalog.boardIDs.map { id in
            if let board = vm.boards.first(where: { $0.id == id }) {
                return "\(displayBoard(id)) \(board.name)"
            }
            return displayBoard(id)
        }
        return names.joined(separator: " · ")
    }
}

private struct CreateBoardThreadCatalogView: View {
    @Environment(\.readerAppearance) private var appearance
    let boards: [Board]
    let onCreate: (String, [String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedBoardIDs: Set<String> = []
    @State private var search = ""

    private var filteredBoards: [Board] {
        guard !search.isEmpty else { return boards }
        return boards.filter {
            $0.id.localizedCaseInsensitiveContains(search)
                || $0.name.localizedCaseInsensitiveContains(search)
                || $0.category.localizedCaseInsensitiveContains(search)
        }
    }

    private var groups: [(String, [Board])] {
        let grouped = Dictionary(grouping: filteredBoards, by: \.category)
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !selectedBoardIDs.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Название") {
                    TextField("Например, «Игры и развлечения»", text: $name)
                        .textInputAutocapitalization(.sentences)
                }
                Section {
                    HStack {
                        Text("Выбрано досок")
                        Spacer()
                        Text("\(selectedBoardIDs.count)")
                            .foregroundStyle(appearance.palette.secondaryText)
                            .monospacedDigit()
                    }
                    if !selectedBoardIDs.isEmpty {
                        Text(selectedBoardIDs.sorted().map(displayBoard).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(appearance.palette.secondaryText)
                    }
                    Button("Снять все") { selectedBoardIDs.removeAll() }
                        .disabled(selectedBoardIDs.isEmpty)
                } header: {
                    Text("Доски")
                } footer: {
                    Text("Треды выбранных досок будут собраны в одну общую ленту. Один и тот же каталог можно создать независимо от других.")
                }
                ForEach(groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { board in
                            Button {
                                if selectedBoardIDs.contains(board.id) {
                                    selectedBoardIDs.remove(board.id)
                                } else {
                                    selectedBoardIDs.insert(board.id)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(displayBoard(board.id))
                                            .font(.system(.subheadline, design: .monospaced))
                                            .foregroundStyle(appearance.palette.primaryText)
                                        Text(board.name)
                                            .font(.caption)
                                            .foregroundStyle(appearance.palette.secondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: selectedBoardIDs.contains(board.id)
                                          ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedBoardIDs.contains(board.id) ? appearance.palette.accent : appearance.palette.secondaryText)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .compactSearch(text: $search, prompt: "Поиск доски")
            .navigationTitle("Новый общий каталог")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !selectedBoardIDs.isEmpty else { return }
                        onCreate(trimmed, Array(selectedBoardIDs))
                        dismiss()
                    }
                    .disabled(!canCreate)
                }
            }
        }
    }
}

private struct CombinedCatalogFeedView: View {
    @Environment(\.readerAppearance) private var appearance
    let catalog: BoardThreadCatalog
    let availableBoards: [Board]
    @Environment(\.isActiveAppTab) private var isActiveAppTab
    @AppStorage("autoRefreshCatalog") private var autoRefreshCatalog = false
    @AppStorage("slowConnection") private var slowConnection = false
    @State private var isScreenVisible = false
    @StateObject private var vm = CombinedCatalogVM()
    @State private var search = ""
    @State private var sort = 0

    private var selectedBoards: [Board] {
        catalog.boardIDs.compactMap { id in availableBoards.first { $0.id == id } }
    }

    private var unavailableBoardIDs: [String] {
        let availableIDs = Set(availableBoards.map(\.id))
        return Array(Set(catalog.boardIDs.filter { !availableIDs.contains($0) } + vm.failedBoards)).sorted()
    }

    private var unavailableBoardsMessage: String? {
        guard !unavailableBoardIDs.isEmpty else { return nil }
        let names = unavailableBoardIDs.map(displayBoard).joined(separator: ", ")
        return "Не удалось загрузить данные с досок: \(names). Проверьте соединение и нажмите обновить. Если доски отсутствуют в списке, вернитесь назад и обновите список досок."
    }

    @State private var visibleItems: [CombinedCatalogItem] = []
    @State private var filterTask: Task<Void, Never>?
    @State private var filterGeneration = 0

    private func rebuildVisibleItems() {
        filterGeneration += 1
        let request = filterGeneration
        filterTask?.cancel()
        filterTask = nil

        let source = vm.items
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let ordering = sort
        guard !source.isEmpty else {
            visibleItems = []
            return
        }

        let worker = Task.detached(priority: .userInitiated) { () -> [CombinedCatalogItem] in
            var matching = source.filter { item in
                Task.isCancelled == false && (
                    query.isEmpty
                        || item.thread.title.localizedCaseInsensitiveContains(query)
                        || item.thread.plain.localizedCaseInsensitiveContains(query)
                        || item.board.id.localizedCaseInsensitiveContains(query)
                        || item.board.name.localizedCaseInsensitiveContains(query)
                        || String(item.thread.num).contains(query)
                )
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
            visibleItems = result
            filterTask = nil
        }
    }

    var body: some View {
        Group {
            if vm.loadingCatalogs && vm.items.isEmpty {
                ProgressView("Загрузка общего каталога…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty && !vm.loadingCatalogs {
                if let unavailableBoardsMessage {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "Не все доски доступны",
                        message: unavailableBoardsMessage
                    )
                } else {
                    EmptyStateView(
                        icon: "text.magnifyingglass",
                        title: "Тредов не найдено",
                        message: search.isEmpty
                            ? "В выбранных досках пока нет доступных тредов."
                            : "Попробуйте изменить поисковый запрос."
                    )
                }
            } else {
                List {
                    if let unavailableBoardsMessage {
                        Section {
                            Label(
                                unavailableBoardsMessage,
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(appearance.palette.secondaryText)
                        }
                    }
                    ForEach(visibleItems) { item in
                        NavigationLink(value: item.ref) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(displayBoard(item.board.id))
                                        .font(.system(.caption, design: .monospaced).bold())
                                        .foregroundStyle(appearance.palette.accent)
                                    Text(item.board.name)
                                        .font(.caption)
                                        .foregroundStyle(appearance.palette.secondaryText)
                                        .lineLimit(1)
                                }
                                ThreadCard(thread: item.thread, thumb: 76)
                                .padding(.top, 24)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .listRowBackground(appearance.palette.surface)
                .tint(appearance.palette.accent)
                .background(appearance.palette.canvas)
                .background(TabBarAutoHide(suspended: !isActiveAppTab))
                .overlay(alignment: .top) {
                    if vm.usedOfflineCache || vm.boardLoadOffline {
                        Text("Часть данных показана из сохранённой копии")
                            .font(.footnote)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(appearance.palette.surface, in: Capsule())
                            .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                            .padding(.top, 5)
                    }
                }
            }
        }
        .navigationTitle(catalog.name)
        .navigationBarTitleDisplayMode(.inline)
        .compactSearch(text: $search, prompt: "Поиск по тредам и доскам")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                RefreshButton { await vm.loadCatalogs(for: selectedBoards, force: true) }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Сортировка", selection: $sort) {
                        Text("Сначала новые").tag(0)
                        Text("По ответам").tag(1)
                        Text("По файлам").tag(2)
                        Text("По просмотрам").tag(3)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
        }
        .refreshable { await vm.loadCatalogs(for: selectedBoards, force: true) }
        .onAppear {
            isScreenVisible = true
            rebuildVisibleItems()
        }
        .onChange(of: vm.itemsRevision) { _ in rebuildVisibleItems() }
        .onChange(of: search) { _ in rebuildVisibleItems() }
        .onChange(of: sort) { _ in rebuildVisibleItems() }
        .onDisappear {
            isScreenVisible = false
            filterGeneration += 1
            filterTask?.cancel()
            filterTask = nil
        }
        .task(id: "\(isActiveAppTab)-\(isScreenVisible)-\(autoRefreshCatalog)-\(slowConnection)") {
            await vm.loadCatalogs(for: selectedBoards)
            guard autoRefreshCatalog && !slowConnection && isActiveAppTab && isScreenVisible else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                if isActiveAppTab && isScreenVisible {
                    await vm.loadCatalogs(for: selectedBoards, force: true)
                }
            }
        }
    }
}
