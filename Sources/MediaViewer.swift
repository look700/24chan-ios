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
enum ImageLoader {
    static func load(_ url: URL, maxPixelSize: Int = 4096) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let targetPixelSize = ImageCache.pixelBucket(for: maxPixelSize)
        if let cached = ImageCache.image(for: url, maxPixelSize: targetPixelSize) { return cached }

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

            // Панель сверху отделена от области вывода медиа.
            VStack(spacing: 0) {
                topBar
                    .opacity(max(0, 1 - Double(dragOffset) / 150))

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
                        return AnyView(page(for: file, active: active, muted: pageMuted))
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
            }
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
        .onDisappear { prefetchTask?.cancel() }
        .sheet(item: $shareItem) { ActivityView(url: $0.url) }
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
                  state.files[candidate].kind == .image,
                  let remote = API.shared.url(state.files[candidate].path) else { return nil }
            return DiskCache.localURL("archiveMedia", key: remote.absoluteString) ?? remote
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
                ProgressView().tint(.white)
            } else {
                Menu {
                    Button { Task { await share() } } label: {
                        Label("Поделиться / в Файлы", systemImage: "square.and.arrow.up")
                    }
                    if let f = current, f.kind == .image || f.kind == .video || f.kind == .vlc || f.kind == .gif {
                        Button { Task { await saveToPhotos() } } label: {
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
    private func page(for f: MediaFile, active: Bool, muted: Bool, muteOnStart: Bool = false) -> some View {
        if let remoteURL = API.shared.url(f.path) {
            let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            switch f.kind {
            case .image:
                ZoomableImage(url: url, isActive: active, isZoomed: $zoomed)
                    .accessibilityLabel("Изображение")
                    .accessibilityHint("Дважды коснитесь для увеличения. Увеличенное изображение можно перемещать.")
            case .gif:
                WebMediaView(url: url, isActive: active)
                    .id(privacyMode)
            case .video:
                // MP4/MOV используют системный AVPlayer; VLC оставляем для остальных кодеков.
                VideoPage(url: url, isActive: active, muted: muted, speed: playbackSpeed, muteOnStart: muteOnStart)
            case .vlc, .audio:
                VLCPage(
                    url: url,
                    isActive: active,
                    muted: muted,
                    speed: playbackSpeed,
                    isAudio: f.kind == .audio,
                    muteOnStart: muteOnStart
                )
            case .other:
                Text("Этот тип файла нельзя показать в приложении.\nСкачайте его кнопкой сверху.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding()
            }
        } else {
            Color.clear
        }
    }

    private func share() async {
        guard let f = current, let remoteURL = API.shared.url(f.path) else { return }
        let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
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
            guard let current = index(of: viewController), current > 0 else { return nil }
            return host(at: current - 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let current = index(of: viewController), current + 1 < parent.count else { return nil }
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
        guard let f = current, let remoteURL = API.shared.url(f.path) else { return }
        let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
        busy = true
        defer { busy = false }
        do {
            try await Downloader.saveToPhotos(url, kind: f.kind, fileName: f.name)
            toast = "Сохранено в Фото"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            toast = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    fileprivate func openInVLC() {
        guard let f = current,
              let remoteURL = API.shared.url(f.path) else { return }
        let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
        guard let vlc = URL(string: "vlc://" + url.absoluteString) else { return }
        UIApplication.shared.open(vlc) { ok in
            if !ok { errorText = "Не удалось открыть VLC. Установите VLC for Mobile из App Store." }
        }
    }
}

// MARK: - Общие элементы управления воспроизведением

/// Единая панель управления для всех аудио- и видеоформатов.
struct PlaybackControlBar: View {
    @Binding var progress: Double
    let timeText: String
    let isPlaying: Bool
    let onToggle: () -> Void
    let onSeek: (Double) -> Void
    let isSeekEnabled: Bool
    @State private var isEditing = false
    @State private var draftProgress = 0.0

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 28)
            }
            .accessibilityLabel(isPlaying ? "Пауза" : "Воспроизвести")

            Slider(
                value: Binding(
                    get: { isEditing ? draftProgress : progress },
                    set: { draftProgress = $0 }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    if editing {
                        draftProgress = progress
                        isEditing = true
                    } else {
                        isEditing = false
                        onSeek(draftProgress)
                    }
                }
            )
            .disabled(!isSeekEnabled || timeText == "0:00 / 0:00")

            Text(timeText)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .padding(.bottom, 34)
    }
}

// MARK: - Картинка с зумом

/// Прокручиваемая картинка: щипок приближает к точке между пальцами, двойное касание — к месту касания,
/// приближенную картинку можно свободно двигать, листание медиа при этом не срабатывает.
final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let failLabel = UILabel()
    private var imageSize = CGSize.zero
    private var laidOutSize = CGSize.zero
    private var lastZoomed = false
    var onZoomChange: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        decelerationRate = .fast
        panGestureRecognizer.isEnabled = false

        imageView.contentMode = .scaleToFill
        addSubview(imageView)

        spinner.color = .white
        spinner.startAnimating()
        addSubview(spinner)

        failLabel.text = "Не удалось загрузить"
        failLabel.textColor = UIColor(white: 1, alpha: 0.6)
        failLabel.font = .preferredFont(forTextStyle: .footnote)
        failLabel.isHidden = true
        failLabel.sizeToFit()
        addSubview(failLabel)

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showLoading() {
        imageView.image = nil
        imageSize = .zero
        failLabel.isHidden = true
        spinner.startAnimating()
        setNeedsLayout()
    }

    func setImage(_ image: UIImage?) {
        spinner.stopAnimating()
        guard let image else {
            failLabel.isHidden = false
            setNeedsLayout()
            return
        }
        failLabel.isHidden = true
        imageView.image = image
        imageSize = image.size
        lastZoomed = false
        onZoomChange?(false)
        laidOutSize = .zero
        setNeedsLayout()
    }

    func resetZoom() {
        if zoomScale != 1 { setZoomScale(1, animated: false) }
        updatePanGesture()
    }

    private func updatePanGesture() {
        let shouldPan = zoomScale > 1.02
        if panGestureRecognizer.isEnabled != shouldPan {
            panGestureRecognizer.isEnabled = shouldPan
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        failLabel.sizeToFit()
        failLabel.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if bounds.size != laidOutSize {
            laidOutSize = bounds.size
            fitImage()
        }
        centerContent()
    }

    private func fitImage() {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        zoomScale = 1
        let s = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        // без «лишних» долей пикселя, иначе прокрутка перехватывает жесты у листания и закрытия
        let fitted = CGSize(
            width: min(imageSize.width * s, bounds.width),
            height: min(imageSize.height * s, bounds.height)
        )
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
        maximumZoomScale = max(
            4,
            max(imageSize.width / max(fitted.width, 1), imageSize.height / max(fitted.height, 1)) * 2
        )
        centerContent()
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }

    private func centerContent() {
        let x = max((bounds.width - contentSize.width) / 2, 0)
        let y = max((bounds.height - contentSize.height) / 2, 0)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
        // При изменении размера области просмотра центрируем изображение заново.
        // Иначе старый contentOffset оставляет его сдвинутым за край экрана.
        if zoomScale <= 1.02 {
            let centeredOffset = CGPoint(x: -inset.left, y: -inset.top)
            if contentOffset != centeredOffset {
                setContentOffset(centeredOffset, animated: false)
            }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        updatePanGesture()
        let zoomed = zoomScale > 1.02
        if zoomed != lastZoomed {
            lastZoomed = zoomed
            onZoomChange?(zoomed)
        }
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if zoomScale > 1.05 {
            setZoomScale(1, animated: true)
            return
        }
        let target = min(3, maximumZoomScale)
        let p = g.location(in: imageView)
        let w = bounds.width / target
        let h = bounds.height / target
        zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
    }
}

struct ZoomableImage: UIViewRepresentable {
    let url: URL
    var isActive: Bool = true
    @Binding var isZoomed: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        context.coordinator.view = view
        view.onZoomChange = { zoomed in DispatchQueue.main.async { isZoomed = zoomed } }
        if isActive {
            context.coordinator.activate(url)
        } else {
            context.coordinator.prepare(url)
        }
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.onZoomChange = { zoomed in DispatchQueue.main.async { isZoomed = zoomed } }
        if isActive {
            context.coordinator.activate(url)
        } else {
            context.coordinator.prepare(url)
            context.coordinator.deactivate()
        }
    }

    static func dismantleUIView(_ view: ZoomScrollView, coordinator: Coordinator) {
        coordinator.deactivate()
    }

    @MainActor
    final class Coordinator {
        var url: URL?
        weak var view: ZoomScrollView?
        var task: Task<Void, Never>?
        private var isActive = false
        private var didAttemptCurrentURL = false

        func prepare(_ url: URL) {
            guard self.url != url else { return }
            task?.cancel()
            task = nil
            self.url = url
            didAttemptCurrentURL = false
            view?.showLoading()
        }

        func activate(_ url: URL) {
            prepare(url)
            isActive = true
            guard !didAttemptCurrentURL, task == nil else { return }
            task = Task { [weak self] in
                let image = await ImageLoader.load(url)
                guard !Task.isCancelled, let self, self.isActive, self.url == url else { return }
                self.view?.setImage(image)
                self.didAttemptCurrentURL = true
                self.task = nil
            }
        }

        func deactivate() {
            isActive = false
            task?.cancel()
            task = nil
            view?.resetZoom()
        }
    }
}

// MARK: - Анимированные GIF через WKWebView

struct WebMediaView: UIViewRepresentable {
    let url: URL
    let isActive: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func makeConfiguration(privacyMode: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if privacyMode {
            // GIF загружается самим WebKit, поэтому используем непостоянное хранилище.
            config.websiteDataStore = .nonPersistent()
        }
        return config
    }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: Self.makeConfiguration(privacyMode: PrivacyMode.isEnabled))
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.isUserInteractionEnabled = false
        web.allowsBackForwardNavigationGestures = false
        if isActive {
            context.coordinator.load(url, in: web)
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.update(url, isActive: isActive, in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop(web)
    }

    final class Coordinator {
        private var loadedURL: URL?
        private var wasActive = false

        func update(_ url: URL, isActive: Bool, in web: WKWebView) {
            let changed = loadedURL != url
            let becameActive = isActive && !wasActive
            let becameInactive = !isActive && wasActive
            wasActive = isActive

            if isActive && (changed || becameActive) {
                load(url, in: web)
            } else if becameInactive {
                stop(web)
            }
        }

        func load(_ url: URL, in web: WKWebView) {
            loadedURL = url
            wasActive = true
            web.stopLoading()

            let style = "width:100%;height:100%;object-fit:contain"
            let sourceValue = url.isFileURL ? url.lastPathComponent : url.absoluteString
            let src = sourceValue
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let tag = "<img src=\"\(src)\" style=\"\(style)\">"
            let html = """
            <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            </head><body style="margin:0;background:#000;height:100vh">\(tag)</body></html>
            """
            let baseURL = url.isFileURL
                ? url.deletingLastPathComponent()
                : (API.shared.referer(for: url).flatMap { URL(string: $0) } ?? API.shared.baseURL)
            web.loadHTMLString(html, baseURL: baseURL)
        }

        func stop(_ web: WKWebView) {
            web.stopLoading()
            web.loadHTMLString("<html><body style='margin:0;background:#000'></body></html>", baseURL: nil)
            wasActive = false
            loadedURL = nil
        }
    }
}