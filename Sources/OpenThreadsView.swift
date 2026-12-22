import SwiftUI

private enum ThreadsSection: String {
    case bookmarks
    case downloaded
}

struct OpenThreadsView: View {
    @StateObject private var tabs = OpenThreadStore.shared
    @ObservedObject private var store = AppStore.shared
    @State private var search = ""
    @State private var section: ThreadsSection = .bookmarks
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
            VStack(spacing: 0) {
                Picker("Раздел тредов", selection: $section) {
                    Text("Закладки").tag(ThreadsSection.bookmarks)
                    Text("Скачанные").tag(ThreadsSection.downloaded)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Group {
                    if section == .bookmarks {
                        bookmarksContent(displayedThreads)
                    } else {
                        OfflineArchiveView(search: search)
                    }
                }
            }
            .navigationTitle("Треды")
            .searchable(
                text: $search,
                prompt: section == .bookmarks ? "Поиск по закладкам" : "Поиск по скачанным тредам"
            )
            .toolbar {
                if section == .bookmarks {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        NavigationLink(destination: MyPostsView()) {
                            Image(systemName: "person.crop.rectangle")
                        }
                        .accessibilityLabel("Мои посты")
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

    @ViewBuilder
    private func bookmarksContent(_ displayedThreads: [FavThread]) -> some View {
        if store.bookmarkedThreads.isEmpty {
            EmptyStateView(
                icon: "bookmark",
                title: "Нет закладок",
                message: "Добавляйте нужные треды через меню внутри треда или значок закладки в каталоге."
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
