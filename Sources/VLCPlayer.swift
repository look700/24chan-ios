import SwiftUI
import MobileVLCKit

/// Единый VLC-движок для видео и аудио. Контроллер принадлежит странице галереи,
/// а медиа загружается только пока эта страница активна.
final class VLCController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let player = VLCMediaPlayer()
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var canSeek = false
    @Published private(set) var timeText = "0:00 / 0:00"
    @Published private(set) var failed = false

    var muted = false {
        didSet { applyMute() }
    }

    private var activeURL: URL?
    private var memoryURL: URL?
    private var pendingResumeSeconds: Double?
    private var playbackSpeed: Float = 1
    private weak var drawableView: UIView?
    private let timeUpdateLock = NSLock()
    private var lastTimeUpdate: UInt64 = 0

    private var durationSeconds: Double {
        guard let value = player.media?.length.value as NSNumber? else { return 0 }
        let seconds = value.doubleValue / 1000
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    override init() {
        super.init()
        player.delegate = self
    }

    // MARK: Surface lifecycle

    func attach(_ view: UIView) {
        view.backgroundColor = .black
        if drawableView !== view {
            drawableView = view
        }
        if (player.drawable as? UIView) !== view {
            player.drawable = view
        }
    }

    func detach(_ view: UIView) {
        guard drawableView === view else { return }
        if (player.drawable as? UIView) === view { player.drawable = nil }
        drawableView = nil
    }

    // MARK: Playback lifecycle

    func activate(_ url: URL, memoryURL: URL, speed: Double = 1) {
        playbackSpeed = Float(min(2, max(0.5, speed)))

        if activeURL == url, player.media != nil {
            // Повторный onAppear во время opening/buffering не должен запускать
            // второй play() и сбрасывать сетевой input.
            if player.state == .paused {
                player.play()
                applyRate()
            }
            applyMute()
            return
        }

        releaseMedia(savePosition: true)
        player.delegate = self
        if let drawableView { player.drawable = drawableView }
        timeUpdateLock.lock()
        lastTimeUpdate = 0
        timeUpdateLock.unlock()

        let media = VLCMedia(url: url)
        // Небольшой сетевой буфер сглаживает колебания CDN, не добавляя
        // чрезмерную задержку при старте и перемотке.
        media.addOption(":network-caching=1500")
        media.addOption(":file-caching=300")
        media.addOption(":no-video-title-show")
        media.addOption(":http-user-agent=\(API.shared.mediaUserAgent)")
        if let referer = API.shared.referer(for: url) {
            media.addOption(":http-referrer=\(referer)")
        }
        if !url.isFileURL {
            media.addOption(":http-reconnect")
        }

        activeURL = url
        self.memoryURL = memoryURL
        pendingResumeSeconds = PlaybackMemory.position(for: memoryURL)
        failed = false
        isBuffering = true
        isPlaying = false
        position = 0
        timeText = "0:00 / 0:00"

        player.media = media
        player.play()
    }

    func releaseMedia(savePosition: Bool = true) {
        if savePosition, let key = memoryURL {
            remember(key)
        }
        guard activeURL != nil || player.media != nil else { return }

        // Сразу делаем сессию неактивной: отложенные события VLC больше
        // не смогут обновлять интерфейс страницы, которая уже ушла.
        activeURL = nil
        memoryURL = nil
        pendingResumeSeconds = nil
        player.stop()
        player.media = nil

        position = 0
        isPlaying = false
        isBuffering = false
        canSeek = false
        timeText = "0:00 / 0:00"
    }

    private func remember(_ url: URL) {
        let length = durationSeconds
        let seconds = Double(player.position) * length
        guard length > 0, seconds.isFinite else { return }
        PlaybackMemory.save(seconds: seconds, duration: length, for: url)
    }

    // MARK: Controls

    func toggle() {
        guard activeURL != nil, player.media != nil else { return }
        if player.isPlaying {
            player.pause()
        } else {
            if player.state == .ended { player.position = 0 }
            player.play()
            applyRate()
        }
    }

    func retry(_ url: URL, memoryURL: URL, speed: Double) {
        releaseMedia(savePosition: false)
        activate(url, memoryURL: memoryURL, speed: speed)
    }

    func setSpeed(_ speed: Double) {
        playbackSpeed = Float(min(2, max(0.5, speed)))
        if player.isPlaying { applyRate() }
    }

    func seek(to rawPosition: Double) {
        guard activeURL != nil, player.media != nil, player.isSeekable, durationSeconds > 0 else { return }
        let value = min(1, max(0, rawPosition))
        player.position = Float(value)
        position = value
    }

    private func applyMute() {
        player.audio?.volume = muted ? 0 : 100
    }

    private func applyRate() {
        player.rate = playbackSpeed
    }

    private func applyPendingResume(to source: VLCMediaPlayer) {
        guard source === player,
              source.state == .playing,
              let seconds = pendingResumeSeconds else { return }
        let length = durationSeconds
        guard length > 0 else { return }
        pendingResumeSeconds = nil
        source.position = Float(min(0.98, max(0, seconds / length)))
    }

    // MARK: VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ notification: Notification) {
        guard let source = notification.object as? VLCMediaPlayer else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.player, self.activeURL != nil else { return }

            switch source.state {
            case .esAdded:
                self.isBuffering = true
                self.isPlaying = false
                self.canSeek = false
            case .opening, .buffering:
                self.isBuffering = true
                self.isPlaying = false
                self.canSeek = false
            case .playing:
                self.isBuffering = false
                self.isPlaying = true
                self.canSeek = source.isSeekable
                self.applyMute()
                self.applyRate()
                self.applyPendingResume(to: source)
            case .paused:
                self.isBuffering = false
                self.isPlaying = false
                self.canSeek = source.isSeekable
            case .ended:
                // Не зацикливаем ролик самопроизвольно: окончание — реальное окончание.
                self.isBuffering = false
                self.isPlaying = false
                self.position = 1
            case .error:
                self.isBuffering = false
                self.isPlaying = false
                self.canSeek = false
                self.failed = true
            case .stopped:
                self.isBuffering = false
                self.isPlaying = false
                self.canSeek = false
            @unknown default:
                self.isBuffering = false
            }
        }
    }

    func mediaPlayerTimeChanged(_ notification: Notification) {
        guard let source = notification.object as? VLCMediaPlayer else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        timeUpdateLock.lock()
        let shouldPublish = now &- lastTimeUpdate >= 200_000_000
        if shouldPublish { lastTimeUpdate = now }
        timeUpdateLock.unlock()
        guard shouldPublish else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.player, self.activeURL != nil else { return }
            self.applyPendingResume(to: source)

            let fraction = Double(source.position)
            let current = source.time.stringValue
            let total = source.media?.length.stringValue ?? "0:00"
            guard fraction.isFinite else { return }
            let bounded = min(1, max(0, fraction))
            self.canSeek = source.isSeekable
            if abs(self.position - bounded) > 0.001 { self.position = bounded }
            let text = "\(current) / \(total)"
            if self.timeText != text { self.timeText = text }
            if source.state == .playing {
                self.isPlaying = true
                self.isBuffering = false
            }
        }
    }
}

/// Drawable всегда перепривязывается в updateUIView. SwiftUI может пересоздать
/// UIViewRepresentable при перелистывании, и старый drawable иначе остаётся отсоединённым.
struct VLCSurface: UIViewRepresentable {
    let controller: VLCController

    final class Coordinator {
        let controller: VLCController
        init(controller: VLCController) { self.controller = controller }
    }

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.controller.attach(uiView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.controller.detach(uiView)
    }
}

/// Одна страница для всех поддерживаемых VLC аудио- и видеоформатов.
struct VLCPage: View {
    let url: URL
    let isActive: Bool
    var muted: Bool = false
    var speed: Double = 1
    var isAudio: Bool = false
    let memoryURL: URL

    @StateObject private var vc = VLCController()

    private var playbackSurface: some View {
        VLCSurface(controller: vc)
            .onTapGesture { vc.toggle() }
    }

    private var bufferingOverlay: some View {
        Group {
            if vc.isBuffering && isActive && !vc.failed {
                ProgressView().tint(.white).scaleEffect(1.15).allowsHitTesting(false)
            }
        }
    }

    private var failureOverlay: some View {
        Group {
            if vc.failed {
                VStack(spacing: 10) {
                    Text("Не удалось воспроизвести файл. Проверьте соединение или скачайте его.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    Button("Повторить") { vc.retry(url, memoryURL: memoryURL, speed: speed) }
                        .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
                .padding(14)
                .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 110)
                .padding(.horizontal)
            }
        }
    }

    private var controls: some View {
        PlaybackControlBar(
            progress: Binding(get: { vc.position }, set: { vc.seek(to: $0) }),
            timeText: vc.timeText,
            isPlaying: vc.isPlaying,
            isSeekEnabled: vc.canSeek,
            onToggle: { vc.toggle() },
            onSeek: { vc.seek(to: $0) }
        )
        .opacity(vc.failed ? 0.45 : 1)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            playbackSurface
            if isAudio {
                Image(systemName: "music.note")
                    .font(.system(size: 76, weight: .light))
                    .foregroundStyle(.white.opacity(0.18))
                    .allowsHitTesting(false)
            }
            bufferingOverlay
            failureOverlay
            controls
        }
        .background(Color.black)
        .onAppear {
            vc.muted = muted
            if isActive { vc.activate(url, memoryURL: memoryURL, speed: speed) }
        }
        .onChange(of: isActive) { active in
            if active { vc.activate(url, memoryURL: memoryURL, speed: speed) }
            else { vc.releaseMedia() }
        }
        .onChange(of: url) { newURL in
            if isActive { vc.activate(newURL, memoryURL: newURL, speed: speed) }
            else { vc.releaseMedia() }
        }
        .onChange(of: muted) { value in vc.muted = value }
        .onChange(of: speed) { value in if isActive { vc.setSpeed(value) } }
        .onDisappear { vc.releaseMedia() }
    }
}

struct VideoPage: View {
    let url: URL
    var isActive: Bool
    var muted: Bool = false

    var body: some View {
        VLCPage(url: url, isActive: isActive, muted: muted, memoryURL: url)
    }
}}
