import SwiftUI

struct MyPostsView: View {
    @Binding var search: String
    @State private var entries = MyPosts.entries()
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
                        num: entry.threadNum,
                        title: "Мой пост №\(entry.num)",
                        targetPost: entry.num
                    )) {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.rectangle.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("/\(displayBoard(entry.board))/ · № \(entry.num)")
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
        .readerAutoHidesTabBar()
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

struct MyPostRepliesView: View {
    @Binding var search: String
    @State private var entries = MyPosts.replies()
    @State private var confirmClear = false

    private var filtered: [MyPostReplyEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.board.localizedCaseInsensitiveContains(query)
                || displayBoard($0.board).localizedCaseInsensitiveContains(query)
                || String($0.replyNum).contains(query)
                || String($0.targetPostNum).contains(query)
        }
    }

    var body: some View {
        let displayedEntries = filtered
        return List {
            if displayedEntries.isEmpty {
                EmptyStateView(
                    icon: "bubble.left.and.bubble.right",
                    title: entries.isEmpty ? "Ответов пока нет" : "Ничего не найдено",
                    message: entries.isEmpty
                        ? "Когда вы откроете тред со своим постом, приложение найдёт ответы на него и покажет их здесь."
                        : "Измените поисковый запрос."
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(displayedEntries) { entry in
                    NavigationLink(value: ThreadRef(
                        board: entry.board,
                        num: entry.threadNum,
                        title: "Ответ на мой пост №\(entry.targetPostNum)",
                        targetPost: entry.replyNum
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("/\(displayBoard(entry.board))/")
                                    .font(.caption.monospaced().bold())
                                    .foregroundStyle(.tint)
                                Spacer()
                                Text(entry.date, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text("Ответ №\(entry.replyNum) на мой пост №\(entry.targetPostNum)")
                                .font(.body.weight(.medium))
                            Text("Открыть тред на ответе")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            MyPosts.removeReply(entry)
                            entries = MyPosts.replies()
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .readerAutoHidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !entries.isEmpty {
                    Button("Очистить", role: .destructive) { confirmClear = true }
                }
            }
        }
        .confirmationDialog("Очистить найденные ответы?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить ответы", role: .destructive) {
                MyPosts.clearReplies()
                entries = []
            }
            Button("Отмена", role: .cancel) {}
        }
        .onAppear { entries = MyPosts.replies() }
    }
}
