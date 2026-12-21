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

    private var grouped: [(String, [FavThread])] {
        var dict: [String: [FavThread]] = [:]
        for thread in filteredThreads {
            dict[thread.board, default: []].append(thread)
        }
        let keys = dict.keys.sorted()
        var result: [(String, [FavThread])] = []
        result.reserveCapacity(keys.count)
        for key in keys {
            result.append((key, dict[key] ?? []))
        }
        return result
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

struct HistoryView: View {
    @ObservedObject private var store = AppStore.shared
    @State private var search = ""

    private var filteredHistory: [HistoryEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.history }
        return store.history.filter { item in
            item.title.localizedCaseInsensitiveContains(query)
                || item.board.localizedCaseInsensitiveContains(query)
                || displayBoard(item.board).localizedCaseInsensitiveContains(query)
                || String(item.num).contains(query)
        }
    }

    private func deleteHistory(at offsets: IndexSet, from displayed: [HistoryEntry]) {
        let ids = Set(offsets.compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil })
        store.history.removeAll { ids.contains($0.id) }
    }

    var body: some View {
        let displayedHistory = filteredHistory
        return NavigationStack {
            Group {
                if store.history.isEmpty {
                    EmptyStateView(
                        icon: "clock.arrow.circlepath",
                        title: "История пока пуста",
                        message: "Открытые треды будут появляться здесь. Историю можно отключить в настройках приватности."
                    )
                } else if displayedHistory.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "Ничего не найдено",
                        message: "Попробуйте изменить запрос или очистить строку поиска."
                    )
                } else {
                    List {
                        ForEach(displayedHistory) { h in
                            NavigationLink(value: h.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.title).lineLimit(2)
                                    HStack(spacing: 6) {
                                        Text("\(displayBoard(h.board)) № \(String(h.num))")
                                        Text("·")
                                        Text(h.date, style: .relative)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { deleteHistory(at: $0, from: displayedHistory) }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle("История")
            .searchable(text: $search, prompt: "Поиск по истории")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !store.history.isEmpty {
                        Button("Очистить", role: .destructive) { store.history = [] }
                    }
                }
            }
            .appDestinations()
        }
    }
}

private struct ArchiveEntryLookup: Sendable {
    let id: String
    let board: String
    let num: Int
}

private struct ArchiveIntegritySnapshot: Sendable {
    let bytes: Int
    let freeBytes: Int?
    let missingThreads: Set<String>
    let missingByEntry: [String: Int]
    let missingFiles: Int
}

/// Быстрый список открытых тредов — восстанавливается после перезапуска.
struct OfflineArchiveView: View {
    @StateObject private var archive = OfflineArchiveStore.shared
    @State private var retryingID: String?
    @State private var archiveMessage: String?
    @State private var integrity: ArchiveIntegritySnapshot?

    var body: some View {
        List {
            if archive.entries.isEmpty {
                EmptyStateView(
                    icon: "archivebox",
                    title: "Архив пуст",
                    message: "Откройте тред и выберите «Сохранить тред офлайн». Его копия останется доступна без интернета."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    HStack {
                        Label("Размер архива", systemImage: "externaldrive")
                        Spacer()
                        Text(integrity.map { DiskCache.sizeText($0.bytes) } ?? "Проверка…")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let free = integrity?.freeBytes {
                        HStack {
                            Label("Свободно на устройстве", systemImage: "internaldrive")
                            Spacer()
                            Text(DiskCache.sizeText(free))
                                .monospacedDigit()
                                .foregroundStyle(free < 512 * 1024 * 1024 ? Color.orange : Color.secondary)
                        }
                        if free < 512 * 1024 * 1024 {
                            Text("На устройстве мало свободного места. Перед сохранением больших тредов освободите место, чтобы архив не оказался неполным.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    let missingThreads = integrity?.missingThreads.count ?? 0
                    let missingFiles = integrity?.missingFiles ?? 0
                    HStack {
                        Label("Тредов: \(archive.entries.count)", systemImage: "text.bubble")
                        Spacer()
                        if integrity == nil {
                            ProgressView()
                        } else if missingThreads + missingFiles == 0 {
                            Label("Проверка пройдена", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("Проблем: \(missingThreads + missingFiles)", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                    Text("Архив не удаляется автоматической очисткой кэша. Удаляйте ненужные треды вручную; недостающие вложения можно дозагрузить через контекстное меню.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(archive.entries) { entry in
                    NavigationLink(value: entry.ref) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.title.isEmpty ? "Тред №\(entry.num)" : entry.title)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                if integrity?.missingThreads.contains(entry.id) == true {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel("Нет сохранённой копии треда")
                                } else if let missing = integrity?.missingByEntry[entry.id] {
                                    if missing == 0 {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                            .accessibilityLabel("Все вложения сохранены")
                                    } else {
                                        Text("Нет файлов: \(missing)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.orange)
                                    }
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            HStack(spacing: 6) {
                                Text("/\(entry.board)/")
                                    .font(.system(.caption, design: .monospaced))
                                Text("№ \(entry.num)")
                                    .font(.caption.monospacedDigit())
                                Text("·")
                                Text("Сохранён ")
                                    .font(.caption)
                                Text(entry.archivedAt, style: .relative)
                                    .font(.caption)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button {
                            guard retryingID == nil else { return }
                            retryingID = entry.id
                            Task {
                                defer { retryingID = nil }
                                do {
                                    let result = try await API.shared.archiveThread(board: entry.board, num: entry.num)
                                    archive.add(entry.ref)
                                    archiveMessage = result.missingFiles == 0
                                        ? "Архив обновлён. Все вложения сохранены."
                                        : "Тред сохранён, но не удалось загрузить файлов: \(result.missingFiles). Можно повторить попытку."
                                } catch {
                                    archiveMessage = "Не удалось обновить архив: \(error.localizedDescription)"
                                }
                            }
                        } label: {
                            Label("Дозагрузить недостающие файлы", systemImage: "arrow.down.circle")
                        }
                        .disabled(retryingID != nil)
                    }
                }
                .onDelete { offsets in
                    let entries = offsets.compactMap { archive.entries.indices.contains($0) ? archive.entries[$0] : nil }
                    for entry in entries { archive.remove(entry) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Офлайн-архив")
        .task(id: archive.entries) {
            integrity = nil
            let entries = archive.entries.map {
                ArchiveEntryLookup(id: $0.id, board: $0.board, num: $0.num)
            }
            let worker = Task.detached(priority: .utility) { () -> ArchiveIntegritySnapshot in
                let bytes = DiskCache.bucketSize("archiveThreads") + DiskCache.bucketSize("archiveMedia")
                let freeBytes = DiskCache.availableCapacityBytes()
                var missingThreads = Set<String>()
                var missingByEntry: [String: Int] = [:]
                var allMissingFiles = Set<String>()

                for entry in entries {
                    guard !Task.isCancelled else { break }
                    guard let posts = API.shared.cachedArchivedThread(board: entry.board, num: entry.num) else {
                        missingThreads.insert(entry.id)
                        continue
                    }
                    var entryMissing = Set<String>()
                    for post in posts {
                        for file in post.files {
                            guard !Task.isCancelled else { break }
                            let key = API.shared.url(file.path)?.absoluteString
                                ?? "invalid:\(entry.id):\(file.path)"
                            if key.hasPrefix("invalid:") || DiskCache.localURL("archiveMedia", key: key) == nil {
                                entryMissing.insert(key)
                                allMissingFiles.insert(key)
                            }
                        }
                        if Task.isCancelled { break }
                    }
                    missingByEntry[entry.id] = entryMissing.count
                }

                return ArchiveIntegritySnapshot(
                    bytes: bytes,
                    freeBytes: freeBytes,
                    missingThreads: missingThreads,
                    missingByEntry: missingByEntry,
                    missingFiles: allMissingFiles.count
                )
            }
            let snapshot = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            integrity = snapshot
        }
        .appDestinations()
        .alert("Офлайн-архив", isPresented: Binding(
            get: { archiveMessage != nil },
            set: { if !$0 { archiveMessage = nil } }
        )) {
            Button("OK", role: .cancel) { archiveMessage = nil }
        } message: {
            Text(archiveMessage ?? "")
        }
    }
}

struct MyPostsView: View {
    @State private var entries = MyPosts.entries()
    @State private var search = ""
    @State private var confirmClear = false

    private var filtered: [MyPostEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.board.localizedCaseInsensitiveContains(query)
                || displayBoard($0.board).localizedCaseInsensitiveContains(query)
                || String($0.num).contains(query)
        }
    }

    var body: some View {
        let displayedEntries = filtered
        return List {
            if displayedEntries.isEmpty {
                EmptyStateView(
                    icon: "person.crop.rectangle",
                    title: entries.isEmpty ? "Своих постов пока нет" : "Ничего не найдено",
                    message: entries.isEmpty
                        ? "После успешной отправки посты будут автоматически появляться здесь."
                        : "Измените поисковый запрос."
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(displayedEntries) { entry in
                    NavigationLink(value: ThreadRef(
                        board: entry.board,
                        num: entry.num,
                        title: "Мой пост №\(entry.num)",
                        targetPost: entry.num
                    )) {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.rectangle.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("/\(entry.board)/ · № \(entry.num)")
                                    .font(.body.monospaced())
                                    .foregroundStyle(.primary)
                                Text("Открыть тред на своём посте")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            MyPosts.remove(entry)
                            entries = MyPosts.entries()
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Мои посты")
        .searchable(text: $search, prompt: "Поиск по доске или номеру")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !entries.isEmpty {
                    Button("Очистить", role: .destructive) { confirmClear = true }
                }
            }
        }
        .confirmationDialog("Удалить список своих постов?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить список", role: .destructive) {
                MyPosts.clear()
                entries = []
            }
            Button("Отмена", role: .cancel) {}
        }
        .onAppear { entries = MyPosts.entries() }
    }
}

struct OpenThreadsView: View {
    @StateObject private var tabs = OpenThreadStore.shared
    @ObservedObject private var store = AppStore.shared
    @State private var search = ""
    @State private var confirmClearBookmarks = false
    @AppStorage("openThreadSort") private var sortMode = 0

    private var activityByID: [String: OpenThreadEntry] {
        Dictionary(tabs.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var filtered: [FavThread] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = store.bookmarkedThreads.filter {
            query.isEmpty
                || $0.title.localizedCaseInsensitiveContains(query)
                || $0.board.localizedCaseInsensitiveContains(query)
                || displayBoard($0.board).localizedCaseInsensitiveContains(query)
                || String($0.num).contains(query)
        }
        switch sortMode {
        case 1:
            return matching.sorted {
                let lhs = activityByID[$0.id]
                let rhs = activityByID[$1.id]
                let leftCount = lhs?.unreadCount ?? 0
                let rightCount = rhs?.unreadCount ?? 0
                if leftCount != rightCount { return leftCount > rightCount }
                return (lhs?.lastActivity ?? .distantPast) > (rhs?.lastActivity ?? .distantPast)
            }
        case 2:
            return matching.sorted {
                (activityByID[$0.id]?.lastActivity ?? .distantPast)
                    > (activityByID[$1.id]?.lastActivity ?? .distantPast)
            }
        default:
            return matching
        }
    }

    private func delete(at offsets: IndexSet, from displayed: [FavThread]) {
        let ids = Set(offsets.compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil })
        store.bookmarkedThreads.removeAll { ids.contains($0.id) }
    }

    var body: some View {
        let displayedThreads = filtered
        return NavigationStack {
            Group {
                if store.bookmarkedThreads.isEmpty {
                    EmptyStateView(
                        icon: "bookmark",
                        title: "Нет закладок",
                        message: "Добавляйте нужные треды через меню с тремя точками внутри треда или значок закладки в каталоге."
                    )
                } else if displayedThreads.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "Ничего не найдено",
                        message: "Измените поисковый запрос."
                    )
                } else {
                    List {
                        ForEach(displayedThreads) { thread in
                            BookmarkedThreadRow(thread: thread, activity: activityByID[thread.id])
                        }
                        .onDelete { delete(at: $0, from: displayedThreads) }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle("Закладки")
            .searchable(text: $search, prompt: "Поиск по закладкам")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(destination: MyPostsView()) {
                        Image(systemName: "person.crop.rectangle")
                    }
                    .accessibilityLabel("Мои посты")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(destination: OfflineArchiveView()) {
                        Image(systemName: "archivebox")
                    }
                    .accessibilityLabel("Офлайн-архив")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Сортировка", selection: $sortMode) {
                            Text("Недавно добавленные").tag(0)
                            Text("Сначала с новыми ответами").tag(1)
                            Text("По последней активности").tag(2)
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Сортировка закладок")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !store.bookmarkedThreads.isEmpty {
                        Button(role: .destructive) {
                            confirmClearBookmarks = true
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .accessibilityLabel("Очистить закладки")
                    }
                }
            }
            .confirmationDialog(
                "Удалить все закладки?",
                isPresented: $confirmClearBookmarks,
                titleVisibility: .visible
            ) {
                Button("Удалить все", role: .destructive) { store.clearBookmarkedThreads() }
                Button("Отмена", role: .cancel) {}
            }
            .appDestinations()
        }
    }
}

private struct BookmarkedThreadRow: View {
    let thread: FavThread
    let activity: OpenThreadEntry?

    var body: some View {
        NavigationLink(value: thread.ref) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(thread.title.isEmpty ? "Тред №\(thread.num)" : thread.title)
                        .lineLimit(2)
                    Text("/\(thread.board)/ · № \(thread.num)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: activity?.activityStatus.symbol ?? "questionmark.circle")
                        Text(activity?.activityStatus.title ?? "Нет данных")
                        if let lastActivity = activity?.lastActivity {
                            Text("·")
                            Text(lastActivity, style: .relative)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(activity?.activityStatus == .active ? Color.green : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 4)
                if let count = activity?.unreadCount, count > 0 {
                    Text("+\(count)")
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .fixedSize()
                        .accessibilityLabel("\(count) новых ответов")
                }
            }
            .contentShape(Rectangle())
        }
    }
}