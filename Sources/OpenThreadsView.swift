import SwiftUI

private enum ThreadsSection: String, CaseIterable {
    case bookmarks
    case downloaded
}

private enum BookmarkFolderFilter {
    static let all = "all"
    static let unfiled = "unfiled"
}

struct OpenThreadsView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = AppStore.shared
    @State private var search = ""
    @State private var navigationPath = NavigationPath()
    @State private var section: ThreadsSection = .bookmarks
    @State private var confirmClearBookmarks = false
    @State private var confirmDeleteSelected = false
    @State private var confirmDeleteFolderID: String?
    @State private var selectedFolderFilter = BookmarkFolderFilter.all
    @State private var isSelecting = false
    @State private var selectedBookmarkIDs = Set<String>()
    @State private var showCreateFolder = false
    @State private var newFolderName = ""
    @State private var folderToRename: BookmarkFolder?
    @State private var renamedFolderName = ""
    @State private var isRefreshingActivity = false
    @State private var lastActivityRefresh = Date.distantPast
    @AppStorage("openThreadSort") private var sortMode = 0
    @AppStorage("threadsShowBookmarks") private var showBookmarksSection = true
    @AppStorage("threadsShowDownloaded") private var showDownloadedSection = true

    private var visibleSections: [ThreadsSection] {
        ThreadsSection.allCases.filter { section in
            section == .bookmarks ? showBookmarksSection : showDownloadedSection
        }
    }

    private func normalizeSection() {
        if !showBookmarksSection && !showDownloadedSection {
            showBookmarksSection = true
        }
        if !visibleSections.contains(section) {
            section = visibleSections.first ?? .bookmarks
        }
    }

    private func filtered(activityByID: [String: SavedThreadRecord]) -> [FavThread] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = store.bookmarkedThreads.filter { thread in
            let matchesSearch = query.isEmpty
                || thread.title.localizedCaseInsensitiveContains(query)
                || thread.board.localizedCaseInsensitiveContains(query)
                || displayBoard(thread.board).localizedCaseInsensitiveContains(query)
                || String(thread.num).contains(query)
            let assignedFolder = store.bookmarkFolderAssignments[thread.id]
            let matchesFolder = selectedFolderFilter == BookmarkFolderFilter.all
                || (selectedFolderFilter == BookmarkFolderFilter.unfiled && assignedFolder == nil)
                || assignedFolder == selectedFolderFilter
            return matchesSearch && matchesFolder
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
        store.removeBookmarkedThreads(ids)
    }

    private func toggleSelection(_ thread: FavThread) {
        if selectedBookmarkIDs.contains(thread.id) {
            selectedBookmarkIDs.remove(thread.id)
        } else {
            selectedBookmarkIDs.insert(thread.id)
        }
    }

    private func finishSelection() {
        isSelecting = false
        selectedBookmarkIDs.removeAll()
    }

    private var selectedCount: Int { selectedBookmarkIDs.count }

    var body: some View {
        let activityByID = section == .bookmarks ? SavedThreadLibrary.snapshot().byID : [:]
        let displayedThreads = filtered(activityByID: activityByID)
        return NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                if visibleSections.count > 1 {
                    Picker("Раздел тредов", selection: $section) {
                        ForEach(visibleSections, id: \.self) { item in
                            Text(item == .bookmarks ? "Закладки" : "Скачанные").tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                Group {
                    if section == .bookmarks {
                        bookmarksContent(displayedThreads, activityByID: activityByID)
                    } else {
                        OfflineArchiveView(search: search)
                    }
                }
            }
            .navigationTitle("Треды")
            .compactSearch(
                text: $search,
                prompt: section == .bookmarks ? "Поиск по закладкам" : "Поиск по скачанным тредам"
            )
            .toolbar {
                if section == .bookmarks {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        if isSelecting {
                            Menu {
                                Button("Выбрать все на экране") {
                                    selectedBookmarkIDs = Set(displayedThreads.map(\.id))
                                }
                                Button("Снять выделение") { selectedBookmarkIDs.removeAll() }
                                    .disabled(selectedBookmarkIDs.isEmpty)
                                Divider()
                                Button("Без папки") { moveSelected(to: nil) }
                                if !store.bookmarkFolders.isEmpty {
                                    Divider()
                                    ForEach(store.bookmarkFolders) { folder in
                                        Button(folder.name) { moveSelected(to: folder.id) }
                                    }
                                }
                                if !store.threadCollections.isEmpty {
                                    Divider()
                                    Menu("Добавить в подборку") {
                                        ForEach(store.threadCollections) { collection in
                                            Button(collection.name) {
                                                let selected = store.bookmarkedThreads.filter {
                                                    selectedBookmarkIDs.contains($0.id)
                                                }
                                                store.addThreadsToCollection(selected, collectionID: collection.id)
                                                finishSelection()
                                            }
                                        }
                                    }
                                }
                                Divider()
                                Button("Удалить выбранные", role: .destructive) {
                                    confirmDeleteSelected = true
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .disabled(selectedBookmarkIDs.isEmpty)
                            .accessibilityLabel("Переместить выбранные закладки")
                            Button("Готово") { finishSelection() }
                        } else {
                            Menu {
                                Picker("Папка", selection: $selectedFolderFilter) {
                                    Text("Все закладки").tag(BookmarkFolderFilter.all)
                                    Text("Без папки").tag(BookmarkFolderFilter.unfiled)
                                    if !store.bookmarkFolders.isEmpty { Divider() }
                                    ForEach(store.bookmarkFolders) { folder in
                                        Text(folder.name).tag(folder.id)
                                    }
                                }
                                Divider()
                                Button {
                                    newFolderName = ""
                                    showCreateFolder = true
                                } label: {
                                    Label("Создать папку", systemImage: "folder.badge.plus")
                                }
                                if !store.bookmarkFolders.isEmpty {
                                    Menu("Управление папками") {
                                        ForEach(store.bookmarkFolders) { folder in
                                            Menu(folder.name) {
                                                Button("Переименовать") {
                                                    folderToRename = folder
                                                    renamedFolderName = folder.name
                                                }
                                                Button("Удалить папку", role: .destructive) {
                                                    confirmDeleteFolderID = folder.id
                                                }
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .accessibilityLabel("Папки закладок")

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

                            if !store.bookmarkedThreads.isEmpty {
                                Button("Выбрать") { isSelecting = true }
                                    .accessibilityLabel("Выбрать закладки")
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
            }
            .onAppear { normalizeSection() }
            .task(id: section) {
                await refreshBookmarkActivity()
            }
            .onChange(of: showBookmarksSection) { _ in normalizeSection() }
            .onChange(of: showDownloadedSection) { _ in normalizeSection() }
            .onChange(of: section) { _ in finishSelection() }
            .onChange(of: search) { _ in finishSelection() }
            .onChange(of: selectedFolderFilter) { _ in finishSelection() }
            .confirmationDialog(
                "Удалить все закладки?",
                isPresented: $confirmClearBookmarks,
                titleVisibility: .visible
            ) {
                Button("Удалить все", role: .destructive) { store.clearBookmarkedThreads() }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog(
                "Удалить выбранные закладки?",
                isPresented: $confirmDeleteSelected,
                titleVisibility: .visible
            ) {
                Button("Удалить (\(selectedCount))", role: .destructive) {
                    let ids = selectedBookmarkIDs
                    store.removeBookmarkedThreads(ids)
                    finishSelection()
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Будут удалены только закладки. Скачанные копии тредов останутся.")
            }
            .confirmationDialog(
                "Удалить папку?",
                isPresented: Binding(
                    get: { confirmDeleteFolderID != nil },
                    set: { if !$0 { confirmDeleteFolderID = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Удалить папку", role: .destructive) {
                    if let id = confirmDeleteFolderID {
                        store.deleteBookmarkFolder(id)
                        if selectedFolderFilter == id { selectedFolderFilter = BookmarkFolderFilter.all }
                    }
                    confirmDeleteFolderID = nil
                }
                Button("Отмена", role: .cancel) { confirmDeleteFolderID = nil }
            } message: {
                Text("Закладки останутся в общем списке, просто перестанут быть распределены по папкам.")
            }
            .alert("Новая папка", isPresented: $showCreateFolder) {
                TextField("Название папки", text: $newFolderName)
                Button("Создать") {
                    if let folder = store.createBookmarkFolder(newFolderName) {
                        selectedFolderFilter = folder.id
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Название — до 40 символов. Папки с одинаковыми именами не создаются.")
            }
            .alert("Переименовать папку", isPresented: Binding(
                get: { folderToRename != nil },
                set: { if !$0 { folderToRename = nil } }
            )) {
                TextField("Название папки", text: $renamedFolderName)
                Button("Сохранить") {
                    if let folderToRename {
                        store.renameBookmarkFolder(folderToRename.id, to: renamedFolderName)
                    }
                    folderToRename = nil
                }
                Button("Отмена", role: .cancel) { folderToRename = nil }
            } message: {
                Text("Название должно быть непустым и уникальным.")
            }
            .appDestinations()
            .onReceive(NotificationCenter.default.publisher(for: .reader2chTabReselected)) { notification in
                guard notification.object as? String == AppTab.bookmarks.rawValue else { return }
                navigationPath = NavigationPath()
            }
            .readerAutoHidesTabBar()
            .id(section.rawValue)
        }
    }

    private func refreshBookmarkActivity(force: Bool = false) async {
        guard section == .bookmarks, !isRefreshingActivity,
              !UserDefaults.standard.bool(forKey: "paranoia"),
              !UserDefaults.standard.bool(forKey: "disableHistory") else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastActivityRefresh) >= 900 else { return }
        isRefreshingActivity = true
        defer {
            isRefreshingActivity = false
            lastActivityRefresh = Date()
        }

        let refs = store.bookmarkedThreads.compactMap { item -> ThreadRef? in
            if !force, let checked = item.lastCheckedAt, now.timeIntervalSince(checked) < 900 {
                return nil
            }
            return item.ref
        }
        var iterator = refs.makeIterator()
        await withTaskGroup(of: (ThreadRef, [Post]?).self) { group in
            func enqueueNext() {
                guard let ref = iterator.next() else { return }
                group.addTask {
                    do { return (ref, try await API.shared.thread(board: ref.board, num: ref.num)) }
                    catch { return (ref, nil) }
                }
            }
            for _ in 0..<min(2, refs.count) { enqueueNext() }
            while let (ref, posts) = await group.next() {
                if let posts {
                    store.updateBookmarkActivity(ref, posts: posts)
                    OpenThreadStore.shared.updateActivity(ref, posts: posts)
                }
                enqueueNext()
            }
        }
    }

    private func moveSelected(to folderID: String?) {
        store.assignBookmarks(selectedBookmarkIDs, to: folderID)
        if let folderID { selectedFolderFilter = folderID }
        finishSelection()
    }

    @ViewBuilder
    private func bookmarksContent(
        _ displayedThreads: [FavThread],
        activityByID: [String: SavedThreadRecord]
    ) -> some View {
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
                message: "Измените поисковый запрос или выберите другую папку."
            )
        } else {
            List {
                ForEach(displayedThreads) { thread in
                    if isSelecting {
                        Button {
                            toggleSelection(thread)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedBookmarkIDs.contains(thread.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedBookmarkIDs.contains(thread.id) ? appearance.palette.accent : appearance.palette.secondaryText)
                                BookmarkedThreadRow(
                                    thread: thread,
                                    activity: activityByID[thread.id],
                                    folderName: store.bookmarkFolders.first(where: { $0.id == store.bookmarkFolderAssignments[thread.id] })?.name,
                                    isSelecting: true
                                )
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        BookmarkedThreadRow(
                            thread: thread,
                            activity: activityByID[thread.id],
                            folderName: store.bookmarkFolders.first(where: { $0.id == store.bookmarkFolderAssignments[thread.id] })?.name,
                            isSelecting: false
                        )
                    }
                }
                .onDelete { if !isSelecting { delete(at: $0, from: displayedThreads) } }
            }
            .refreshable { await refreshBookmarkActivity(force: true) }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
        }
    }
}

private struct BookmarkedThreadRow: View {
    @Environment(\.readerAppearance) private var appearance
    let thread: FavThread
    let activity: SavedThreadRecord?
    let folderName: String?
    let isSelecting: Bool

    private var rowContent: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(thread.title.isEmpty ? "Тред №\(thread.num)" : thread.title)
                    .lineLimit(2)
                Text("/\(thread.board)/ · № \(thread.num)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.palette.secondaryText)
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
                .foregroundStyle(activity?.activityStatus == .active ? Color.green : appearance.palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                if let folderName {
                    Label(folderName, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(appearance.palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let count = activity?.unreadCount, count > 0 {
                Text("+\(count)")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(appearance.palette.accent.opacity(0.14), in: Capsule())
                    .fixedSize()
                    .accessibilityLabel("\(count) новых ответов")
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    var body: some View {
        if isSelecting {
            rowContent
        } else {
            NavigationLink(value: thread.ref) {
                rowContent
            }
        }
    }
}
