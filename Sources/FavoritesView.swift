import SwiftUI

private struct FavFetchResult: Sendable {
    let id: String
    let postNums: [Int]?
    let isGone: Bool
}

private func fetchFavoriteThread(id: String, board: String, num: Int) async -> FavFetchResult {
    do {
        let posts = try await API.shared.thread(board: board, num: num)
        return FavFetchResult(id: id, postNums: posts.map { $0.num }.sorted(), isGone: false)
    } catch {
        return FavFetchResult(id: id, postNums: nil, isGone: error.isNotFound)
    }
}

/// Проверка избранных тредов: сколько в них новых постов.
@MainActor
final class FavStatusVM: ObservableObject {
    @Published var nums: [String: [Int]] = [:]
    @Published var gone: Set<String> = []
    @Published var checking = false
    private var lastCheck = Date.distantPast

    private static let maxConcurrentRequests = 3

    func refresh(_ threads: [FavThread], force: Bool) async {
        guard !checking else { return }
        if !force && Date().timeIntervalSince(lastCheck) < 30 { return }
        guard !threads.isEmpty else {
            lastCheck = Date()
            return
        }

        checking = true
        defer { checking = false }

        // Не создаём сотни одновременных запросов: поддерживаем небольшое
        // фиксированное число workers и запускаем следующий тред по мере завершения.
        var updatedNums = nums
        var updatedGone = gone
        await withTaskGroup(of: FavFetchResult.self) { group in
            var iterator = threads.makeIterator()

            func enqueue(_ thread: FavThread, into group: inout TaskGroup<FavFetchResult>) {
                let id = thread.id
                let board = thread.board
                let num = thread.num
                group.addTask {
                    await fetchFavoriteThread(id: id, board: board, num: num)
                }
            }

            for _ in 0..<min(Self.maxConcurrentRequests, threads.count) {
                guard let thread = iterator.next() else { break }
                enqueue(thread, into: &group)
            }

            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let postNums = result.postNums {
                    updatedNums[result.id] = postNums
                    updatedGone.remove(result.id)
                } else if result.isGone {
                    updatedGone.insert(result.id)
                }

                if let next = iterator.next() {
                    enqueue(next, into: &group)
                }
            }
        }

        guard !Task.isCancelled else { return }
        nums = updatedNums
        gone = updatedGone
        lastCheck = Date()
        if UserDefaults.standard.bool(forKey: "autoRemoveGone") {
            let ids = updatedGone
            AppStore.shared.favThreads.removeAll { ids.contains($0.id) }
        }
    }

    /// nil — тред ни разу не открывали; иначе число новых постов.
    func unread(_ t: FavThread) -> Int? {
        guard let list = nums[t.id] else { return nil }
        let last = ReadStore.shared.lastRead(board: t.board, num: t.num) ?? 0
        if last == 0 { return nil }
        // Номера постов отсортированы при загрузке: считаем непрочитанные
        // бинарным поиском, не создавая временный массив для каждой строки.
        var low = 0
        var high = list.count
        while low < high {
            let middle = low + (high - low) / 2
            if list[middle] <= last {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return list.count - low
    }

    func total(_ t: FavThread) -> Int? {
        guard let list = nums[t.id] else { return nil }
        return max(0, list.count - 1)
    }
}

struct FavoritesView: View {
    @ObservedObject private var store = AppStore.shared
    @StateObject private var status = FavStatusVM()
    @State private var tick = 0
    @AppStorage("favSort") private var favSort = 0
    @AppStorage("favGroup") private var favGroup = false
    @AppStorage("slowConnection") private var slow = false
    @State private var search = ""
    @State private var showingNewGroup = false
    @State private var newGroupName = ""

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filteredBoards: [String] {
        guard !query.isEmpty else { return store.favBoards }
        return store.favBoards.filter { id in
            let b = board(id)
            return id.localizedCaseInsensitiveContains(query)
                || b.name.localizedCaseInsensitiveContains(query)
        }
    }

    private static let fallbackBoardsByID = Dictionary(
        Board.fallback.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private func board(_ id: String) -> Board {
        Self.fallbackBoardsByID[id] ?? Board(id: id, name: id, category: "")
    }

    private var threads: [FavThread] {
        switch favSort {
        case 1: return Array(store.favThreads.reversed())
        case 2: return store.favThreads.sorted { $0.num > $1.num }
        case 3: return store.favThreads.sorted { $0.num < $1.num }
        case 4: return store.favThreads.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        default: return store.favThreads
        }
    }

    private var filteredThreads: [FavThread] {
        guard !query.isEmpty else { return threads }
        return threads.filter { t in
            t.title.localizedCaseInsensitiveContains(query)
                || t.board.localizedCaseInsensitiveContains(query)
                || board(t.board).name.localizedCaseInsensitiveContains(query)
                || String(t.num).contains(query)
        }
    }

    private func deleteBoards(at offsets: IndexSet) {
        let ids = offsets.compactMap { filteredBoards.indices.contains($0) ? filteredBoards[$0] : nil }
        store.favBoards.removeAll { ids.contains($0) }
    }

    var body: some View {
        let displayedBoards = filteredBoards
        let displayedThreads = filteredThreads
        var groupedThreadsByBoard: [String: [FavThread]] = [:]
        for thread in displayedThreads {
            groupedThreadsByBoard[thread.board, default: []].append(thread)
        }
        let groupedThreads = groupedThreadsByBoard.keys.sorted().map {
            ($0, groupedThreadsByBoard[$0] ?? [])
        }

        return NavigationStack {
            Group {
                if store.favBoards.isEmpty && store.favThreads.isEmpty {
                    EmptyStateView(
                        icon: "star",
                        title: "Пока ничего нет",
                        message: "Добавляйте доски и треды в избранное свайпом вправо или через контекстное меню."
                    )
                } else if displayedBoards.isEmpty && displayedThreads.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "Ничего не найдено",
                        message: "Попробуйте изменить запрос. Поиск учитывает названия и номера тредов, а также доски."
                    )
                } else {
                    List {
                        if !displayedBoards.isEmpty {
                            Section("Доски") {
                                ForEach(displayedBoards, id: \.self) { id in
                                    let b = board(id)
                                    NavigationLink(value: b) {
                                        HStack(spacing: 12) {
                                            Text(displayBoard(id))
                                                .font(.system(.body, design: .monospaced))
                                                .foregroundStyle(.tint)
                                                .frame(width: 64, alignment: .leading)
                                            Text(b.name)
                                            if let group = store.favoriteBoardGroups[id] {
                                                Spacer()
                                                Text(group).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .contextMenu {
                                        Menu("Группа") {
                                            Button("Без группы") { store.assignFavoriteBoard(id, to: nil) }
                                            ForEach(store.favoriteGroupNames, id: \.self) { group in
                                                Button(group) { store.assignFavoriteBoard(id, to: group) }
                                            }
                                            Button("Создать группу…") { showingNewGroup = true }
                                        }
                                    }
                                }
                                .onDelete(perform: deleteBoards)
                            }
                        }
                        if !displayedThreads.isEmpty {
                            if favGroup {
                                ForEach(groupedThreads, id: \.0) { group in
                                    Section(displayBoard(group.0)) {
                                        ForEach(group.1) { threadRow($0) }
                                    }
                                }
                            } else {
                                Section("Треды") {
                                    ForEach(displayedThreads) { threadRow($0) }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle("Избранное")
            .searchable(text: $search, prompt: "Поиск по избранному")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    RefreshButton { await status.refresh(store.favThreads, force: true) }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Сортировка", selection: $favSort) {
                            Text("Сначала новые").tag(0)
                            Text("Сначала старые").tag(1)
                            Text("По номеру треда (новые)").tag(2)
                            Text("По номеру треда (старые)").tag(3)
                            Text("По названию").tag(4)
                        }
                        Toggle("Группировать треды по доскам", isOn: $favGroup)
                        Menu("Группы досок") {
                            Button("Создать группу…") { showingNewGroup = true }
                            if !store.favoriteGroupNames.isEmpty {
                                ForEach(store.favoriteGroupNames, id: \.self) { group in
                                    Button(role: .destructive) {
                                        store.deleteFavoriteGroup(group)
                                    } label: {
                                        Label("Удалить «\(group)»", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle")
                    }
                }
            }
            .alert("Новая группа досок", isPresented: $showingNewGroup) {
                TextField("Название", text: $newGroupName)
                Button("Создать") {
                    store.createFavoriteGroup(newGroupName)
                    newGroupName = ""
                }
                Button("Отмена", role: .cancel) { newGroupName = "" }
            }
            .refreshable { await status.refresh(store.favThreads, force: true) }
            .task { if !slow { await status.refresh(store.favThreads, force: false) } }
            .onAppear { tick += 1 }
            .appDestinations()
        }
    }

    private func threadRow(_ t: FavThread) -> some View {
        NavigationLink(value: t.ref) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).lineLimit(2)
                    Text("\(displayBoard(t.board)) № \(String(t.num))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                badge(for: t)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.favThreads.removeAll { $0.id == t.id }
            } label: {
                Label("Удалить", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func badge(for t: FavThread) -> some View {
        let _ = tick
        if status.gone.contains(t.id) {
            Text("утонул")
                .font(.caption)
                .foregroundStyle(.red)
        } else if let n = status.unread(t) {
            if n > 0 {
                Text("+\(n)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.blue, in: Capsule())
            }
        } else if let total = status.total(t) {
            Text(repliesText(total))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
