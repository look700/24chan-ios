import SwiftUI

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
