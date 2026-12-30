import SwiftUI
import AVFoundation
import UIKit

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
    private var lastPersistedSecond = -1
    private var isRestoringPosition = false
    private var preserveSavedPositionUntilProgress = false
    private var lastObservedPlaybackTime: Double?
    private var lastPlaybackAdvanceAt: Date?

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
        lastPersistedSecond = -1
        isRestoringPosition = false
        preserveSavedPositionUntilProgress = false
        lastObservedPlaybackTime = nil
        lastPlaybackAdvanceAt = nil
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
                    let resume = PlaybackMemory.position(for: url)
                    let duration = item.duration.seconds
                    if let resume, duration.isFinite, duration > resume + 5 {
                        // Пока seek не завершился, не перезаписываем сохранённую позицию
                        // нулём при быстром закрытии просмотрщика или смене страницы.
                        self.isRestoringPosition = true
                        self.player.seek(
                            to: CMTime(seconds: resume, preferredTimescale: 600),
                            toleranceBefore: .zero,
                            toleranceAfter: .zero
                        ) { [weak self] finished in
                            DispatchQueue.main.async {
                                guard let self,
                                      self.generation == session,
                                      self.activeURL == url,
                                      self.player.currentItem === item else { return }
                                self.isRestoringPosition = false
                                if finished {
                                    self.lastPersistedSecond = Int(resume)
                                    self.preserveSavedPositionUntilProgress = false
                                } else {
                                    self.lastPersistedSecond = 0
                                    self.preserveSavedPositionUntilProgress = true
                                }
                                self.player.playImmediately(atRate: Float(self.speed))
                                self.refreshTime()
                            }
                        }
                    } else {
                        // У потокового файла длительность может стать известна позже.
                        // Не стираем старую позицию, пока воспроизведение не продвинулось.
                        if resume != nil && (!duration.isFinite || duration <= 0) {
                            self.preserveSavedPositionUntilProgress = true
                        }
                        self.player.playImmediately(atRate: Float(self.speed))
                    }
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
                self.updatePlaybackState()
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
            self.persistPlaybackPosition(force: true)
            self.refreshTime()
        }
    }

    func release() {
        persistPlaybackPosition(force: true)
        generation &+= 1
        activeURL = nil
        isRestoringPosition = false
        preserveSavedPositionUntilProgress = false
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
        lastObservedPlaybackTime = nil
        lastPlaybackAdvanceAt = nil
        failed = false
    }

    func retry(_ url: URL, muted: Bool, speed: Double) {
        release()
        activate(url, muted: muted, speed: speed)
    }

    func toggle() {
        guard isReady else { return }
        if player.rate > 0 {
            player.pause()
            persistPlaybackPosition(force: true)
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

    func seek(by seconds: Double) {
        guard isReady,
              let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return }
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let target = min(duration, max(0, current + seconds))
        let session = generation
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                self.refreshTime()
            }
        }
        progress = target / duration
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
        updatePlaybackState()
        persistPlaybackPosition()
    }

    private func updatePlaybackState() {
        let current = player.currentTime().seconds
        if current.isFinite, current >= 0 {
            if let previous = lastObservedPlaybackTime {
                if current > previous + 0.02 {
                    lastPlaybackAdvanceAt = Date()
                } else if current + 0.15 < previous {
                    lastPlaybackAdvanceAt = nil
                }
            }
            lastObservedPlaybackTime = current
        }

        let recentlyAdvancing = lastPlaybackAdvanceAt.map {
            Date().timeIntervalSince($0) < 0.9
        } ?? false

        switch player.timeControlStatus {
        case .playing:
            isPlaying = true
            isBuffering = false
        case .waitingToPlayAtSpecifiedRate:
            isPlaying = recentlyAdvancing
            isBuffering = !recentlyAdvancing
        case .paused:
            isPlaying = false
            isBuffering = false
        @unknown default:
            isPlaying = recentlyAdvancing
            isBuffering = false
        }
    }

    private func persistPlaybackPosition(force: Bool = false) {
        guard !isRestoringPosition,
              let url = activeURL,
              let item = player.currentItem else { return }
        let seconds = player.currentTime().seconds
        let duration = item.duration.seconds
        guard seconds.isFinite, duration.isFinite, duration > 0 else { return }
        if preserveSavedPositionUntilProgress {
            guard seconds > 5 else { return }
            preserveSavedPositionUntilProgress = false
        }
        let wholeSecond = Int(seconds)
        guard force || abs(wholeSecond - lastPersistedSecond) >= 5 else { return }
        PlaybackMemory.save(seconds: seconds, duration: duration, for: url)
        lastPersistedSecond = wholeSecond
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

/// Масштабирование видеокадра жестом двумя пальцами с панорамированием.
struct ZoomableVideoContainer<Content: View>: View {
    let isActive: Bool
    let onZoomChanged: (Bool) -> Void
    var onDoubleTap: (CGPoint, CGSize) -> Void = { _, _ in }
    @ViewBuilder let content: Content
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            content
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .contentShape(Rectangle())
                .highPriorityGesture(
                    SpatialTapGesture(count: 2)
                        .onEnded { value in
                            guard isActive else { return }
                            onDoubleTap(value.location, geometry.size)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(4, max(1, lastScale * value))
                            clampOffset(in: geometry.size)
                            onZoomChanged(scale > 1.05)
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1.05 { resetZoom() }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard scale > 1.05 else { return }
                            offset = clamped(
                                CGSize(width: lastOffset.width + value.translation.width,
                                       height: lastOffset.height + value.translation.height),
                                in: geometry.size
                            )
                        }
                        .onEnded { _ in lastOffset = offset }
                )
                .onChange(of: isActive) { active in
                    if !active { resetZoom() }
                }
        }
        .background(Color.black)
    }

    private func clamped(_ value: CGSize, in size: CGSize) -> CGSize {
        let maxX = size.width * (scale - 1) / 2
        let maxY = size.height * (scale - 1) / 2
        return CGSize(width: min(maxX, max(-maxX, value.width)),
                      height: min(maxY, max(-maxY, value.height)))
    }

    private func clampOffset(in size: CGSize) {
        offset = clamped(offset, in: size)
        lastOffset = offset
    }

    private func resetZoom() {
        withAnimation(.easeOut(duration: 0.18)) {
            scale = 1
            lastScale = 1
            offset = .zero
            lastOffset = .zero
        }
        onZoomChanged(false)
    }
}

private struct NativeVideoPage: View {
    let url: URL
    let isActive: Bool
    let muted: Bool
    let speed: Double
    let muteOnStart: Bool
    var onZoomChanged: (Bool) -> Void = { _ in }
    var onTryVLC: () -> Void = {}

    @StateObject private var controller = NativePlaybackController()
    @State private var controlsVisible = true
    @State private var controlsHideTask: Task<Void, Never>?
    @State private var seekFeedback: Double?
    @State private var seekFeedbackTask: Task<Void, Never>?

    private func seekBy(_ seconds: Double) {
        guard controller.isReady else { return }
        controller.seek(by: seconds)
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
        guard controller.isPlaying else { return }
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
            ZoomableVideoContainer(
                isActive: isActive,
                onZoomChanged: onZoomChanged,
                onDoubleTap: { point, size in
                    seekBy(point.x < size.width / 2 ? -10 : 10)
                }
            ) {
                AVPlayerSurface(player: controller.player)
            }

            if !controller.isPlaying && (!controller.isReady || controller.isBuffering) && !controller.failed && isActive {
                MediaLoadingPlaceholder(title: controller.isReady ? "Буферизация видео" : "Подключаемся к видео")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if controller.failed {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash").font(.title2)
                    Text("Не удалось воспроизвести видео").font(.footnote.weight(.medium))
                    Text("Проверьте соединение или попробуйте другой плеер.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("Повторить") {
                            controller.retry(url, muted: muted || muteOnStart, speed: speed)
                        }
                        .buttonStyle(.bordered)
                        Button("Попробовать VLC", action: onTryVLC)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .foregroundStyle(.white)
                .padding(18)
                .frame(maxWidth: 340)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            if !controller.failed && (controlsVisible || !controller.isPlaying) {
                controls
                    .transition(.opacity)
            }
            if let seekFeedback {
                VideoSeekFeedbackOverlay(seconds: seekFeedback)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: seekFeedback)
        .background(Color.black)
        .contentShape(Rectangle())
        .onTapGesture { toggleControls() }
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
        .onChange(of: controller.isPlaying) { playing in
            if playing { revealControls() }
            else {
                controlsHideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true }
            }
        }
        .onDisappear {
            controlsHideTask?.cancel()
            seekFeedbackTask?.cancel()
            controller.release()
        }
    }
}

/// Ненавязчивая индикация перемотки при двойном касании левой/правой половины видео.
struct VideoSeekFeedbackOverlay: View {
    let seconds: Double

    private var isForward: Bool { seconds > 0 }

    var body: some View {
        HStack {
            if isForward {
                Spacer()
                badge
            } else {
                badge
                Spacer()
            }
        }
        .padding(.horizontal, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private var badge: some View {
        VStack(spacing: 5) {
            Image(systemName: isForward ? "goforward.10" : "gobackward.10")
                .font(.system(size: 34, weight: .semibold))
            Text(isForward ? "+10 сек" : "−10 сек")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.62), in: Capsule())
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
    var onZoomChanged: (Bool) -> Void = { _ in }

    private var requiresVLC: Bool {
        ["webm", "mkv", "avi", "flv", "wmv", "ogv", "ts", "mts", "m2ts", "vob"]
            .contains(url.pathExtension.lowercased())
    }

    @State private var forceVLC = false

    @ViewBuilder
    var body: some View {
        if requiresVLC || forceVLC {
            VLCPage(url: url, isActive: isActive, muted: muted, speed: speed, muteOnStart: muteOnStart, onZoomChanged: onZoomChanged)
        } else {
            NativeVideoPage(
                url: url,
                isActive: isActive,
                muted: muted,
                speed: speed,
                muteOnStart: muteOnStart,
                onZoomChanged: onZoomChanged,
                onTryVLC: { forceVLC = true }
            )
        }
    }
}
