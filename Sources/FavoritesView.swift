import SwiftUI

private enum FavoritesSection: String, CaseIterable, Identifiable {
    case boards, catalog, groups
    var id: String { rawValue }
    var title: String {
        switch self {
        case .boards: return "Доски"
        case .catalog: return "Каталог тредов"
        case .groups: return "Группы досок"
        }
    }
}

@MainActor
private final class FavoritesBoardsVM: ObservableObject {
    @Published var boards: [Board] = []
    @Published var loading = false

    func load() async {
        loading = true
        defer { loading = false }
        async let twoTask = API.shared.boards()
        async let fourTask = API.shared.fourBoards()
        let (two, four) = await (twoTask, fourTask)
        guard !Task.isCancelled else { return }
        let twoBoards: [Board]
        if let two { twoBoards = two }
        else { twoBoards = await API.shared.cachedBoardsAsync(isFourChan: false) ?? Board.fallback }
        let fourBoards: [Board]
        if let four { fourBoards = four }
        else { fourBoards = await API.shared.cachedBoardsAsync(isFourChan: true) ?? [] }
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        boards = (twoBoards + fourBoards).filter { seen.insert($0.id).inserted }
    }
}

struct FavoritesView: View {
    @Environment(\.readerAppearance) private var appearance
    @StateObject private var vm = FavoritesBoardsVM()
    @ObservedObject private var store = AppStore.shared
    @State private var section: FavoritesSection = .boards
    @State private var search = ""
    @State private var showingBoardPicker = false
    @State private var navigationPath = NavigationPath()
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("favoritesShowBoards") private var showBoardsSection = true
    @AppStorage("favoritesShowCatalog") private var showCatalogSection = true
    @AppStorage("favoritesShowGroups") private var showGroupsSection = true

    private var visibleSections: [FavoritesSection] {
        FavoritesSection.allCases.filter { item in
            switch item {
            case .boards: return showBoardsSection
            case .catalog: return showCatalogSection
            case .groups: return showGroupsSection
            }
        }
    }

    private func normalizeSection() {
        if !showBoardsSection && !showCatalogSection && !showGroupsSection {
            showBoardsSection = true
        }
        if !visibleSections.contains(section) {
            section = visibleSections.first ?? .boards
        }
    }

    private var favoriteBoards: [Board] {
        store.favBoards.compactMap { id in
            if let board = vm.boards.first(where: { $0.id == id }) { return board }
            return Board(id: id, name: displayBoard(id), category: FourChan.isFour(id) ? "4chan" : "2ch")
        }.filter { !hideNSFW || !$0.isNSFW }
    }

    private var displayedBoards: [Board] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return favoriteBoards }
        return favoriteBoards.filter {
            $0.id.localizedCaseInsensitiveContains(query)
                || $0.name.localizedCaseInsensitiveContains(query)
                || $0.category.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                if visibleSections.count > 1 {
                    Picker("Избранное", selection: $section) {
                        ForEach(visibleSections) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                Group {
                    switch section {
                    case .boards: boardsContent
                    case .catalog: CombinedCatalogView()
                    case .groups: FavoriteBoardGroupsView()
                    }
                }
            }
            .navigationTitle(section.title)
            .toolbar {
                if section == .boards {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showingBoardPicker = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Добавить доски в избранное")
                    }
                }
            }
            .sheet(isPresented: $showingBoardPicker) {
                FavoritesBoardPicker(boards: vm.boards, loading: vm.loading)
                    .presentationDragIndicator(.visible)
            }
            .navigationDestination(for: Board.self) { board in
                CatalogView(board: board, onOpenThread: { thread in
                    navigationPath.append(thread)
                })
                    .onAppear { store.visitBoard(board.id, source: FourChan.isFour(board.id) ? 1 : 0) }
            }
            .navigationDestination(for: ThreadRef.self) { ThreadView(ref: $0) }
            .combinedCatalogNavigationDestinations()
            .onReceive(NotificationCenter.default.publisher(for: .reader2chTabReselected)) { notification in
                guard notification.object as? String == AppTab.favorites.rawValue else { return }
                navigationPath = NavigationPath()
            }
            .task { await vm.load() }
            .onAppear { normalizeSection() }
            .onChange(of: showBoardsSection) { _ in normalizeSection() }
            .onChange(of: showCatalogSection) { _ in normalizeSection() }
            .onChange(of: showGroupsSection) { _ in normalizeSection() }
            .readerAutoHidesTabBar()
            .id(section.rawValue)
            .background(appearance.palette.canvas.ignoresSafeArea())
        }
    }

    private var boardsContent: some View {
        List {
            if displayedBoards.isEmpty {
                EmptyStateView(
                    icon: "star",
                    title: favoriteBoards.isEmpty ? "Избранных досок пока нет" : "Ничего не найдено",
                    message: favoriteBoards.isEmpty
                        ? "Нажмите «+» сверху, найдите нужные доски и добавьте их сюда."
                        : "Измените поисковый запрос."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(displayedBoards) { board in
                        NavigationLink(value: board) {
                            HStack(spacing: 12) {
                                Text("/\(FourChan.raw(board.id))/")
                                    .font(.system(.caption, design: .monospaced).bold())
                                    .foregroundStyle(appearance.palette.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(appearance.palette.accent.opacity(0.10), in: Capsule())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(board.name)
                                    Text(board.category).font(.caption).foregroundStyle(appearance.palette.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { displayedBoards.indices.contains($0) ? displayedBoards[$0].id : nil })
                        store.removeFavoriteBoards(ids)
                    }
                } header: { Text("Ваши доски") }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .compactSearch(text: $search, prompt: "Поиск по избранным доскам")
    }
}


private struct FavoriteBoardGroupsView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = AppStore.shared
    @State private var creating = false
    @State private var name = ""
    var body: some View {
        List {
            if store.favoriteGroupNames.isEmpty {
                EmptyStateView(icon: "folder", title: "Групп пока нет", message: "Создайте группу и распределите по ней избранные доски.")
                    .listRowBackground(Color.clear)
            }
            ForEach(store.favoriteGroupNames, id: \.self) { group in
                NavigationLink {
                    FavoriteBoardGroupDetailView(groupName: group)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group)
                            Text("\(store.favoriteBoardGroups.values.filter { $0 == group }.count) досок")
                                .font(.caption).foregroundStyle(appearance.palette.secondaryText)
                        }
                    } icon: { Image(systemName: "folder.fill").foregroundStyle(appearance.palette.accent) }
                }
                .contextMenu {
                    Button(role: .destructive) { store.deleteFavoriteGroup(group) } label: {
                        Label("Удалить группу", systemImage: "trash")
                    }
                }
            }
            .onDelete { offsets in
                let names = offsets.compactMap { store.favoriteGroupNames.indices.contains($0) ? store.favoriteGroupNames[$0] : nil }
                names.forEach(store.deleteFavoriteGroup)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { name = ""; creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Создать группу досок")
            }
        }
        .alert("Новая группа", isPresented: $creating) {
            TextField("Название группы", text: $name)
            Button("Создать") { store.createFavoriteGroup(name) }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Название должно быть непустым и уникальным. Максимум 40 символов.") }
    }
}

private struct FavoriteBoardGroupDetailView: View {
    @Environment(\.readerAppearance) private var appearance
    let groupName: String
    @ObservedObject private var store = AppStore.shared
    @State private var showingPicker = false
    private var boards: [Board] {
        store.favBoards.filter { store.favoriteBoardGroups[$0] == groupName }
            .map { Board(id: $0, name: displayBoard($0), category: FourChan.isFour($0) ? "4chan" : "2ch") }
    }
    var body: some View {
        List {
            if boards.isEmpty {
                EmptyStateView(icon: "folder", title: "Группа пуста", message: "Добавьте в неё доски из избранного.")
                    .listRowBackground(Color.clear)
            }
            ForEach(boards) { board in
                NavigationLink(value: board) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("/\(FourChan.raw(board.id))/").font(.system(.subheadline, design: .monospaced).bold())
                        Text(board.name).font(.caption).foregroundStyle(appearance.palette.secondaryText)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { store.assignFavoriteBoard(board.id, to: nil) } label: {
                        Label("Убрать из группы", systemImage: "folder.badge.minus")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
        .navigationTitle(groupName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingPicker = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Добавить доску в группу")
            }
        }
        .sheet(isPresented: $showingPicker) {
            FavoriteBoardGroupPicker(groupName: groupName)
                .presentationDragIndicator(.visible)
        }
    }
}

private struct FavoriteBoardGroupPicker: View {
    @Environment(\.readerAppearance) private var appearance
    let groupName: String
    @ObservedObject private var store = AppStore.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.favBoards, id: \.self) { id in
                    Button {
                        store.assignFavoriteBoard(id, to: groupName)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("/\(FourChan.raw(id))/").font(.system(.subheadline, design: .monospaced))
                                Text(displayBoard(id)).font(.caption).foregroundStyle(appearance.palette.secondaryText)
                            }
                            Spacer()
                            if store.favoriteBoardGroups[id] == groupName {
                                Image(systemName: "checkmark").foregroundStyle(appearance.palette.accent)
                            }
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
            .navigationTitle("Добавить доску")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Готово") { dismiss() } } }
        }
    }
}

private struct FavoritesBoardPicker: View {
    @Environment(\.readerAppearance) private var appearance
    let boards: [Board]
    let loading: Bool
    @ObservedObject private var store = AppStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filteredBoards: [Board] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return boards.filter {
            query.isEmpty
                || $0.id.localizedCaseInsensitiveContains(query)
                || $0.name.localizedCaseInsensitiveContains(query)
                || $0.category.localizedCaseInsensitiveContains(query)
        }
    }

    private var groups: [(String, [Board])] {
        let grouped = Dictionary(grouping: filteredBoards) {
            "\(FourChan.isFour($0.id) ? "4chan" : "2ch") · \($0.category)"
        }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading && boards.isEmpty {
                    ProgressView("Загрузка досок…")
                } else if filteredBoards.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: "Доски не найдены", message: "Попробуйте изменить поисковый запрос.")
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        Text("Добавляйте доски из обоих каталогов. Повторное нажатие убирает доску из избранного.")
                            .font(.footnote).foregroundStyle(appearance.palette.secondaryText)
                    }
                    ForEach(groups, id: \.0) { group in
                        Section(group.0) {
                            ForEach(group.1) { board in
                                Button { store.toggleFavBoard(board.id) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("/\(FourChan.raw(board.id))/").font(.system(.subheadline, design: .monospaced))
                                            Text(board.name).font(.caption).foregroundStyle(appearance.palette.secondaryText).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: store.isFavBoard(board.id) ? "star.fill" : "star")
                                            .foregroundStyle(store.isFavBoard(board.id) ? Color.yellow : appearance.palette.secondaryText)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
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
            .navigationTitle("Добавить доски")
            .navigationBarTitleDisplayMode(.inline)
            .compactSearch(text: $search, prompt: "Поиск по названию или номеру")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
