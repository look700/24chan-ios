import SwiftUI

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
