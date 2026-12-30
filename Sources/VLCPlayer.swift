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
    private var lastPersistedSecond = -1
    private var didRestorePosition = false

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
        lastPersistedSecond = -1
        didRestorePosition = false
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
        persistPlaybackPosition(force: true)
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

    func seek(by seconds: Double) {
        guard activeURL != nil, player.media != nil, player.isSeekable, durationSeconds > 0 else { return }
        seek(to: position + seconds / durationSeconds)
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
                self.isPlaying = source.isPlaying
                self.isBuffering = !source.isPlaying
                self.canSeek = source.isSeekable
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
                self.persistPlaybackPosition(force: true)
            case .ended:
                // Не зацикливаем ролик самопроизвольно: окончание — реальное окончание.
                self.isBuffering = false
                self.isPlaying = false
                self.position = 1
                self.persistPlaybackPosition(force: true)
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
        restorePlaybackPositionIfNeeded()
        let fraction = Double(player.position)
        let current = player.time.stringValue
        let total = player.media?.length.stringValue ?? "0:00"
        if fraction.isFinite { position = min(1, max(0, fraction)) }
        canSeek = player.isSeekable && durationSeconds > 0
        let text = "\(current) / \(total)"
        if timeText != text { timeText = text }

        if player.isPlaying {
            isPlaying = true
            isBuffering = false
        } else {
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
        persistPlaybackPosition()
    }

    private func restorePlaybackPositionIfNeeded() {
        guard !didRestorePosition,
              let url = activeURL,
              durationSeconds > 0 else { return }
        guard let resume = PlaybackMemory.position(for: url) else {
            didRestorePosition = true
            return
        }
        guard durationSeconds > resume + 5 else {
            didRestorePosition = true
            return
        }
        guard player.isSeekable else { return }
        didRestorePosition = true
        player.position = Float(resume / durationSeconds)
        lastPersistedSecond = Int(resume)
    }

    private func persistPlaybackPosition(force: Bool = false) {
        guard let url = activeURL else { return }
        let duration = durationSeconds
        let fraction = Double(player.position)
        guard duration.isFinite, duration > 0, fraction.isFinite else { return }
        let seconds = min(duration, max(0, fraction * duration))
        let wholeSecond = Int(seconds)
        guard force || abs(wholeSecond - lastPersistedSecond) >= 5 else { return }
        PlaybackMemory.save(seconds: seconds, duration: duration, for: url)
        lastPersistedSecond = wholeSecond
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
    var onZoomChanged: (Bool) -> Void = { _ in }
    @StateObject private var vc = VLCController()
    @State private var controlsVisible = true
    @State private var controlsHideTask: Task<Void, Never>?
    @State private var seekFeedback: Double?
    @State private var seekFeedbackTask: Task<Void, Never>?

    private func seekBy(_ seconds: Double) {
        guard !isAudio, vc.canSeek else { return }
        vc.seek(by: seconds)
        seekFeedback = seconds
        revealControls()
        seekFeedbackTask?.cancel()
        seekFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { seekFeedback = nil }
        }
    }

    private func revealControls() {
        controlsHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true }
        guard !isAudio && vc.isPlaying else { return }
        controlsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) { controlsVisible = false }
        }
    }

    private func toggleControls() {
        if controlsVisible {
            controlsHideTask?.cancel()
            withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = false }
        } else {
            revealControls()
        }
    }

    private var playbackSurface: some View {
        Group {
            if isAudio {
                VLCSurface(controller: vc)
            } else {
                ZoomableVideoContainer(
                    isActive: isActive,
                    onZoomChanged: onZoomChanged,
                    onDoubleTap: { point, size in
                        seekBy(point.x < size.width / 2 ? -10 : 10)
                    }
                ) {
                    VLCSurface(controller: vc)
                }
            }
        }
        .onTapGesture { toggleControls() }
    }

    private var bufferingOverlay: some View {
        Group {
            if vc.isBuffering && !vc.isPlaying && isActive && !vc.failed {
                MediaLoadingPlaceholder(title: "Буферизация видео")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private var failureOverlay: some View {
        Group {
            if vc.failed {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("Не удалось воспроизвести видео")
                        .font(.subheadline.weight(.semibold))
                    Text("Проверьте соединение или попробуйте открыть файл позже. Некоторые форматы и источники могут быть недоступны.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                    Button("Повторить") { vc.retry(url, speed: speed) }
                        .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
                .padding(18)
                .frame(maxWidth: 340)
                .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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
            if !vc.failed && (isAudio || controlsVisible || !vc.isPlaying) {
                controls
                    .transition(.opacity)
            }
            if !isAudio, let seekFeedback {
                VideoSeekFeedbackOverlay(seconds: seekFeedback)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: seekFeedback)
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
        .onChange(of: vc.isPlaying) { playing in
            if playing { revealControls() }
            else {
                controlsHideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true }
            }
        }
        .onDisappear {
            controlsHideTask?.cancel()
            seekFeedbackTask?.cancel()
            vc.releaseMedia()
        }
    }
}

// MARK: - AVPlayer для стандартных контейнеров
