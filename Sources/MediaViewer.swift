import SwiftUI
import AVKit
import AVFoundation
import WebKit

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
    static func load(_ url: URL) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = ImageCache.image(for: url) { return cached }

        let key = url.absoluteString
        let disk = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if let archived = DiskCache.read("archiveMedia", key: key),
               let image = ImageCache.decode(archived) {
                return image
            }
            guard let data = DiskCache.read("img", key: key) else { return nil }
            return ImageCache.decode(data)
        }.value
        guard !Task.isCancelled else { return nil }
        if let disk {
            ImageCache.store(disk, for: url)
            return disk
        }

        do {
            let data = try await API.shared.data(url)
            guard !Task.isCancelled else { return nil }
            // UIImage(data:) декодирует bitmap синхронно. Не выполняем это
            // на MainActor: большие оригиналы иначе тормозят прокрутку галереи.
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageCache.decode(data)
            }.value
            guard !Task.isCancelled, let image = decoded else { return nil }
            ImageCache.store(image, for: url)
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
    @State private var dragIsVertical: Bool?
    @State private var zoomed = false
    @AppStorage("playerMuted") private var muted = false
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

    /// Не создаём сотни WKWebView/AVPlayer/UIScrollView одновременно.
    /// Для перелистывания достаточно текущего файла и двух соседних.
    private var pageIndices: Range<Int> {
        guard !state.files.isEmpty else { return 0..<0 }
        return max(0, index - 1)..<min(state.files.count, index + 2)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backgroundOpacity).ignoresSafeArea()

            // Панель сверху отдельной полосой, чтобы не перекрывать значки системного плеера
            VStack(spacing: 0) {
                topBar
                    .opacity(max(0, 1 - Double(dragOffset) / 150))

                TabView(selection: Binding(
                    get: { current?.id ?? "" },
                    set: { selectedID in
                        if let next = state.files.firstIndex(where: { $0.id == selectedID }) {
                            index = next
                        }
                    }
                )) {
                    ForEach(pageIndices, id: \.self) { i in
                        page(for: state.files[i], active: i == index)
                            .id(state.files[i].id)
                            .tag(state.files[i].id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .clipped()
                .offset(y: dragOffset)
                .scaleEffect(1 - min(dragOffset / 1500, 0.15))
            }
            .opacity(closing ? 0 : 1)
        }
        .preferredColorScheme(.dark)
        .onChange(of: index) { _ in zoomed = false }
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard !zoomed else { return }
                    let t = value.translation
                    if dragIsVertical == nil {
                        dragIsVertical = abs(t.height) > abs(t.width)
                    }
                    guard dragIsVertical == true else { return }
                    dragOffset = max(0, t.height)
                }
                .onEnded { value in
                    defer { dragIsVertical = nil }
                    guard dragIsVertical == true, !zoomed else {
                        dragOffset = 0
                        return
                    }
                    if dragOffset > 120 || (dragOffset > 40 && value.predictedEndTranslation.height > 300) {
                        withAnimation(.easeOut(duration: 0.2)) { closing = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onClose(false) }
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragOffset = 0
                        }
                    }
                }
        )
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
                Button { muted.toggle() } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.title3)
                }
                .padding(.trailing, 6)
            }
            if current?.kind == .video {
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
                    if let f = current, f.kind == .image || f.kind == .video || f.kind == .gif {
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
    private func page(for f: MediaFile, active: Bool) -> some View {
        if let remoteURL = API.shared.url(f.path) {
            let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            switch f.kind {
            case .image:
                ZoomableImage(url: url, isActive: active, isZoomed: $zoomed)
                    .accessibilityLabel("Изображение")
                    .accessibilityHint("Дважды коснитесь для увеличения. Увеличенное изображение можно перемещать.")
            case .gif:
                WebMediaView(url: url, isVideo: false, isActive: active)
                    .id(privacyMode)
            case .video:
                VideoPage(url: url, isActive: active, muted: muted, speed: playbackSpeed)
            case .vlc:
                VLCPage(url: url, isActive: active, muted: muted)
            case .audio:
                ZStack {
                    Image(systemName: "music.note")
                        .font(.system(size: 80))
                        .foregroundStyle(.white.opacity(0.4))
                    VideoPage(url: url, isActive: active, muted: muted)
                }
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

// MARK: - Унифицированный видеоплеер (AVPlayer / VLC)

/// Одинаковая панель управления для системного и VLC-декодера.
struct PlaybackControlBar: View {
    @Binding var progress: Double
    let timeText: String
    let isPlaying: Bool
    let onToggle: () -> Void
    let onSeek: (Double) -> Void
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
            .disabled(timeText == "0:00 / 0:00")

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

/// AVPlayerLayer без системного VideoPlayer overlay: никаких плавающих seek-иконок.
private final class AVPlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var player: AVPlayer? {
        get { videoLayer.player }
        set {
            videoLayer.player = newValue
            videoLayer.videoGravity = .resizeAspect
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct AVPlayerSurface: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> AVPlayerSurfaceView {
        let view = AVPlayerSurfaceView()
        view.player = player
        return view
    }

    func updateUIView(_ view: AVPlayerSurfaceView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

struct VideoPage: View {
    let url: URL
    let isActive: Bool
    var muted: Bool = false
    var speed: Double = 1.0

    @State private var player: AVPlayer?
    @State private var playerURL: URL?
    @State private var progress = 0.0
    @State private var duration = 0.0
    @State private var isPlaying = false
    @State private var timeObserver: Any?

    private var timeText: String {
        "\(Self.timeString(progress * duration)) / \(Self.timeString(duration))"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AVPlayerSurface(player: player)
                .background(Color.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if player == nil && isActive {
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            PlaybackControlBar(
                progress: $progress,
                timeText: timeText,
                isPlaying: isPlaying,
                onToggle: togglePlayback,
                onSeek: seek(to:)
            )
            .opacity(player == nil ? 0.65 : 1)
        }
        .background(Color.black)
        .onAppear { if isActive { startPlayback() } }
        .onChange(of: isActive) { active in
            if active { startPlayback() } else { releasePlayback() }
        }
        .onChange(of: url) { _ in
            releasePlayback()
            if isActive { startPlayback() }
        }
        .onChange(of: muted) { value in player?.isMuted = value }
        .onChange(of: speed) { value in
            if let player, player.rate > 0 { player.rate = Float(value) }
        }
        .onDisappear { releasePlayback() }
    }

    private func startPlayback() {
        if let player, playerURL == url {
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
            return
        }
        releasePlayback()

        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        if let position = PlaybackMemory.position(for: url) {
            newPlayer.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        }
        newPlayer.isMuted = muted
        newPlayer.actionAtItemEnd = .pause
        playerURL = url
        player = newPlayer
        progress = 0
        duration = 0
        isPlaying = true

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            let current = time.seconds
            let total = item.duration.seconds
            guard current.isFinite, current >= 0 else { return }
            if total.isFinite, total > 0 {
                duration = total
                progress = min(1, max(0, current / total))
            } else {
                progress = 0
            }
            isPlaying = newPlayer.rate > 0
        }

        newPlayer.playImmediately(atRate: Float(speed))
    }

    private func togglePlayback() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
        }
    }

    private func seek(to value: Double) {
        guard let player, duration.isFinite, duration > 0 else { return }
        let target = min(1, max(0, value)) * duration
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
        )
    }

    private func releasePlayback() {
        if let playerURL, let player, let item = player.currentItem {
            let current = player.currentTime().seconds
            let total = item.duration.seconds
            if current.isFinite, total.isFinite, total > 0 {
                PlaybackMemory.save(seconds: current, duration: total, for: playerURL)
            }
        }
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playerURL = nil
        progress = 0
        duration = 0
        isPlaying = false
    }

    private static func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let value = Int(seconds.rounded(.down))
        let hours = value / 3600
        let minutes = (value % 3600) / 60
        let secs = value % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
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
        laidOutSize = .zero
        setNeedsLayout()
    }

    func resetZoom() {
        if zoomScale != 1 { setZoomScale(1, animated: false) }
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
        maximumZoomScale = max(4, imageSize.width / max(fitted.width, 1) * 2)
        centerContent()
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }

    private func centerContent() {
        let x = max((bounds.width - contentSize.width) / 2, 0)
        let y = max((bounds.height - contentSize.height) / 2, 0)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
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

// MARK: - GIF и WebM через WKWebView

struct WebMediaView: UIViewRepresentable {
    let url: URL
    let isVideo: Bool
    let isActive: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func makeConfiguration(privacyMode: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if privacyMode {
            // GIF загружается самим WebKit, поэтому используем непостоянное хранилище.
            config.websiteDataStore = .nonPersistent()
        }
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        return config
    }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: Self.makeConfiguration(privacyMode: PrivacyMode.isEnabled))
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        if isActive {
            context.coordinator.load(url, isVideo: isVideo, in: web)
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.update(url, isVideo: isVideo, isActive: isActive, in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop(web)
    }

    final class Coordinator {
        private var loadedURL: URL?
        private var loadedAsVideo: Bool?
        private var wasActive = false

        func update(_ url: URL, isVideo: Bool, isActive: Bool, in web: WKWebView) {
            let changed = loadedURL != url || loadedAsVideo != isVideo
            let becameActive = isActive && !wasActive
            let becameInactive = !isActive && wasActive
            wasActive = isActive

            if isActive && (changed || becameActive) {
                load(url, isVideo: isVideo, in: web)
            } else if becameInactive {
                stop(web)
            }
        }

        func load(_ url: URL, isVideo: Bool, in web: WKWebView) {
            loadedURL = url
            loadedAsVideo = isVideo
            wasActive = true
            web.stopLoading()

            let style = "width:100%;height:100%;object-fit:contain"
            let src = url.absoluteString
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let tag = isVideo
                ? "<video src=\"\(src)\" controls autoplay loop playsinline style=\"\(style)\"></video>"
                : "<img src=\"\(src)\" style=\"\(style)\">"
            let html = """
            <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            </head><body style="margin:0;background:#000;height:100vh">\(tag)</body></html>
            """
            web.loadHTMLString(html, baseURL: API.shared.referer(for: url).flatMap { URL(string: $0) } ?? API.shared.baseURL)
        }

        func stop(_ web: WKWebView) {
            web.stopLoading()
            web.loadHTMLString("<html><body style='margin:0;background:#000'></body></html>", baseURL: nil)
            wasActive = false
            loadedURL = nil
            loadedAsVideo = nil
        }
    }
}