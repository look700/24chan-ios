import SwiftUI
import WebKit
import AVFoundation
import AVKit

/// Показывает просмотрщик поверх всего приложения: фон прозрачный, поэтому при закрытии свайпом
/// он плавно растворяется, а не «улетает» вместе с чёрным экраном.
enum ViewerPresenter {
    static func present(_ state: ViewerState) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        if top is UIHostingController<MediaViewer> { return }

        var hostRef: UIViewController?
        let view = MediaViewer(state: state, onClose: { animated in
            hostRef?.dismiss(animated: animated) { hostRef = nil }
        })
        let host = UIHostingController(rootView: view)
        hostRef = host
        host.view.backgroundColor = .clear
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        top.present(host, animated: true)
    }
}

/// Загрузка картинки через общий кэш (память → диск → сеть).
actor ImageLoadCoordinator {
    static let shared = ImageLoadCoordinator()

    private struct PendingLoad {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
    }

    private var pending: [String: PendingLoad] = [:]

    /// Одинаковые URL и размер декодирования используют одну сетевую/дисковую загрузку.
    /// Отмена одного экрана не прерывает запрос, пока он нужен другим видимым ячейкам.
    func load(
        key: String,
        operation: @escaping @Sendable () async -> UIImage?
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }

        let waiterID = UUID()
        let entryID: UUID
        let task: Task<UIImage?, Never>

        if var existing = pending[key] {
            existing.waiters.insert(waiterID)
            pending[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let id = UUID()
            let created = Task.detached(priority: .userInitiated, operation: operation)
            pending[key] = PendingLoad(id: id, task: created, waiters: [waiterID])
            entryID = id
            task = created
        }

        return await withTaskCancellationHandler {
            let image = await task.value
            finish(key: key, entryID: entryID, waiterID: waiterID, cancelIfLast: false)
            return Task.isCancelled ? nil : image
        } onCancel: {
            Task {
                await self.finish(key: key, entryID: entryID, waiterID: waiterID, cancelIfLast: true)
            }
        }
    }

    private func finish(key: String, entryID: UUID, waiterID: UUID, cancelIfLast: Bool) {
        guard var entry = pending[key],
              entry.id == entryID,
              entry.waiters.remove(waiterID) != nil else { return }

        if entry.waiters.isEmpty {
            pending.removeValue(forKey: key)
            if cancelIfLast { entry.task.cancel() }
        } else {
            pending[key] = entry
        }
    }
}

/// Загрузка картинки через общий кэш (память → диск → сеть).
enum ImageLoader {
    static func requestKey(for url: URL, maxPixelSize: Int, allowsNetwork: Bool) -> String {
        let targetPixelSize = ImageCache.pixelBucket(for: maxPixelSize)
        let policy = allowsNetwork ? "network" : "local"
        return "\(url.absoluteString)|\(targetPixelSize)|\(policy)"
    }

    static func load(
        _ url: URL,
        maxPixelSize: Int = 4096,
        allowsNetwork: Bool = true
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let targetPixelSize = ImageCache.pixelBucket(for: maxPixelSize)
        if let cached = ImageCache.image(for: url, maxPixelSize: targetPixelSize) { return cached }

        let requestKey = requestKey(for: url, maxPixelSize: targetPixelSize, allowsNetwork: allowsNetwork)
        return await ImageLoadCoordinator.shared.load(key: requestKey) {
            await loadUncached(url, targetPixelSize: targetPixelSize, allowsNetwork: allowsNetwork)
        }
    }

    private static func loadUncached(
        _ url: URL,
        targetPixelSize: Int,
        allowsNetwork: Bool
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }

        // Архивные медиа представлены локальными файлами с хешированными именами.
        // Не отправляем file:// в URLSession: декодируем файл напрямую на worker queue.
        if url.isFileURL {
            let dataWorker = Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                return try? Data(contentsOf: url, options: .mappedIfSafe)
            }
            let data = await withTaskCancellationHandler {
                await dataWorker.value
            } onCancel: {
                dataWorker.cancel()
            }
            guard !Task.isCancelled, let data else { return nil }
            let imageWorker = Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return ImageCache.decode(data, maxPixelSize: targetPixelSize)
            }
            let image = await withTaskCancellationHandler {
                await imageWorker.value
            } onCancel: {
                imageWorker.cancel()
            }
            guard !Task.isCancelled, let image else { return nil }
            ImageCache.store(image, for: url, maxPixelSize: targetPixelSize)
            return image
        }

        let key = url.absoluteString
        let diskWorker = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            if let archived = DiskCache.read("archiveMedia", key: key) {
                guard !Task.isCancelled else { return nil }
                if let image = ImageCache.decode(archived, maxPixelSize: targetPixelSize) {
                    return image
                }
            }
            guard !Task.isCancelled,
                  let data = DiskCache.read("img", key: key),
                  !Task.isCancelled else { return nil }
            return ImageCache.decode(data, maxPixelSize: targetPixelSize)
        }
        let disk = await withTaskCancellationHandler {
            await diskWorker.value
        } onCancel: {
            diskWorker.cancel()
        }
        guard !Task.isCancelled else { return nil }
        if let disk {
            ImageCache.store(disk, for: url, maxPixelSize: targetPixelSize)
            return disk
        }

        guard allowsNetwork, !Task.isCancelled else { return nil }

        do {
            let data = try await API.shared.data(url)
            guard !Task.isCancelled else { return nil }
            // Декодирование ImageIO выполняем не на MainActor: большие оригиналы
            // иначе блокируют прокрутку и перелистывание галереи.
            let decodeWorker = Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return ImageCache.decode(data, maxPixelSize: targetPixelSize)
            }
            let decoded = await withTaskCancellationHandler {
                await decodeWorker.value
            } onCancel: {
                decodeWorker.cancel()
            }
            guard !Task.isCancelled, let image = decoded else { return nil }
            ImageCache.store(image, for: url, maxPixelSize: targetPixelSize)
            Task.detached(priority: .utility) { DiskCache.write("img", key: key, data: data) }
            return image
        } catch {
            return nil
        }
    }
}

struct MediaViewer: View {
    let state: ViewerState
    /// Закрыть просмотрщик (параметр — с анимацией или без).
    let onClose: (Bool) -> Void
    @State private var closing = false
    @State private var index: Int
    @State private var shareItem: ShareItem?
    @State private var busy = false
    @State private var operationTask: Task<Void, Never>?
    @State private var errorText: String?
    @State private var toast: String?
    @State private var dragOffset: CGFloat = 0
    @State private var zoomed = false
    @State private var prefetchTask: Task<Void, Never>?
    @State private var muteOverride = false
    @AppStorage("playerMuted") private var muted = false
    @AppStorage("muteVideosByDefault") private var muteVideosByDefault = false
    @AppStorage("playbackSpeed") private var playbackSpeed = 1.0
    @AppStorage("paranoia") private var privacyMode = false

    init(state: ViewerState, onClose: @escaping (Bool) -> Void) {
        self.state = state
        self.onClose = onClose
        _index = State(initialValue: state.index)
    }

    /// Прозрачность чёрного фона: при протягивании вниз фон светлеет и проступает тред.
    private var backgroundOpacity: Double {
        closing ? 0 : max(0.0, 1 - Double(dragOffset) / 320)
    }

    private var current: MediaFile? {
        state.files.indices.contains(index) ? state.files[index] : nil
    }

    private func mediaURL(at pageIndex: Int) -> URL? {
        guard state.files.indices.contains(pageIndex) else { return nil }
        if state.localURLs.indices.contains(pageIndex), let local = state.localURLs[pageIndex] {
            return local
        }
        return resolvedMediaURL(for: state.files[pageIndex].path, offline: state.isOffline)
    }

    private var currentOrigin: MediaOrigin? {
        state.origins.indices.contains(index) ? state.origins[index] : nil
    }

    private var currentIsVideo: Bool {
        guard let kind = current?.kind else { return false }
        return kind == .video || kind == .vlc
    }

    private var currentMuted: Bool {
        muteVideosByDefault && currentIsVideo && !muteOverride ? true : muted
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backgroundOpacity).ignoresSafeArea()

            MediaPager(
                index: $index,
                count: state.files.count,
                isZoomed: zoomed,
                pageRevision: "\(muted)-\(muteVideosByDefault)-\(muteOverride)-\(playbackSpeed)-\(privacyMode)",
                page: { pageIndex, active in
                    let file = state.files[pageIndex]
                    // Каждая соседняя страница получает собственное эффективное состояние mute.
                    // Иначе видео рядом с изображением могло стартовать со звуком,
                    // а ручное выключение mute могло тут же отменяться флагом muteOnStart.
                    let pageMuted = muteVideosByDefault
                        && (file.kind == .video || file.kind == .vlc)
                        && !muteOverride ? true : muted
                    return AnyView(page(for: file, at: pageIndex, active: active, muted: pageMuted))
                },
                onVerticalDrag: { dragOffset = $0 },
                onVerticalDismiss: {
                    withAnimation(.easeOut(duration: 0.2)) { closing = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onClose(false) }
                },
                onVerticalCancel: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        dragOffset = 0
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .offset(y: dragOffset)
            .scaleEffect(1 - min(dragOffset / 1500, 0.15))
            .opacity(closing ? 0 : 1)
        }
        // safeAreaInset передаёт уменьшенную область и UIKit-пейджеру.
        // В альбомной ориентации дочерний UIHostingController больше не рисует
        // видео/изображение под верхней панелью.
        .safeAreaInset(edge: .top, spacing: 0) {
            topBar
                .opacity(max(0, 1 - Double(dragOffset) / 150))
                .opacity(closing ? 0 : 1)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            muteOverride = false
            prefetchAdjacentImages()
        }
        .onChange(of: index) { _ in
            muteOverride = false
            zoomed = false
            prefetchAdjacentImages()
        }
        .onChange(of: muteVideosByDefault) { _ in
            muteOverride = false
        }
        .onDisappear { prefetchTask?.cancel(); operationTask?.cancel() }
        .sheet(item: $shareItem) {
            ActivityView(url: $0.url)
                .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .bottom) {
            if let t = toast {
                Text(t)
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .padding(.bottom, 40)
            }
        }
        .alert("Ошибка", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func prefetchAdjacentImages() {
        prefetchTask?.cancel()
        guard !PrivacyMode.isEnabled else { return }
        let candidates = [index - 1, index + 1].compactMap { candidate -> URL? in
            guard state.files.indices.contains(candidate),
                  state.files[candidate].kind == .image else { return nil }
            return mediaURL(at: candidate)
        }
        guard !candidates.isEmpty else { return }
        prefetchTask = Task {
            for url in candidates {
                guard !Task.isCancelled else { return }
                _ = await ImageLoader.load(url, maxPixelSize: 2048)
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button { onClose(true) } label: {
                Image(systemName: "xmark.circle.fill").font(.title2)
            }
            if current != nil {
                Button { startOrCancelOperation { await saveToMedia() } } label: {
                    Image(systemName: busy ? "xmark.circle.fill" : "arrow.down.to.line").font(.title3.weight(.semibold))
                }
                .accessibilityLabel(busy ? "Отменить загрузку" : "Сохранить в медиа")
                .disabled(privacyMode && !busy)
            }
            Spacer()
            if let f = current {
                VStack(spacing: 0) {
                    Text("\(index + 1) / \(state.files.count)").font(.subheadline.bold())
                    Text(f.sizeText + (f.width > 0 ? " · \(f.width)×\(f.height)" : ""))
                        .font(.caption2)
                        .opacity(0.8)
                }
            }
            Spacer()
            if state.postNumbers.indices.contains(index),
               state.postNumbers[index] > 0,
               state.onOpenPost != nil {
                Button {
                    let target = state.postNumbers[index]
                    onClose(true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        let origin = state.origins.indices.contains(index) ? state.origins[index] : nil
                        state.onOpenPost?(target, origin)
                    }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.title3.weight(.semibold))
                }
                .accessibilityLabel("Перейти к посту")
                .padding(.trailing, 6)
            }
            if let f = current, f.kind == .video || f.kind == .vlc || f.kind == .audio {
                Button {
                    muteOverride = true
                    muted = !currentMuted
                } label: {
                    Image(systemName: currentMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.title3)
                }
                .padding(.trailing, 6)
            }
            if let kind = current?.kind, kind == .video || kind == .vlc || kind == .audio {
                Menu {
                    Picker("Скорость", selection: $playbackSpeed) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                            Text("\(rate, specifier: "%.2g")×").tag(rate)
                        }
                    }
                } label: {
                    Text("\(playbackSpeed, specifier: "%.2g")×")
                        .font(.subheadline.bold())
                }
                .padding(.trailing, 6)
            }
            if busy {
                Button { operationTask?.cancel() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }
                .accessibilityLabel("Отменить загрузку")
            } else {
                Menu {
                    Button { startOrCancelOperation { await share() } } label: {
                        Label("Поделиться / в Файлы", systemImage: "square.and.arrow.up")
                    }
                    if current != nil {
                        Button { startOrCancelOperation { await saveToMedia() } } label: {
                            Label("Сохранить в медиа", systemImage: "arrow.down.to.line")
                        }
                        .disabled(privacyMode)
                    }
                    if let f = current, f.kind == .image || f.kind == .video || f.kind == .vlc || f.kind == .gif {
                        Button { startOrCancelOperation { await saveToPhotos() } } label: {
                            Label("Сохранить в Фото", systemImage: "photo")
                        }
                    }
                    if let f = current, f.kind == .image || f.kind == .gif {
                        Button { openReverseSearch("google") } label: {
                            Label("Найти похожее в Google", systemImage: "magnifyingglass")
                        }
                        Button { openReverseSearch("yandex") } label: {
                            Label("Найти похожее в Яндексе", systemImage: "magnifyingglass")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.down.circle.fill").font(.title2)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.black.opacity(backgroundOpacity))
    }

    @ViewBuilder
    private func page(for f: MediaFile, at pageIndex: Int, active: Bool, muted: Bool, muteOnStart: Bool = false) -> some View {
        if let url = mediaURL(at: pageIndex) {
            switch f.kind {
            case .image:
                ZoomableImage(url: url, isActive: active, isZoomed: $zoomed)
                    .accessibilityLabel("Изображение")
                    .accessibilityHint("Дважды коснитесь для увеличения, перемещайте увеличенное изображение. Если загрузка не удалась, коснитесь экрана для повтора.")
            case .gif:
                WebMediaView(url: url, isActive: active)
                    .id(privacyMode)
            case .video:
                // MP4/MOV используют системный AVPlayer; VLC оставляем для остальных кодеков.
                VideoPage(url: url, isActive: active, muted: muted, speed: playbackSpeed, muteOnStart: muteOnStart, onZoomChanged: { zoomed = $0 })
            case .vlc, .audio:
                VLCPage(
                    url: url,
                    isActive: active,
                    muted: muted,
                    speed: playbackSpeed,
                    isAudio: f.kind == .audio,
                    muteOnStart: muteOnStart,
                    onZoomChanged: { zoomed = $0 }
                )
            case .other:
                Text("Этот тип файла нельзя показать в приложении.\nСкачайте его кнопкой сверху.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding()
            }
        } else if state.isOffline {
            Text("Это вложение не было сохранено в скачанной копии.")
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding()
        } else {
            Color.clear
        }
    }

    private func startOrCancelOperation(_ operation: @escaping () async -> Void) {
        if busy {
            operationTask?.cancel()
            return
        }
        operationTask = Task {
            await operation()
            operationTask = nil
        }
    }

    private func share() async {
        guard let f = current,
              let url = mediaURL(at: index) else {
            errorText = "Файл недоступен в локальной копии."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let local = try await Downloader.downloadToTemp(url, fileName: f.name)
            shareItem = ShareItem(url: local)
        } catch {
            errorText = error.localizedDescription
        }
    }
}


// MARK: - Стабильная постраничная галерея

/// UIPageViewController сохраняет неизменную модель перехода и создаёт только
/// текущую и соседние страницы. Список страниц не перестраивается во время свайпа.
private struct MediaPager: UIViewControllerRepresentable {
    @Binding var index: Int
    let count: Int
    let isZoomed: Bool
    let pageRevision: String
    let page: (Int, Bool) -> AnyView
    let onVerticalDrag: (CGFloat) -> Void
    let onVerticalDismiss: () -> Void
    let onVerticalCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 0]
        )
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .black
        context.coordinator.pageController = controller
        context.coordinator.parent = self

        if count > 0 {
            controller.setViewControllers(
                [context.coordinator.host(at: min(max(index, 0), count - 1))],
                direction: .forward,
                animated: false
            )
        }
        context.coordinator.installDismissGesture(on: controller.view)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.pageController = controller
        guard count > 0 else { return }

        if !coordinator.isTransitioning, coordinator.displayedIndex != index {
            let oldIndex = coordinator.displayedIndex
            coordinator.displayedIndex = min(max(index, 0), count - 1)
            let direction: UIPageViewController.NavigationDirection =
                coordinator.displayedIndex >= oldIndex ? .forward : .reverse
            controller.setViewControllers(
                [coordinator.host(at: coordinator.displayedIndex)],
                direction: direction,
                animated: false
            )
            coordinator.refreshPages()
            coordinator.trimPages()
        } else if !coordinator.isTransitioning && coordinator.lastPageRevision != pageRevision {
            coordinator.refreshPages()
        }
        coordinator.lastPageRevision = pageRevision
    }

    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        if let pan = coordinator.dismissPan { pan.view?.removeGestureRecognizer(pan) }
        coordinator.dismissPan = nil
        controller.dataSource = nil
        controller.delegate = nil
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: MediaPager
        weak var pageController: UIPageViewController?
        var displayedIndex: Int
        var isTransitioning = false
        var lastPageRevision: String
        var pages: [Int: UIHostingController<AnyView>] = [:]
        var dismissPan: UIPanGestureRecognizer?

        init(_ parent: MediaPager) {
            self.parent = parent
            displayedIndex = parent.index
            lastPageRevision = parent.pageRevision
        }

        func host(at index: Int) -> UIViewController {
            if let existing = pages[index] { return existing }
            let host = UIHostingController(rootView: parent.page(index, index == displayedIndex))
            host.view.backgroundColor = .black
            host.view.isOpaque = true
            pages[index] = host
            return host
        }

        private func index(of controller: UIViewController) -> Int? {
            pages.first(where: { $0.value === controller })?.key
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard !parent.isZoomed, let current = index(of: viewController), current > 0 else { return nil }
            return host(at: current - 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard !parent.isZoomed, let current = index(of: viewController), current + 1 < parent.count else { return nil }
            return host(at: current + 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            isTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            isTransitioning = false
            if completed, let visible = pageViewController.viewControllers?.first,
               let newIndex = index(of: visible) {
                displayedIndex = newIndex
                parent.index = newIndex
            }
            refreshPages()
            trimPages()
        }

        func refreshPages() {
            // Сначала останавливаем все неактивные страницы и только потом
            // запускаем текущую. Порядок обхода Dictionary не определён:
            // без двух фаз старый и новый ролики могли кратковременно играть вместе.
            for (pageIndex, host) in pages where pageIndex != displayedIndex {
                host.rootView = parent.page(pageIndex, false)
            }
            if let activeHost = pages[displayedIndex] {
                activeHost.rootView = parent.page(displayedIndex, true)
            }
        }

        func trimPages() {
            let lower = max(0, displayedIndex - 1)
            let upper = min(parent.count - 1, displayedIndex + 1)
            pages = pages.filter { $0.key >= lower && $0.key <= upper }
        }

        func installDismissGesture(on view: UIView) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            view.addGestureRecognizer(pan)
            dismissPan = pan
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === dismissPan,
                  !parent.isZoomed,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.y > 0 && velocity.y > abs(velocity.x) * 1.15
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
            let translation = max(0, pan.translation(in: pan.view).y)
            switch pan.state {
            case .began, .changed:
                parent.onVerticalDrag(translation)
            case .ended:
                if translation > 120 || pan.velocity(in: pan.view).y > 650 {
                    parent.onVerticalDismiss()
                } else {
                    parent.onVerticalCancel()
                }
            case .cancelled, .failed:
                parent.onVerticalCancel()
            default:
                break
            }
        }
    }
}

extension MediaViewer {
    /// Передаём публичный URL изображения поисковику; локальные архивные копии
    /// не подходят для поиска по URL, поэтому используем исходный адрес файла.
    fileprivate func openReverseSearch(_ provider: String) {
        guard let file = current,
              file.kind == .image || file.kind == .gif,
              let imageURL = API.shared.url(file.path) else { return }

        let endpoint: String
        var queryItems: [URLQueryItem]
        switch provider {
        case "google":
            endpoint = "https://lens.google.com/upload"
            queryItems = [URLQueryItem(name: "url", value: imageURL.absoluteString)]
        case "yandex":
            endpoint = "https://yandex.com/images/search"
            queryItems = [
                URLQueryItem(name: "rpt", value: "imageview"),
                URLQueryItem(name: "url", value: imageURL.absoluteString)
            ]
        default:
            return
        }

        guard var components = URLComponents(string: endpoint) else { return }
        components.queryItems = queryItems
        guard let searchURL = components.url else {
            errorText = "Не удалось сформировать ссылку для поиска."
            return
        }
        UIApplication.shared.open(searchURL)
    }

    fileprivate func saveToPhotos() async {
        guard let f = current,
              let url = mediaURL(at: index) else {
            errorText = "Файл недоступен в локальной копии."
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await Downloader.saveToPhotos(url, kind: f.kind, fileName: f.name)
            toast = "Сохранено в Фото"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            toast = nil
        } catch is CancellationError {
            toast = "Загрузка отменена"
        } catch {
            errorText = error.localizedDescription
        }
    }

    fileprivate func saveToMedia() async {
        guard let f = current,
              let sourceURL = mediaURL(at: index),
              let remoteURL = API.shared.url(f.path) else {
            errorText = "Файл недоступен для сохранения."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let didSave = try await SavedMediaStore.shared.save(
                SavedMediaRequest(
                    file: f,
                    remoteURL: remoteURL,
                    sourceURL: sourceURL,
                    origin: currentOrigin
                )
            )
            toast = didSave ? "Добавлено в «Скачанные»" : "Уже есть в «Скачанных»"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            toast = nil
        } catch is CancellationError {
            toast = "Загрузка отменена"
        } catch {
            errorText = error.localizedDescription
        }
    }

}

// MARK: - Общие элементы управления воспроизведением

/// Единая панель управления для всех аудио- и видеоформатов.