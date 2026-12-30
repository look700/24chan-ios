import SwiftUI
import UIKit


struct ViewerState: Identifiable {
    let id = UUID()
    let files: [MediaFile]
    let index: Int
    var isOffline: Bool = false
    var postNumbers: [Int] = []
    var origins: [MediaOrigin?] = []
    var localURLs: [URL?] = []
    var onOpenPost: ((Int, MediaOrigin?) -> Void)? = nil
}

enum ThreadSheet: Identifiable {
    case branch(BranchNode)
    case gallery
    case compose(String)

    var id: String {
        switch self {
        case .branch(let n): return "branch-\(n.id)"
        case .gallery: return "gallery"
        case .compose: return "compose"
        }
    }
}

struct ThreadView: View {
    @Environment(\.readerAppearance) private var appearance
    let ref: ThreadRef
    var showsCloseButton = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isActiveAppTab) private var isActiveAppTab
    @StateObject private var vm = ThreadVM()
    @ObservedObject private var store = AppStore.shared
    // Не @ObservedObject: см. OfflineDownloadUIState.
    private let offlineDownloads = OfflineDownloadManager.shared
    @ObservedObject private var downloadUI = OfflineDownloadManager.shared.ui
    @ObservedObject private var mediaDownloadUI = MediaDownloadCenter.shared.ui
    private var isDownloadingAll: Bool {
        mediaDownloadUI.activeKeys.contains(MediaDownloadCenter.threadKey(board: ref.board, num: ref.num))
    }
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("slowConnection") private var slow = false
    @AppStorage("hideTopBar") private var hideTopBar = true
    @AppStorage("expandThreads") private var expandThreads = false
    @State private var viewer: ViewerState?
    @State private var sheet: ThreadSheet?
    @State private var isSavingMediaToLibrary = false
    @State private var mediaLibrarySaveTask: Task<Void, Never>?
    @State private var mediaSaveStatus: String?
    @State private var search = ""
    @State private var searchPresented = false
    @State private var searchIndex = 0
    @State private var mediaOnly = false
    @State private var showFilteredPosts = false
    @AppStorage("readingDensity") private var readingDensity = 1
    @AppStorage("readingHideMedia") private var readingHideMedia = false
    @State private var position = 0
    @State private var translations: [Int: String] = [:]
    @State private var plans: [Int: [TPiece]] = [:]
    @State private var pendingRequests: [String: String] = [:]
    @State private var showTranslation = false
    @State private var transTrigger = 0
    @State private var pendingTranslationThread: String?
    @State private var transNote: String?
    @State private var scrubbing = false
    @State private var isScreenVisible = false
    @State private var startedKey: String?
    @State private var userScrolledSinceStart = false
    @State private var scrubIndex = 0
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var scrollToGalleryPost: ((Int) -> Void)?

    private var threadSearchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(appearance.palette.secondaryText)
            TextField("Поиск по тексту, автору и файлам", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(appearance.palette.secondaryText)
                }
                .accessibilityLabel("Очистить поиск")
            }
            Button { searchPresented = false } label: {
                Image(systemName: "xmark").foregroundStyle(appearance.palette.secondaryText)
            }
            .accessibilityLabel("Закрыть поиск")
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .foregroundStyle(appearance.palette.primaryText)
        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                .stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(appearance.palette.barSurface)
    }

    private var translationKey: String { "\(ref.board)-\(ref.num)" }

    // Derived once when source data or filter settings change, not on every SwiftUI body pass.
    @State private var cachedVisiblePosts: [Post] = []
    @State private var visiblePostPositions: [Int: Int] = [:]
    @State private var filteredPostIDs: Set<Int> = []
    @State private var filterTask: Task<Void, Never>?
    @State private var filterGeneration = 0
    @State private var isFilteringPosts = false

    private var visiblePosts: [Post] { cachedVisiblePosts }

    private func setVisiblePosts(_ posts: [Post]) {
        // При пересборке фильтра сохраняем текущий результат поиска, если он
        // остался видимым; иначе безопасно ограничиваем индекс новым диапазоном.
        let selectedPost = cachedVisiblePosts.indices.contains(searchIndex)
            ? cachedVisiblePosts[searchIndex].num : nil
        cachedVisiblePosts = posts
        if let selectedPost, let newIndex = posts.firstIndex(where: { $0.num == selectedPost }) {
            searchIndex = newIndex
        } else {
            searchIndex = min(searchIndex, max(posts.count - 1, 0))
        }
        var positions: [Int: Int] = [:]
        positions.reserveCapacity(posts.count)
        for (index, post) in posts.enumerated() {
            positions[post.num] = index
        }
        visiblePostPositions = positions
    }

    private func rebuildVisiblePosts() {
        filterGeneration &+= 1
        let request = filterGeneration
        filterTask?.cancel()
        filterTask = nil

        let sourcePosts = vm.posts
        guard !sourcePosts.isEmpty else {
            isFilteringPosts = false
            filteredPostIDs = []
            setVisiblePosts([])
            return
        }
        isFilteringPosts = true

        // Снимок настроек передаём worker-у: массовая фильтрация длинного треда
        // не должна занимать главный поток и мешать прокрутке.
        let board = ref.board
        let hiddenWords = store.hiddenWords
        let hiddenThreads = store.hiddenThreads
        let exceptions = store.filterExceptions
        let rules = store.filterRules
        let includeHidden = showFilteredPosts
        let onlyMedia = mediaOnly
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)

        let worker = Task.detached(priority: .userInitiated) { () -> (posts: [Post], hiddenIDs: Set<Int>) in
            guard !Task.isCancelled else { return ([], []) }
            let evaluator = ContentFilterEvaluator(
                board: board,
                hiddenWords: hiddenWords,
                hiddenThreads: hiddenThreads,
                exceptions: exceptions,
                rules: rules
            )
            var hiddenIDs = Set<Int>()
            hiddenIDs.reserveCapacity(sourcePosts.count / 8)
            var base: [Post] = []
            base.reserveCapacity(sourcePosts.count)

            for post in sourcePosts {
                guard !Task.isCancelled else { return ([], []) }
                let hidden = evaluator.isHidden(post)
                if hidden { hiddenIDs.insert(post.num) }
                if includeHidden || !hidden {
                    if !onlyMedia || !post.files.isEmpty {
                        base.append(post)
                    }
                }
            }

            guard !Task.isCancelled else { return ([], []) }
            guard !query.isEmpty else { return (base, hiddenIDs) }

            var visible: [Post] = []
            visible.reserveCapacity(base.count)
            for post in base {
                guard !Task.isCancelled else { return ([], []) }
                if ThreadPostSearch.matches(post, query: query) {
                    visible.append(post)
                }
            }
            return (visible, hiddenIDs)
        }

        filterTask = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, filterGeneration == request else { return }
            filteredPostIDs = result.hiddenIDs
            setVisiblePosts(result.posts)
            isFilteringPosts = false
            filterTask = nil
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            content(proxy: proxy)
                .background(appearance.palette.canvas.ignoresSafeArea())
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        if searchPresented { threadSearchField }
                        if !ref.isOffline, let notice = vm.notice {
                            Text(notice)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(appearance.palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                                .padding(.horizontal, 12)
                                .padding(.bottom, 5)
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let f = vm.firstNew, vm.newCount > 0 {
                        Button {
                            let target = visiblePosts.first(where: { $0.num >= f })?.num ?? f
                            Task { @MainActor in
                                await Task.yield()
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo(target, anchor: .top)
                                }
                                try? await Task.sleep(nanoseconds: 120_000_000)
                                if !Task.isCancelled { proxy.scrollTo(target, anchor: .top) }
                            }
                        } label: {
                            Label("\(vm.newCount) новых", systemImage: "arrow.down")
                                .font(.footnote.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(appearance.palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        }
                        .padding(.leading)
                        .padding(.vertical)
                        .padding(.trailing, 44)
                    }
                }
                .overlay(alignment: .trailing) { scrubber(proxy) }
                .overlay(alignment: .bottomLeading) {
                    if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !visiblePosts.isEmpty {
                        HStack(spacing: 10) {
                            Text("\(min(searchIndex + 1, visiblePosts.count)) из \(visiblePosts.count)")
                                .font(.caption.monospacedDigit().bold())
                            Button { moveSearch(-1, proxy: proxy) } label: { Image(systemName: "chevron.up") }
                                .accessibilityLabel("Предыдущее совпадение")
                            Button { moveSearch(1, proxy: proxy) } label: { Image(systemName: "chevron.down") }
                                .accessibilityLabel("Следующее совпадение")
                        }
                        .buttonStyle(.bordered)
                        .background(appearance.palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        .padding(.leading, 14)
                        .padding(.bottom, 12)
                    }
                }
                .background {
                    if FourChan.isFour(ref.board) {
                        if #available(iOS 18.0, *) {
                            TranslateHost(
                                requests: pendingRequests,
                                trigger: transTrigger,
                                onResult: { result in
                                    guard FourChan.isFour(ref.board),
                                          pendingTranslationThread == translationKey else { return }
                                    for (num, pieces) in plans {
                                        translations[num] = TranslationPlan.assemble(pieces, num: num, results: result)
                                    }
                                    plans = [:]
                                    pendingRequests = [:]
                                    pendingTranslationThread = nil
                                    showTranslation = true
                                    transNote = nil
                                },
                                onFail: { message in
                                    guard pendingTranslationThread == translationKey else { return }
                                    AppLog.add("перевод", message)
                                    plans = [:]
                                    pendingRequests = [:]
                                    pendingTranslationThread = nil
                                    flashNote("Не удалось перевести: \(message)")
                                }
                            )
                        }
                    }
                }
                .toolbar {
                    if showsCloseButton {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button { dismiss() } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Закрыть тред")
                        }
                    }
                    if !ref.isOffline {
                        ToolbarItem(placement: .navigationBarLeading) {
                            RefreshButton { await vm.load(ref, forceFullRefresh: true) }
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { searchPresented.toggle() }
                        } label: {
                            Image(systemName: searchPresented ? "magnifyingglass.circle.fill" : "magnifyingglass")
                        }
                        .accessibilityLabel(searchPresented ? "Скрыть поиск" : "Поиск по треду")
                    }
                    if ref.isOffline {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Image(systemName: "internaldrive.fill")
                                .foregroundStyle(appearance.palette.secondaryText)
                                .accessibilityLabel("Локальная копия")
                        }
                    }
                    if !ref.isOffline {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button {
                                sheet = .compose("")
                            } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .disabled(vm.gone)
                            .accessibilityLabel(FourChan.isFour(ref.board) ? "Ответить в тред" : "Создать ответ")
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        Menu {
                            Button {
                                sheet = .gallery
                            } label: {
                                Label("Галерея (\(vm.mediaCount))", systemImage: "photo.on.rectangle")
                            }
                            .disabled(vm.mediaCount == 0)

                            Button {
                                mediaOnly.toggle()
                            } label: {
                                Label(
                                    mediaOnly ? "Показать весь тред" : "Только медиа",
                                    systemImage: mediaOnly ? "text.justify" : "photo.stack"
                                )
                            }

                            Toggle(isOn: $readingHideMedia) {
                                Label("Скрывать медиа при чтении", systemImage: "eye.slash")
                            }
                            Toggle(isOn: $showFilteredPosts) {
                                Label("Показывать скрытые фильтрами", systemImage: "eye")
                            }

                            if FourChan.isFour(ref.board) {
                                Button {
                                    toggleTranslation()
                                } label: {
                                    Label(
                                        showTranslation ? "Показать оригинал" : "Перевести на русский",
                                        systemImage: "character.bubble"
                                    )
                                }
    
    
                            }

                            Button {
                                store.toggleBookmarkedThread(ref)
                            } label: {
                                Label(
                                    store.isBookmarkedThread(ref) ? "Убрать из закладок" : "Добавить в закладки",
                                    systemImage: store.isBookmarkedThread(ref) ? "bookmark.fill" : "bookmark"
                                )
                            }
                            if !store.threadCollections.isEmpty {
                                Menu {
                                    ForEach(store.threadCollections) { collection in
                                        Button(collection.name) {
                                            store.addThreadToCollection(ref, collectionID: collection.id)
                                        }
                                    }
                                } label: {
                                    Label("Добавить в подборку", systemImage: "square.stack.3d.up")
                                }
                            }
                            if let lastRead = ReadStore.shared.lastRead(board: ref.board, num: ref.num),
                               vm.posts.contains(where: { $0.num == lastRead }) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(lastRead, anchor: .top)
                                    }
                                } label: {
                                    Label("К последнему прочитанному", systemImage: "bookmark")
                                }
                            }

                            Button {
                                if let f = vm.posts.first { proxy.scrollTo(f.num, anchor: .top) }
                            } label: { Label("В начало", systemImage: "arrow.up.to.line") }

                            Button {
                                if let l = vm.posts.last { proxy.scrollTo(l.num, anchor: .bottom) }
                            } label: { Label("К последнему посту", systemImage: "arrow.down.to.line") }

                            if !ref.isOffline {
                                Button {
                                    if offlineDownloads.isActive(ref) || offlineDownloads.isPreparing(ref) {
                                        offlineDownloads.cancel(ref)
                                    } else {
                                        offlineDownloads.request(ref)
                                    }
                                } label: {
                                    Label(
                                        offlineDownloads.isPreparing(ref) ? "Отменить подготовку загрузки" :
                                            offlineDownloads.isActive(ref) ? "Отменить загрузку" : "Скачать тред",
                                        systemImage: offlineDownloads.isActive(ref) || offlineDownloads.isPreparing(ref) ? "xmark.circle" : "arrow.down.to.line"
                                    )
                                }
                                .disabled((vm.posts.isEmpty && !offlineDownloads.isActive(ref) && !offlineDownloads.isPreparing(ref)) ||
                                          (PrivacyMode.isEnabled && !offlineDownloads.isActive(ref) && !offlineDownloads.isPreparing(ref)))
                            } else {
                                Label("Скачанный тред", systemImage: "checkmark.circle.fill")
                            }

                            Button {
                                if isSavingMediaToLibrary {
                                    mediaLibrarySaveTask?.cancel()
                                } else {
                                    saveThreadMediaToLibrary()
                                }
                            } label: {
                                Label(
                                    isSavingMediaToLibrary ? "Отменить сохранение в медиатеку" : "Сохранить медиа в медиатеку",
                                    systemImage: isSavingMediaToLibrary ? "xmark.circle" : "arrow.down.to.line"
                                )
                            }
                            .disabled((vm.mediaCount == 0 && !isSavingMediaToLibrary) || (PrivacyMode.isEnabled && !isSavingMediaToLibrary))

                            if !ref.isOffline {
                                Button {
                                    vm.toggleDownloadAll(ref: ref)
                                } label: {
                                    Label(
                                        isDownloadingAll ? "Отменить загрузку" : "Сохранить медиа в Файлы",
                                        systemImage: isDownloadingAll ? "xmark.circle" : "folder"
                                    )
                                }
                                .disabled(vm.mediaCount == 0 && !isDownloadingAll)
                            }

                            if let url = API.shared.webURL(board: ref.board, num: ref.num) {
                                Link(destination: url) {
                                    Label("Открыть в браузере", systemImage: "safari")
                                }
                                ShareLink(item: url) {
                                    Label("Поделиться ссылкой", systemImage: "link")
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(ref.title.isEmpty ? "Тред №\(ref.num)" : ref.title)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                            .frame(maxWidth: 150)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Меню треда")
                    }
                }
                .onAppear {
                    scrollToGalleryPost = { postNumber in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(postNumber, anchor: .top)
                        }
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8).onChanged { _ in userScrolledSinceStart = true }
                )
                .task(id: "\(ref.board)-\(ref.num)-\(ref.isOffline)") {
                    if !ref.isOffline { OpenThreadStore.shared.open(ref) }
                    await start(proxy)
                }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            offlineDownloads.pendingConfirmation?.isUpdate == true ? "Обновить скачанный тред?" : "Скачать тред?",
            isPresented: Binding(
                get: { offlineDownloads.pendingConfirmation != nil },
                set: { if !$0 { offlineDownloads.dismissPendingConfirmation() } }
            ),
            titleVisibility: .visible
        ) {
            Button(offlineDownloads.pendingConfirmation?.isUpdate == true ? "Обновить" : "Скачать") {
                offlineDownloads.confirmPendingDownload()
            }
            Button("Отмена", role: .cancel) { offlineDownloads.dismissPendingConfirmation() }
        } message: {
            Text(offlineDownloads.pendingConfirmation?.message ?? "")
        }
        .alert(
            "Не удалось подготовить скачивание",
            isPresented: Binding(
                get: { offlineDownloads.preparationError != nil },
                set: { if !$0 { offlineDownloads.dismissPreparationError() } }
            )
        ) {
            Button("ОК") { offlineDownloads.dismissPreparationError() }
        } message: {
            Text(offlineDownloads.preparationError ?? "")
        }
        .onAppear {
            isScreenVisible = true
            rebuildVisiblePosts()
        }
        .onChange(of: vm.postsRevision) { _ in rebuildVisiblePosts() }
        .onChange(of: store.filterRules) { _ in rebuildVisiblePosts() }
        .onChange(of: store.hiddenWords) { _ in rebuildVisiblePosts() }
        .onChange(of: store.hiddenThreads) { _ in rebuildVisiblePosts() }
        .onChange(of: store.filterExceptions) { _ in rebuildVisiblePosts() }
        .onChange(of: showFilteredPosts) { _ in rebuildVisiblePosts() }
        .onChange(of: mediaOnly) { _ in rebuildVisiblePosts() }
        .onChange(of: search) { _ in
            searchIndex = 0
            searchDebounceTask?.cancel()
            searchDebounceTask = Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: 180_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                rebuildVisiblePosts()
                searchDebounceTask = nil
            }
        }
        .refreshable { await vm.load(ref, forceFullRefresh: true) }
        .onDisappear {
            isScreenVisible = false
            scrubbing = false
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            filterGeneration &+= 1
            filterTask?.cancel()
            filterTask = nil
            isFilteringPosts = false
            scrollToGalleryPost = nil
            vm.cancelPendingLoad()
            vm.flushReadProgress(ref: ref)
            ReadStore.shared.flush()
            // Не оставляем незавершённый перевод жить после закрытия треда.
            plans = [:]
            pendingRequests = [:]
            pendingTranslationThread = nil
            transNote = nil
        }
        .onChange(of: ref.board) { _ in resetTranslation() }
        .onChange(of: ref.num) { _ in resetTranslation() }
        .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .branch(let node):
                    BranchSheet(initial: node, lookup: vm.lookup, isOffline: ref.isOffline)
                case .gallery:
                    GalleryView(
                        files: vm.mediaFiles,
                        folder: "\(ref.board)-\(ref.num)",
                        isOffline: ref.isOffline,
                        origins: galleryOrigins,
                        onOpenPost: { postNumber, _ in
                            scrollToGalleryPost?(postNumber)
                        }
                    )
                case .compose(let text):
                    Group {
                        if FourChan.isFour(ref.board) {
                            FourChanComposeView(board: FourChan.raw(ref.board), thread: ref.num, initialText: text) { _ in
                                Task { await vm.load(ref, forceFullRefresh: true) }
                            }
                        } else {
                            ComposeView(board: ref.board, thread: ref.num, initialText: text) { _ in
                                Task { await vm.load(ref) }
                            }
                        }
                    }
                }
            }
            .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .bottom) {
            if let t = transNote {
                Text(t)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                    .padding(.bottom, 60)
            }
        }
        .overlay(alignment: .bottom) {
            if let s = vm.status {
                Text(s)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                    .padding()
            }
        }
        .overlay(alignment: .bottom) {
            if let mediaSaveStatus {
                Text(mediaSaveStatus)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                    .padding(.bottom, 72)
            }
        }
    }

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        if vm.posts.isEmpty && vm.loading {
            ProgressView("Загрузка…")
        } else if vm.posts.isEmpty, let e = vm.error {
            VStack(spacing: 8) {
                ErrorView(text: e) { Task { await vm.load(ref, forceFullRefresh: true) } }
                if let url = API.shared.webURL(board: ref.board, num: ref.num) {
                    Link("Открыть на сайте (там может быть архив)", destination: url)
                        .font(.footnote)
                }
            }
        } else if visiblePosts.isEmpty && isFilteringPosts {
            ProgressView("Применяю фильтры…")
        } else if visiblePosts.isEmpty {
            VStack(spacing: 8) {
                EmptyStateView(
                    icon: "line.3.horizontal.decrease.circle",
                    title: "Нет подходящих постов",
                    message: "Попробуйте изменить поиск или отключить фильтр «Только с медиа». Посты также могут скрываться правилами фильтрации."
                )
                Button("Сбросить поиск и фильтр") {
                    search = ""
                    mediaOnly = false
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
        } else {
            ScrollView(showsIndicators: visiblePosts.count <= 25) {
                LazyVStack(alignment: .leading, spacing: appearance.style == .modern ? (readingDensity == 0 ? 5 : (readingDensity == 2 ? 14 : 10)) : (appearance.style.isClassicBoardTheme ? 0 : 6)) {
                    ForEach(visiblePosts) { post in
                        let idx = visiblePostPositions[post.num] ?? 0
                        PostView(
                            post: post,
                            board: ref.board,
                            threadNum: ref.num,
                            showsReactions: vm.supportsReactions && !ref.isOffline,
                            replyCount: vm.lookup.replies[post.num]?.count ?? 0,
                            lookup: vm.lookup,
                            mediaOnly: mediaOnly,
                            expand: expandThreads,
                            density: readingDensity,
                            hideMedia: readingHideMedia,
                            isOffline: ref.isOffline,
                            onOpen: { idx in openViewer(post: post, idx: idx, scrollTo: { target in
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 350_000_000)
                                    guard !Task.isCancelled else { return }
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(target, anchor: .top)
                                    }
                                    try? await Task.sleep(nanoseconds: 120_000_000)
                                    if !Task.isCancelled { proxy.scrollTo(target, anchor: .top) }
                                }
                            }) },
                            onReplies: { sheet = .branch(BranchNode(num: post.num, mode: .replies)) },
                            onLink: { sheet = .branch(BranchNode(num: $0, mode: .post)) },
                            onReply: ref.isOffline ? nil : { sheet = .compose(">>\(post.num)\n") },
                            onReplyWithQuote: ref.isOffline ? nil : { sheet = .compose(quotedReply(for: post)) },
                            translated: FourChan.isFour(ref.board) && showTranslation ? translations[post.num] : nil,
                            mine: MyPosts.contains(board: ref.board, num: post.num),
                            toMine: post.refs.contains { MyPosts.contains(board: ref.board, num: $0) },
                            filtered: showFilteredPosts && filteredPostIDs.contains(post.num),
                            onAllowPost: { store.addFilterException(post, board: ref.board) },
                        )
                        .id("\(ref.board)/\(ref.num)/\(ref.isOffline)/\(post.num)")
                        .onAppear {
                            vm.markSeen(post.num, ref: ref)
                            if !scrubbing {
                                position = idx
                                ReadStore.shared.setScrollPosition(
                                    board: ref.board,
                                    num: ref.num,
                                    post: post.num
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, appearance.style == .modern ? 16 : (appearance.style.isClassicBoardTheme ? 0 : 6))
                .padding(.vertical, appearance.style == .modern ? 8 : (appearance.style.isClassicBoardTheme ? 0 : 6))
                .readableWidth(for: appearance.style)
                
                .background(TabBarAutoHide(navBar: hideTopBar, suspended: scrubbing || !isActiveAppTab))
            }
        }
    }

    // MARK: Перевод

    private func toggleTranslation() {
        guard FourChan.isFour(ref.board) else { return }
        if !plans.isEmpty && pendingTranslationThread == translationKey {
            flashNote("Перевод уже выполняется")
            return
        }
        if showTranslation {
            showTranslation = false
            return
        }
        guard #available(iOS 18.0, *) else {
            flashNote("Перевод работает на iOS 18 и новее")
            return
        }
        // Посты, которых ещё нет в переводе
        var newPlans: [Int: [TPiece]] = [:]
        var reqs: [String: String] = [:]
        for p in vm.posts where translations[p.num] == nil && !p.plain.isEmpty {
            let pieces = TranslationPlan.pieces(html: p.html)
            newPlans[p.num] = pieces
            reqs.merge(TranslationPlan.requests(num: p.num, pieces: pieces)) { a, _ in a }
        }
        if newPlans.isEmpty {
            if !translations.isEmpty { showTranslation = true }
            return
        }
        if reqs.isEmpty {
            // нечего переводить (только ссылки и числа)
            for (num, pieces) in newPlans {
                translations[num] = TranslationPlan.assemble(pieces, num: num, results: [:])
            }
            showTranslation = true
            return
        }
        plans = newPlans
        pendingRequests = reqs
        pendingTranslationThread = translationKey
        transNote = "Перевожу тред…"
        transTrigger += 1
    }

    private func resetTranslation() {
        translations = [:]
        plans = [:]
        pendingRequests = [:]
        pendingTranslationThread = nil
        showTranslation = false
        transNote = nil
    }

    private func flashNote(_ text: String) {
        transNote = text
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if transNote == text { transNote = nil }
        }
    }

    private func quotedReply(for post: Post) -> String {
        let quotedLines = post.plain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .map { line in line.isEmpty ? ">" : ">\(line)" }
        return ">>\(post.num)\n\(quotedLines.joined(separator: "\n"))\n\n"
    }

    private func moveSearch(_ delta: Int, proxy: ScrollViewProxy) {
        let count = visiblePosts.count
        guard count > 0 else {
            searchIndex = 0
            return
        }
        let current = min(max(searchIndex, 0), count - 1)
        searchIndex = (current + delta + count) % count
        let target = visiblePosts[searchIndex].num
        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .top) }
    }

    /// Бегунок у правого края для быстрой прокрутки больших тредов.
    @ViewBuilder
    private func scrubber(_ proxy: ScrollViewProxy) -> some View {
        let posts = visiblePosts
        if posts.count > 25 {
            GeometryReader { geo in
                let h = geo.size.height
                let thumbH: CGFloat = 44
                let idx = scrubbing ? min(scrubIndex, posts.count - 1) : min(position, posts.count - 1)
                let frac = CGFloat(idx) / CGFloat(max(posts.count - 1, 1))
                let y = frac * max(h - thumbH, 0)
                ZStack(alignment: .topTrailing) {
                    Capsule()
                        .fill(appearance.palette.secondaryText.opacity(scrubbing ? 0.9 : 0.4))
                        .frame(width: scrubbing ? 8 : 5, height: thumbH)
                        .padding(.trailing, 3)
                        .offset(y: y)
                        .allowsHitTesting(false)
                    if scrubbing {
                        Text("№ \(String(posts[idx].num))  ·  \(idx + 1) / \(posts.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                            .offset(x: -22, y: y + 8)
                            .allowsHitTesting(false)
                    }
                    Color.clear
                        .frame(width: 34, height: h)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    scrubbing = true
                                    let f = min(max((v.location.y - thumbH / 2) / max(h - thumbH, 1), 0), 1)
                                    let i = Int((f * CGFloat(posts.count - 1)).rounded())
                                    if i != scrubIndex {
                                        scrubIndex = i
                                    }
                                    if i != position {
                                        position = i
                                        proxy.scrollTo(posts[i].num, anchor: .top)
                                    }
                                }
                                .onEnded { _ in
                                    scrubbing = false
                                }
                        )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
    }

    private var galleryOrigins: [MediaOrigin?] {
        vm.posts.flatMap { post in
            Array(
                repeating: Optional(MediaOrigin(
                    board: ref.board,
                    threadNumber: ref.num,
                    threadTitle: ref.title,
                    postNumber: post.num,
                    isDownloaded: ref.isOffline
                )),
                count: post.files.count
            )
        }
    }

    private func saveThreadMediaToLibrary() {
        guard !isSavingMediaToLibrary, !PrivacyMode.isEnabled else { return }
        let requests = vm.posts.flatMap { post in
            post.files.compactMap { file -> SavedMediaRequest? in
                guard file.kind != .other,
                      let remoteURL = API.shared.url(file.path),
                      let sourceURL = resolvedMediaURL(for: file.path, offline: ref.isOffline) else { return nil }
                return SavedMediaRequest(
                    file: file,
                    remoteURL: remoteURL,
                    sourceURL: sourceURL,
                    origin: MediaOrigin(
                        board: ref.board,
                        threadNumber: ref.num,
                        threadTitle: ref.title,
                        postNumber: post.num,
                        isDownloaded: ref.isOffline
                    )
                )
            }
        }
        guard !requests.isEmpty else {
            mediaSaveStatus = "Нет доступных файлов для сохранения."
            return
        }

        isSavingMediaToLibrary = true
        mediaLibrarySaveTask = Task {
            let result = await SavedMediaStore.shared.saveBatch(requests) { completed, total in
                mediaSaveStatus = "Сохраняю в медиатеку \(completed) из \(total)…"
            }
            isSavingMediaToLibrary = false
            mediaLibrarySaveTask = nil
            let summary: String
            if Task.isCancelled {
                summary = "Сохранение отменено. Успело сохраниться: \(result.saved)"
            } else {
                var value = "В медиатеку сохранено: \(result.saved)"
                if result.alreadySaved > 0 { value += ", уже было: \(result.alreadySaved)" }
                if result.failed > 0 { value += ", ошибок: \(result.failed)" }
                summary = value
            }
            mediaSaveStatus = summary
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if mediaSaveStatus == summary { mediaSaveStatus = nil }
        }
    }

    /// Открывает просмотрщик по всем медиа треда, начиная с нажатого файла:
    /// когда файлы поста заканчиваются, листание идёт к следующему посту.
    private func openViewer(post: Post, idx: Int, scrollTo: @escaping (Int) -> Void) {
        var all: [MediaFile] = []
        var postNumbers: [Int] = []
        var origins: [MediaOrigin?] = []
        var start = idx
        for p in visiblePosts {
            if p.num == post.num { start = all.count + idx }
            all.append(contentsOf: p.files)
            postNumbers.append(contentsOf: repeatElement(p.num, count: p.files.count))
            let origin = MediaOrigin(
                board: ref.board,
                threadNumber: ref.num,
                threadTitle: ref.title,
                postNumber: p.num,
                isDownloaded: ref.isOffline
            )
            origins.append(contentsOf: repeatElement(Optional(origin), count: p.files.count))
        }
        viewer = ViewerState(
            files: all,
            index: start,
            isOffline: ref.isOffline,
            postNumbers: postNumbers,
            origins: origins,
            onOpenPost: { postNumber, _ in scrollTo(postNumber) }
        )
    }

    /// Находим сохранённую позицию за O(log n), не создавая временный отфильтрованный массив.
    private func nearestPost(atOrBefore number: Int) -> Int? {
        if vm.lookup.byNum[number] != nil { return number }
        var lower = 0
        var upper = vm.posts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if vm.posts[middle].num <= number {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        if lower > 0 { return vm.posts[lower - 1].num }
        return vm.posts.first?.num
    }

    /// Загрузка, возврат на место чтения и автообновление.
    private func start(_ proxy: ScrollViewProxy) async {
        let key = "\(ref.board)-\(ref.num)-\(ref.isOffline)"
        // .task перезапускается при каждом возвращении на экран. Если тред уже
        // загружен, не грузим его заново и не прыгаем к сохранённой позиции:
        // только возобновляем периодическое обновление.
        let resuming = startedKey == key && !vm.posts.isEmpty
        if !resuming {
            startedKey = key
            userScrolledSinceStart = false
            let savedPosition = ref.targetPost
                ?? ReadStore.shared.scrollPosition(board: ref.board, num: ref.num)
            if !ref.isOffline {
                store.addHistory(ref)
                ReadStore.shared.visit(board: ref.board, num: ref.num)
            }
            await vm.load(ref)
            // Если сохранённый пост удалили/скрыли при обновлении треда,
            // возвращаемся к ближайшему существующему посту, а не в начало.
            let restorePost = savedPosition.flatMap { nearestPost(atOrBefore: $0) } ?? vm.restoreTarget

            if let target = restorePost {
                // LazyVStack на медленных устройствах может не успеть построиться
                // за первый интервал, поэтому пробуем дважды. Если пользователь уже
                // начал прокручивать сам, не мешаем ему.
                for delay in [350_000_000, 600_000_000] as [UInt64] {
                    try? await Task.sleep(nanoseconds: delay)
                    if Task.isCancelled || userScrolledSinceStart { break }
                    proxy.scrollTo(target, anchor: .top)
                }
            }
        }

        // Локальная копия неизменна: не запускаем цикл периодического обновления.
        guard !ref.isOffline else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled { break }
            if isActiveAppTab && isScreenVisible && autoRefresh && !slow && !vm.gone && !ref.isOffline {
                await vm.load(ref)
            }
        }
    }
}
