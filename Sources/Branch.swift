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

    var body: some View {
        NavigationStack(path: $path) {
            BranchPage(node: initial, lookup: lookup, isOffline: isOffline, push: { path.append($0) })
                .navigationDestination(for: BranchNode.self) { node in
                    BranchPage(node: node, lookup: lookup, isOffline: isOffline, push: { path.append($0) })
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
    }
}

struct BranchPage: View {
    let node: BranchNode
    let lookup: PostLookup
    var isOffline: Bool = false
    let push: (BranchNode) -> Void
    @State private var viewer: ViewerState?
    @AppStorage("expandPosts") private var expandPosts = false

    private var replyNums: [Int] { lookup.replies[node.num] ?? [] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let root = lookup.byNum[node.num] {
                    if node.mode == .replies {
                        Text("Исходный пост")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    row(root, showReplies: node.mode == .post)

                    if node.mode == .replies {
                        Text("Ответы: \(replyNums.count)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        ForEach(replyNums, id: \.self) { n in
                            if let p = lookup.byNum[n] {
                                row(p, showReplies: true)
                            }
                        }
                    }
                } else {
                    Text("Пост № \(String(node.num)) не найден в этом треде (возможно, это ссылка на другой тред).")
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .readableWidth()
        }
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
