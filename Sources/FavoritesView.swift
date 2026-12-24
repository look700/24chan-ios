import SwiftUI

private enum FavoritesSection: String, CaseIterable, Identifiable {
    case boards, catalog
    var id: String { rawValue }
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
    @StateObject private var vm = FavoritesBoardsVM()
    @ObservedObject private var store = AppStore.shared
    @State private var section: FavoritesSection = .boards
    @State private var search = ""
    @State private var showingBoardPicker = false
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("favoritesShowBoards") private var showBoardsSection = true
    @AppStorage("favoritesShowCatalog") private var showCatalogSection = true

    private var visibleSections: [FavoritesSection] {
        FavoritesSection.allCases.filter { $0 == .boards ? showBoardsSection : showCatalogSection }
    }

    private func normalizeSection() {
        if !showBoardsSection && !showCatalogSection {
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
        NavigationStack {
            VStack(spacing: 0) {
                if visibleSections.count > 1 {
                    Picker("Избранное", selection: $section) {
                        ForEach(visibleSections) { item in
                            Text(item == .boards ? "Доски" : "Каталог тредов").tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                Group {
                    if section == .boards { boardsContent }
                    else {
                        FavoriteThreadCollectionsView()
                    }
                }
            }
            .navigationTitle(section == .boards ? "Избранное" : "Каталог тредов")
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
            }
            .navigationDestination(for: Board.self) { board in
                CatalogView(board: board)
                    .onAppear { store.visitBoard(board.id, source: FourChan.isFour(board.id) ? 1 : 0) }
            }
            .navigationDestination(for: ThreadRef.self) { ThreadView(ref: $0) }
            .combinedCatalogNavigationDestinations()
            .task { await vm.load() }
            .onAppear { normalizeSection() }
            .onChange(of: showBoardsSection) { _ in normalizeSection() }
            .onChange(of: showCatalogSection) { _ in normalizeSection() }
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
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(board.name)
                                    Text(board.category).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { displayedBoards.indices.contains($0) ? displayedBoards[$0].id : nil })
                        store.favBoards.removeAll { ids.contains($0) }
                    }
                } header: { Text("Ваши доски") }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .compactSearch(text: $search, prompt: "Поиск по избранным доскам")
    }
}

private struct FavoritesBoardPicker: View {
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
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(groups, id: \.0) { group in
                        Section(group.0) {
                            ForEach(group.1) { board in
                                Button { store.toggleFavBoard(board.id) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("/\(FourChan.raw(board.id))/").font(.system(.subheadline, design: .monospaced))
                                            Text(board.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: store.isFavBoard(board.id) ? "star.fill" : "star")
                                            .foregroundStyle(store.isFavBoard(board.id) ? Color.yellow : Color.secondary)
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
