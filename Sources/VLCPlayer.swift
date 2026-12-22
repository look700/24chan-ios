import SwiftUI
import MobileVLCKit
import AVFoundation

/// Единый VLC-движок для видео и аудио. Контроллер принадлежит странице галереи,
/// а медиа загружается только пока эта страница активна.
final class VLCController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    private(set) var player = VLCMediaPlayer()
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var canSeek = false
    @Published private(set) var timeText = "0:00 / 0:00"
    @Published private(set) var failed = false

    var muted = false {
        didSet {
            muteApplyGeneration &+= 1
            applyMute()
        }
    }

    private var muteApplyGeneration: UInt64 = 0
    private var activeURL: URL?
    private var playbackSpeed: Float = 1
    private weak var drawableView: UIView?
    private var progressTimer: DispatchSourceTimer?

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

    func activate(_ url: URL, speed: Double = 1) {
        playbackSpeed = Float(min(2, max(0.5, speed)))

        if activeURL == url, player.media != nil {
            if player.state == .paused {
                player.play()
                applyRate()
            }
            applyMute()
            return
        }

        releaseMedia()
        player.delegate = self
        if let drawableView { player.drawable = drawableView }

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
        muteApplyGeneration &+= 1
        failed = false
        isBuffering = true
        isPlaying = false
        canSeek = false
        position = 0
        timeText = "0:00 / 0:00"

        player.media = media
        applyMute()
        player.play()
        startProgressTimer()
    }

    func releaseMedia() {
        guard activeURL != nil || player.media != nil else {
            stopProgressTimer()
            return
        }
        // Инвалидируем сессию до stop(): поздние callback-и уже не затронут новую страницу.
        activeURL = nil
        stopProgressTimer()
        // Старый объект плеера больше не используется этой страницей.
        // Отвязываем delegate до stop(), чтобы отложенные события старой сессии
        // не могли изменить состояние уже загруженного следующего ролика.
        let previousPlayer = player
        previousPlayer.delegate = nil
        previousPlayer.stop()
        previousPlayer.media = nil
        previousPlayer.drawable = nil

        let nextPlayer = VLCMediaPlayer()
        nextPlayer.delegate = self
        if let drawableView { nextPlayer.drawable = drawableView }
        player = nextPlayer

        position = 0
        isPlaying = false
        isBuffering = false
        canSeek = false
        failed = false
        timeText = "0:00 / 0:00"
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

    func retry(_ url: URL, speed: Double) {
        releaseMedia()
        activate(url, speed: speed)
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

    /// VLC может создать аудиодорожку уже после первого события .playing.
    /// Повторяем применение громкости только для той же сессии и того же экземпляра плеера.
    private func applyMute(retry: Int = 0) {
        guard activeURL != nil else { return }
        let targetPlayer = player
        let targetURL = activeURL
        let generation = muteApplyGeneration
        guard let audio = targetPlayer.audio else {
            guard retry < 10 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                guard let self,
                      self.player === targetPlayer,
                      self.activeURL == targetURL,
                      self.muteApplyGeneration == generation else { return }
                self.applyMute(retry: retry + 1)
            }
            return
        }
        audio.volume = muted ? 0 : 100
    }

    private func applyRate() {
        player.rate = playbackSpeed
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
                self.applyMute()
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
                self.refreshProgress()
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
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.player, self.activeURL != nil else { return }
            self.refreshProgress()
        }
    }

    private func startProgressTimer() {
        stopProgressTimer()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.refreshProgress() }
        progressTimer = timer
        timer.resume()
    }

    private func stopProgressTimer() {
        progressTimer?.setEventHandler {}
        progressTimer?.cancel()
        progressTimer = nil
    }

    private func refreshProgress() {
        guard activeURL != nil, player.media != nil else { return }
        let fraction = Double(player.position)
        let current = player.time.stringValue
        let total = player.media?.length.stringValue ?? "0:00"
        if fraction.isFinite { position = min(1, max(0, fraction)) }
        canSeek = player.isSeekable && durationSeconds > 0
        let text = "\(current) / \(total)"
        if timeText != text { timeText = text }

        switch player.state {
        case .playing:
            isPlaying = true
            isBuffering = false
        case .opening, .buffering:
            isPlaying = false
            isBuffering = true
        case .paused, .ended, .stopped, .error:
            isPlaying = false
            isBuffering = false
        default:
            break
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
    var muteOnStart: Bool = false
    @StateObject private var vc = VLCController()

    private var playbackSurface: some View {
        VLCSurface(controller: vc)
            .onTapGesture { vc.toggle() }
    }

    private var bufferingOverlay: some View {
        Group {
            if vc.isBuffering && isActive && !vc.failed {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.15)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .allowsHitTesting(false)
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
                    Button("Повторить") { vc.retry(url, speed: speed) }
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
            onToggle: { vc.toggle() },
            onSeek: { vc.seek(to: $0) },
            isSeekEnabled: vc.canSeek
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
            vc.muted = muted || muteOnStart
            if isActive { vc.activate(url, speed: speed) }
        }
        .onChange(of: isActive) { active in
            if active {
                vc.muted = muted || muteOnStart
                vc.activate(url, speed: speed)
            } else {
                vc.releaseMedia()
            }
        }
        .onChange(of: url) { newURL in
            if isActive {
                vc.muted = muted || muteOnStart
                vc.activate(newURL, speed: speed)
            } else {
                vc.releaseMedia()
            }
        }
        .onChange(of: muteOnStart) { enabled in
            if isActive { vc.muted = enabled || muted }
        }
        .onChange(of: muted) { value in vc.muted = value }
        .onChange(of: speed) { value in if isActive { vc.setSpeed(value) } }
        .onDisappear { vc.releaseMedia() }
    }
}

// MARK: - AVPlayer для стандартных контейнеров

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
    let player: AVPlayer

    func makeUIView(context: Context) -> AVPlayerSurfaceView {
        let view = AVPlayerSurfaceView()
        view.player = player
        return view
    }

    func updateUIView(_ view: AVPlayerSurfaceView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleUIView(_ view: AVPlayerSurfaceView, coordinator: ()) {
        view.player = nil
    }
}

private final class NativePlaybackController: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var progress = 0.0
    @Published private(set) var timeText = "0:00 / 0:00"
    @Published private(set) var isPlaying = false
    @Published private(set) var isReady = false
    @Published private(set) var isBuffering = false
    @Published private(set) var failed = false

    private var activeURL: URL?
    private var generation: UInt64 = 0
    private var speed: Double = 1
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    func activate(_ url: URL, muted: Bool, speed: Double) {
        self.speed = min(2, max(0.5, speed))
        player.isMuted = muted

        if activeURL == url, player.currentItem != nil {
            if player.currentItem?.status == .readyToPlay && player.rate == 0 {
                player.playImmediately(atRate: Float(self.speed))
            }
            return
        }

        release()
        let session = generation
        activeURL = url
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.actionAtItemEnd = .pause

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session, self.activeURL == url, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.isReady = true
                    self.refreshTime()
                    self.player.playImmediately(atRate: Float(self.speed))
                case .failed:
                    self.failed = true
                    self.isPlaying = false
                    self.isBuffering = false
                default:
                    break
                }
            }
        }

        // AVPlayer может перейти в buffering уже после первого кадра (например,
        // при просадке сети). Одного status == readyToPlay для индикатора недостаточно.
        timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session, self.activeURL == url else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isPlaying = false
                    self.isBuffering = true
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    self.isBuffering = false
                }
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            guard let self, self.generation == session else { return }
            self.refreshTime()
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.generation == session, self.activeURL == url, self.player.currentItem === item else { return }
            self.player.pause()
            self.progress = 1
            self.isPlaying = false
            self.refreshTime()
        }
    }

    func release() {
        generation &+= 1
        activeURL = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        progress = 0
        timeText = "0:00 / 0:00"
        isPlaying = false
        isReady = false
        isBuffering = false
        failed = false
    }

    func toggle() {
        guard isReady else { return }
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else if progress >= 0.999 {
            let session = generation
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                DispatchQueue.main.async {
                    guard let self, finished, self.generation == session else { return }
                    self.player.playImmediately(atRate: Float(self.speed))
                    self.isPlaying = true
                }
            }
        } else {
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
        }
    }

    func seek(to rawProgress: Double) {
        guard isReady,
              let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return }
        let fraction = min(1, max(0, rawProgress))
        let session = generation
        player.seek(
            to: CMTime(seconds: fraction * duration, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                self.refreshTime()
            }
        }
        progress = fraction
    }

    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func setSpeed(_ value: Double) {
        speed = min(2, max(0.5, value))
        if player.rate > 0 { player.playImmediately(atRate: Float(speed)) }
    }

    private func refreshTime() {
        guard let item = player.currentItem else { return }
        let current = player.currentTime().seconds
        let duration = item.duration.seconds
        guard current.isFinite, current >= 0 else { return }

        if duration.isFinite, duration > 0 {
            progress = min(1, max(0, current / duration))
            timeText = "\(Self.timeString(current)) / \(Self.timeString(duration))"
        } else {
            timeText = "\(Self.timeString(current)) / 0:00"
        }
        isPlaying = player.timeControlStatus == .playing
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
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

private struct NativeVideoPage: View {
    let url: URL
    let isActive: Bool
    let muted: Bool
    let speed: Double
    let muteOnStart: Bool

    @StateObject private var controller = NativePlaybackController()

    private var controls: some View {
        PlaybackControlBar(
            progress: Binding(get: { controller.progress }, set: { controller.seek(to: $0) }),
            timeText: controller.timeText,
            isPlaying: controller.isPlaying,
            onToggle: { controller.toggle() },
            onSeek: { controller.seek(to: $0) },
            isSeekEnabled: controller.isReady && controller.timeText != "0:00 / 0:00"
        )
        .opacity(controller.failed ? 0.45 : 1)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AVPlayerSurface(player: controller.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)

            if (!controller.isReady || controller.isBuffering) && !controller.failed && isActive {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            if controller.failed {
                Text("Не удалось воспроизвести видео. Попробуйте открыть файл через VLC.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(16)
            }
            controls
        }
        .background(Color.black)
        .onAppear { if isActive { controller.activate(url, muted: muted || muteOnStart, speed: speed) } }
        .onChange(of: isActive) { active in
            if active { controller.activate(url, muted: muted || muteOnStart, speed: speed) }
            else { controller.release() }
        }
        .onChange(of: url) { newURL in
            if isActive { controller.activate(newURL, muted: muted || muteOnStart, speed: speed) }
            else { controller.release() }
        }
        .onChange(of: muted) { controller.setMuted($0) }
        .onChange(of: muteOnStart) { enabled in
            if isActive { controller.setMuted(enabled || muted) }
        }
        .onChange(of: speed) { controller.setSpeed($0) }
        .onDisappear { controller.release() }
    }
}

/// Сохраняет прежний API для встроенного плеера в треде.
/// WebM и контейнеры, не поддерживаемые AVPlayer, направляются в VLC.
struct VideoPage: View {
    let url: URL
    var isActive: Bool
    var muted: Bool = false
    var speed: Double = 1
    var muteOnStart: Bool = false

    private var requiresVLC: Bool {
        ["webm", "mkv", "avi", "flv", "wmv", "ogv", "ts", "mts", "m2ts", "vob"]
            .contains(url.pathExtension.lowercased())
    }

    @ViewBuilder
    var body: some View {
        if requiresVLC {
            VLCPage(url: url, isActive: isActive, muted: muted, speed: speed, muteOnStart: muteOnStart)
        } else {
            NativeVideoPage(url: url, isActive: isActive, muted: muted, speed: speed, muteOnStart: muteOnStart)
        }
    }
}
