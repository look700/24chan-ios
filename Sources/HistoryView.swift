import SwiftUI

private enum HistorySection: String, CaseIterable, Identifiable {
    case history, myPosts, replies
    var id: String { rawValue }
    var title: String {
        switch self {
        case .history: return "История"
        case .myPosts: return "Мои посты"
        case .replies: return "Ответы"
        }
    }
    var searchPrompt: String {
        switch self {
        case .history: return "Поиск по истории"
        case .myPosts: return "Поиск по своим постам"
        case .replies: return "Поиск по ответам"
        }
    }
}

struct HistoryView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = AppStore.shared
    @AppStorage("disableHistory") private var disableHistory = false
    @AppStorage("historyShowHistory") private var showHistorySection = true
    @AppStorage("historyShowMyPosts") private var showMyPostsSection = true
    @AppStorage("historyShowReplies") private var showRepliesSection = true

    private var visibleSections: [HistorySection] {
        HistorySection.allCases.filter { item in
            switch item {
            case .history: return showHistorySection
            case .myPosts: return showMyPostsSection
            case .replies: return showRepliesSection
            }
        }
    }

    private func normalizeSection() {
        if !showHistorySection && !showMyPostsSection && !showRepliesSection {
            showHistorySection = true
        }
        if !visibleSections.contains(section) {
            section = visibleSections.first ?? .history
        }
    }
    @State private var section: HistorySection = .history
    @State private var search = ""
    @State private var navigationPath = NavigationPath()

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

    @ViewBuilder
    private var historyContent: some View {
        let displayedHistory = filteredHistory
        if disableHistory {
            EmptyStateView(
                icon: "clock",
                title: "История отключена",
                message: "Сохранение просмотренных тредов выключено в настройках приватности. Свои посты и ответы доступны в соседних разделах."
            )
        } else if store.history.isEmpty {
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
                ForEach(displayedHistory) { item in
                    NavigationLink(value: item.ref) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).lineLimit(2)
                            HStack(spacing: 6) {
                                Text("\(displayBoard(item.board)) № \(String(item.num))")
                                Text("·")
                                Text(item.date, style: .relative)
                            }
                            .font(.caption)
                            .foregroundStyle(appearance.palette.secondaryText)
                        }
                    }
                }
                .onDelete { deleteHistory(at: $0, from: displayedHistory) }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                if visibleSections.count > 1 {
                    Picker("Раздел истории", selection: $section) {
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
                    case .history: historyContent
                    case .myPosts: MyPostsView(search: $search)
                    case .replies: MyPostRepliesView(search: $search)
                    }
                }
            }
            .navigationTitle(section.title)
            .compactSearch(text: $search, prompt: section.searchPrompt)
            .toolbar {
                if section == .history && !store.history.isEmpty && !disableHistory {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Очистить", role: .destructive) { store.history = [] }
                    }
                }
            }
            .appDestinations()
            .onAppear { normalizeSection() }
            .onChange(of: showHistorySection) { _ in normalizeSection() }
            .onChange(of: showMyPostsSection) { _ in normalizeSection() }
            .onChange(of: showRepliesSection) { _ in normalizeSection() }
            .onReceive(NotificationCenter.default.publisher(for: .reader2chTabReselected)) { notification in
                guard notification.object as? String == AppTab.history.rawValue else { return }
                navigationPath = NavigationPath()
            }
            .readerAutoHidesTabBar()
            .id(section.rawValue)
        }
    }
}
