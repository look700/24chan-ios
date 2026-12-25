import SwiftUI

/// Индекс постов треда и «кто кому ответил».
struct PostLookup: Sendable {
    var byNum: [Int: Post] = [:]
    var replies: [Int: [Int]] = [:]   // номер поста → номера постов-ответов
    var firstNum: Int?

    init() {}

    init(posts: [Post]) {
        firstNum = posts.first?.num
        for p in posts { byNum[p.num] = p }
        for p in posts {
            // Один пост может цитировать один номер несколько раз — в списке
            // ответов он всё равно должен встречаться только один раз.
            for n in Set(p.refs) where n != p.num && byNum[n] != nil {
                replies[n, default: []].append(p.num)
            }
        }
        for key in Array(replies.keys) {
            replies[key] = Array(Set(replies[key] ?? [])).sorted()
        }
    }
}

/// Что показать в окне ветки: один пост или пост со всеми ответами на него.
struct BranchNode: Hashable, Identifiable {
    enum Mode: Hashable { case post, replies }
    let num: Int
    let mode: Mode
    var id: String { "\(num)-\(mode)" }
}

struct BranchSheet: View {
    let initial: BranchNode
    let lookup: PostLookup
    var isOffline: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var path: [BranchNode] = []

    private func navigate(to node: BranchNode) {
        // Не создаём бесконечную цепочку экранов при циклических цитатах:
        // повторный переход возвращает к уже открытому узлу.
        path = BranchNavigationPath.updated(path, initial: initial, target: node)
    }

    var body: some View {
        NavigationStack(path: $path) {
            BranchPage(node: initial, lookup: lookup, isOffline: isOffline, push: navigate)
                .navigationDestination(for: BranchNode.self) { node in
                    BranchPage(node: node, lookup: lookup, isOffline: isOffline, push: navigate)
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
    }
}


/// Чистая модель стека навигации, чтобы повторные цитаты не накапливали дубликаты экранов.
enum BranchNavigationPath {
    static func updated(_ current: [BranchNode], initial: BranchNode, target: BranchNode) -> [BranchNode] {
        if target == initial { return [] }
        if let existingIndex = current.firstIndex(of: target) {
            return Array(current.prefix(through: existingIndex))
        }
        return current + [target]
    }
}

struct BranchPage: View {
    @Environment(\.readerAppearance) private var appearance
    let node: BranchNode
    let lookup: PostLookup
    var isOffline: Bool = false
    let push: (BranchNode) -> Void
    @State private var viewer: ViewerState?
    @AppStorage("expandPosts") private var expandPosts = false

    private var replyNums: [Int] { lookup.replies[node.num] ?? [] }

    private var uniqueQuoteTargets: [Int] {
        guard let post = lookup.byNum[node.num] else { return [] }
        var seen = Set<Int>()
        return post.refs.filter { $0 != node.num && seen.insert($0).inserted }
    }

    private var availableQuoteTargets: [Int] {
        uniqueQuoteTargets.filter { lookup.byNum[$0] != nil }
    }

    private var quoteTargets: [Int] {
        Array(availableQuoteTargets.suffix(8).reversed())
    }

    private var unavailableQuoteCount: Int {
        uniqueQuoteTargets.count - availableQuoteTargets.count
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let root = lookup.byNum[node.num] {
                    if node.mode == .replies {
                        Text("Исходный пост")
                            .font(.caption.bold())
                            .foregroundStyle(appearance.palette.secondaryText)
                    }
                    row(root, showReplies: node.mode == .post)

                    if !uniqueQuoteTargets.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Цитирует посты")
                                .font(.caption.bold())
                                .foregroundStyle(appearance.palette.secondaryText)
                            ForEach(quoteTargets, id: \.self) { number in
                                Button {
                                    push(BranchNode(num: number, mode: .post))
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.turn.up.left")
                                        Text("Перейти к № \(number)")
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.palette.secondaryText)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if availableQuoteTargets.count > quoteTargets.count {
                                Text("Показаны последние \(quoteTargets.count) из \(availableQuoteTargets.count) ссылок внутри треда.")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                            if unavailableQuoteCount > 0 {
                                Text("\(unavailableQuoteCount) ссылок ведут за пределы этого треда и недоступны в его локальном контексте.")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                        .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                    }

                    if node.mode == .replies {
                        Text("Ответы: \(replyNums.count)")
                            .font(.caption.bold())
                            .foregroundStyle(appearance.palette.secondaryText)
                            .padding(.top, 6)
                        ForEach(replyNums, id: \.self) { n in
                            if let p = lookup.byNum[n] {
                                row(p, showReplies: true)
                            }
                        }
                    }
                } else {
                    Text("Пост № \(String(node.num)) не найден в этом треде (возможно, это ссылка на другой тред).")
                        .foregroundStyle(appearance.palette.secondaryText)
                        .padding()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .readableWidth()
        }
        .background(appearance.palette.canvas.ignoresSafeArea())
        .tint(appearance.palette.accent)
        .navigationTitle(node.mode == .replies ? "Ответы на № \(String(node.num))" : "Пост № \(String(node.num))")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
    }

    private func row(_ p: Post, showReplies: Bool) -> some View {
        PostView(
            post: p,
            replyCount: showReplies ? (lookup.replies[p.num]?.count ?? 0) : 0,
            lookup: lookup,
            expand: expandPosts,
            isOffline: isOffline,
            onOpen: { idx in viewer = ViewerState(files: p.files, index: idx, isOffline: isOffline) },
            onReplies: { push(BranchNode(num: p.num, mode: .replies)) },
            onLink: { push(BranchNode(num: $0, mode: .post)) }
        )
    }
}


/// Единая проверка поискового запроса по содержимому поста и его связям.
/// Поддерживает обычный текст, точный номер поста и ссылки вида >>123.
enum ThreadPostSearch {
    static func matches(_ post: Post, query: String) -> Bool {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return true }

        let referenceQuery: String
        if value.hasPrefix(">>") {
            referenceQuery = String(value.dropFirst(2))
        } else if value.hasPrefix("#") {
            referenceQuery = String(value.dropFirst())
        } else {
            referenceQuery = ""
        }

        if let number = Int(referenceQuery), number > 0 {
            return post.refs.contains(number)
        }

        if let number = Int(value), number > 0, String(number) == value {
            return post.num == number
        }

        return post.plain.localizedCaseInsensitiveContains(value)
            || post.subject.localizedCaseInsensitiveContains(value)
            || post.name.localizedCaseInsensitiveContains(value)
            || post.files.contains {
                $0.name.localizedCaseInsensitiveContains(value)
                    || $0.path.localizedCaseInsensitiveContains(value)
                    || $0.id.localizedCaseInsensitiveContains(value)
            }
    }
}
