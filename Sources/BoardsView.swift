import SwiftUI

@MainActor
final class BoardsVM: ObservableObject {
    @Published var boards: [Board]
    @Published var fourBoards: [Board]
    @Published var loading = false
    @Published var offline = false
    @Published var usingFallbackBoards = false
    private var loadGeneration = LoadGeneration()

    init() {
        // Не читаем и не декодируем дисковый кэш синхронно при создании экрана.
        // Кэш будет подхвачен в load() на utility-потоке до сетевого обновления.
        boards = Board.fallback
        fourBoards = []
        usingFallbackBoards = true
    }

    func load() async {
        let request = loadGeneration.begin()
        let selectedSource = UserDefaults.standard.integer(forKey: "source")
        loading = true
        defer {
            if loadGeneration.isCurrent(request) { loading = false }
        }

        offline = false

        async let cachedTwoTask = API.shared.cachedBoardsAsync(isFourChan: false)
        async let cachedFourTask = API.shared.cachedBoardsAsync(isFourChan: true)
        let (cachedTwo, cachedFour) = await (cachedTwoTask, cachedFourTask)
        guard !Task.isCancelled, loadGeneration.isCurrent(request) else { return }
        if let cachedTwo {
            boards = cachedTwo
            usingFallbackBoards = false
        } else {
            boards = Board.fallback
            usingFallbackBoards = true
        }
        fourBoards = cachedFour ?? []

        if selectedSource == 1 {
            if let list = await API.shared.fourBoards(),
               !Task.isCancelled, loadGeneration.isCurrent(request) {
                fourBoards = list
            } else if !Task.isCancelled, loadGeneration.isCurrent(request) {
                offline = true
            }
        } else if let list = await API.shared.boards(),
                  !Task.isCancelled, loadGeneration.isCurrent(request) {
            boards = list
            usingFallbackBoards = false
        } else if !Task.isCancelled, loadGeneration.isCurrent(request) {
            offline = true
        }
    }
}

struct BoardsView: View {
    @StateObject private var vm = BoardsVM()
    @State private var navigationPath = NavigationPath()
    @ObservedObject private var store = AppStore.shared
    @State private var search = ""
    @AppStorage("source") private var source = 0
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("hideFavBoards") private var hideFavBoards = false

    private var visible: [Board] {
        (source == 1 ? vm.fourBoards : vm.boards).filter {
            (!hideNSFW || !$0.isNSFW)
                && (search.isEmpty
                    || $0.id.localizedCaseInsensitiveContains(search)
                    || $0.name.localizedCaseInsensitiveContains(search))
        }
    }

    private var favorites: [Board] {
        store.favBoards.compactMap { id in visible.first { $0.id == id } }
    }

    private var pinned: [Board] {
        let keys = store.pinnedBoards.filter { $0.hasPrefix(source == 1 ? "4:" : "2:") }
        return keys.compactMap { key in
            let id = String(key.dropFirst(2))
            return visible.first { $0.id == id }
        }
    }

    private var recent: [Board] {
        store.recentBoards.compactMap { key in
            guard key.hasPrefix(source == 1 ? "4:" : "2:") else { return nil }
            let id = String(key.dropFirst(2))
            return visible.first { $0.id == id }
        }
    }

    private func movePinned(from offsets: IndexSet, to destination: Int) {
        let prefix = source == 1 ? "4:" : "2:"
        let visibleKeys = pinned.map { AppStore.pinnedBoardKey($0.id, source: source) }
        var reordered = visibleKeys
        reordered.move(fromOffsets: offsets, toOffset: destination)
        let visibleSet = Set(visibleKeys)
        var iterator = reordered.makeIterator()
        var keys = store.pinnedBoards
        for index in keys.indices where visibleSet.contains(keys[index]) && keys[index].hasPrefix(prefix) {
            if let next = iterator.next() { keys[index] = next }
        }
        store.pinnedBoards = keys
    }

    private var groups: [(String, [Board])] {
        var order: [String] = []
        var dict: [String: [Board]] = [:]
        for b in visible {
            if dict[b.category] == nil { order.append(b.category) }
            dict[b.category, default: []].append(b)
        }
        return order.map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        let visibleBoards = visible
        let boardByID = Dictionary(visibleBoards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let favoriteBoards = store.favBoards.compactMap { boardByID[$0] }
        let prefix = source == 1 ? "4:" : "2:"
        let pinnedBoards = store.pinnedBoards
            .filter { $0.hasPrefix(prefix) }
            .compactMap { boardByID[String($0.dropFirst(2))] }
        let recentBoards = store.recentBoards
            .filter { $0.hasPrefix(prefix) }
            .compactMap { boardByID[String($0.dropFirst(2))] }
        var groupedBoards: [String: [Board]] = [:]
        var categoryOrder: [String] = []
        for board in visibleBoards {
            if groupedBoards[board.category] == nil { categoryOrder.append(board.category) }
            groupedBoards[board.category, default: []].append(board)
        }
        let boardGroups = categoryOrder.map { ($0, groupedBoards[$0] ?? []) }

        return NavigationStack(path: $navigationPath) {
            List {
                Section {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(source == 1 ? "4chan boards" : "Каталог досок")
                                .font(.title3.bold())
                            Text(source == 1 ? "Выбери раздел и открой каталог тредов" : "Обсуждения, изображения и новые треды")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text("\(visibleBoards.count) досок доступно")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: source == 1 ? "globe.americas.fill" : "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 62, height: 62)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.13), Color.accentColor.opacity(0.035)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 20)
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                Section {
                    NavigationLink(destination: CombinedCatalogView()) {
                        HStack(spacing: 12) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Общий каталог тредов")
                                    .font(.body.weight(.semibold))
                                Text("Одна лента из нескольких досок 2ch и 4chan")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }

                if vm.offline {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.slash")
                            .foregroundStyle(.secondary)
                        Text(source == 1
                             ? "Нет связи. Показан последний сохранённый список досок 4chan."
                             : (vm.usingFallbackBoards
                                ? "Нет связи. Показан встроенный список досок."
                                : "Нет связи. Показан последний сохранённый список досок."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Повторить") { Task { await vm.load() } }
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.vertical, 6)
                }
                if source == 1 && vm.fourBoards.isEmpty {
                    Text(vm.loading
                         ? "Загрузка списка досок 4chan…"
                         : "Не удалось загрузить список досок 4chan. Потяните вниз, чтобы повторить.")
                        .foregroundStyle(.secondary)
                }
                if search.isEmpty && !recentBoards.isEmpty {
                    Section {
                        ForEach(recentBoards) { boardRow($0) }
                    } header: {
                        HStack {
                            Text("Недавние")
                            Spacer()
                            Button("Очистить") { store.clearRecentBoards() }
                                .font(.caption)
                        }
                    }
                }
                if search.isEmpty && !pinnedBoards.isEmpty {
                    Section("Закреплённые") {
                        ForEach(pinnedBoards) { boardRow($0) }
                            .onMove(perform: movePinned)
                    }
                }
                if search.isEmpty && !favoriteBoards.isEmpty && !hideFavBoards {
                    Section("Избранное") {
                        ForEach(favoriteBoards) { boardRow($0) }
                    }
                }
                ForEach(boardGroups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { boardRow($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .background(TabBarAutoHide())
            .navigationTitle(source == 1 ? "4chan" : "2ch.su")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Поиск доски")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    RefreshButton { await vm.load() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .principal) {
                    Picker("Сайт", selection: $source) {
                        Text("2ch").tag(0)
                        Text("4chan").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
            }
            .refreshable { await vm.load() }
            .task(id: source) { await vm.load() }
            // Регистрация назначений должна находиться внутри содержимого NavigationStack.
            .navigationDestination(for: Board.self) { board in
                CatalogView(board: board)
                    .onAppear { store.visitBoard(board.id, source: source) }
            }
            .navigationDestination(for: ThreadRef.self) { ThreadView(ref: $0) }
        }
    }

    private func boardRow(_ board: Board) -> some View {
        let fav = store.isFavBoard(board.id)
        return Button {
            // Сбрасываем поиск в той же транзакции, что и переход:
            // старый search drawer не должен мигать поверх каталога.
            search = ""
            navigationPath.append(board)
        } label: {
            HStack(spacing: 12) {
                Text("/\(FourChan.raw(board.id))/")
                    .font(.system(.caption, design: .monospaced).bold())
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                    .frame(width: 76, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(board.name)
                    if !board.info.isEmpty {
                        Text(board.info)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if fav {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            Button {
                store.toggleFavBoard(board.id)
            } label: {
                Label(fav ? "Убрать" : "В избранное", systemImage: fav ? "star.slash" : "star")
            }
            .tint(.yellow)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                store.togglePinnedBoard(board.id, source: source)
            } label: {
                Label(
                    store.isPinnedBoard(board.id, source: source) ? "Открепить" : "Закрепить",
                    systemImage: store.isPinnedBoard(board.id, source: source) ? "pin.slash" : "pin"
                )
            }
            .tint(.orange)
        }
    }
}
