import SwiftUI
import UIKit

struct MyPostsView: View {
    @Environment(\.readerAppearance) private var appearance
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
                || String($0.threadNum).contains(query)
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
                                Text("\(displayBoard(entry.board)) · № \(entry.num)")
                                    .font(.body.monospaced())
                                    .foregroundStyle(appearance.palette.primaryText)
                                Text("Открыть тред на своём посте")
                                    .font(.caption)
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .contextMenu {
                        if let url = API.shared.webURL(board: entry.board, threadNum: entry.threadNum, postNum: entry.num) {
                            Button {
                                UIPasteboard.general.url = url
                            } label: {
                                Label("Скопировать ссылку", systemImage: "link")
                            }
                            ShareLink(item: url) {
                                Label("Поделиться", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            MyPosts.remove(entry)
                            entries = MyPosts.entries()
                        } label: {
                            Label("Убрать из списка", systemImage: "minus.circle")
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
        .readerAutoHidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !entries.isEmpty {
                    Button("Очистить", role: .destructive) { confirmClear = true }
                }
            }
        }
        .confirmationDialog("Очистить список отслеживаемых постов?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить список отслеживания", role: .destructive) {
                MyPosts.clear()
                entries = []
            }
            Button("Отмена", role: .cancel) {}
        }
        .onAppear { entries = MyPosts.entries() }
    }
}

struct MyPostRepliesView: View {
    @Environment(\.readerAppearance) private var appearance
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
                || String($0.threadNum).contains(query)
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
                    HStack(spacing: 10) {
                        NavigationLink(value: ThreadRef(
                            board: entry.board,
                            num: entry.threadNum,
                            title: "Ответ на мой пост №\(entry.targetPostNum)",
                            targetPost: entry.replyNum
                        )) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("\(displayBoard(entry.board))")
                                        .font(.caption.monospaced().bold())
                                        .foregroundStyle(.tint)
                                    Spacer()
                                    Text(entry.date, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(appearance.palette.secondaryText)
                                }
                                Text("Ответ №\(entry.replyNum) на мой пост №\(entry.targetPostNum)")
                                    .font(.body.weight(.medium))
                                Text("Открыть тред на ответе")
                                    .font(.caption)
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                            .contentShape(Rectangle())
                        }
                        Spacer(minLength: 0)
                        NavigationLink(value: ThreadRef(
                            board: entry.board,
                            num: entry.threadNum,
                            title: "Мой пост №\(entry.targetPostNum)",
                            targetPost: entry.targetPostNum
                        )) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.tint)
                                .padding(8)
                                .background(appearance.palette.surface, in: Circle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Открыть свой пост")
                    }
                    .contextMenu {
                        if let replyURL = API.shared.webURL(board: entry.board, threadNum: entry.threadNum, postNum: entry.replyNum) {
                            Button {
                                UIPasteboard.general.url = replyURL
                            } label: {
                                Label("Скопировать ссылку на ответ", systemImage: "link")
                            }
                            ShareLink(item: replyURL) {
                                Label("Поделиться ответом", systemImage: "square.and.arrow.up")
                            }
                        }
                        if let ownURL = API.shared.webURL(board: entry.board, threadNum: entry.threadNum, postNum: entry.targetPostNum) {
                            Button {
                                UIPasteboard.general.url = ownURL
                            } label: {
                                Label("Скопировать ссылку на мой пост", systemImage: "person.crop.rectangle")
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            MyPosts.removeReply(entry)
                            entries = MyPosts.replies()
                        } label: {
                            Label("Убрать ответ", systemImage: "minus.circle")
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
