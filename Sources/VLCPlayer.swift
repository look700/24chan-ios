import SwiftUI
import MobileVLCKit

/// Управляет плеером VLC для файлов, которые не умеет играть система (webm, mkv, ogg и т. п.).
final class VLCController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let player = VLCMediaPlayer()

    @Published var position: Double = 0
    @Published var isPlaying = false
    @Published var timeText = "0:00 / 0:00"
    @Published var failed = false

    var muted = false {
        didSet { applyMute() }
    }
    var resumeSeconds: Double?
    private var loadedURL: URL?

    private var lengthSeconds: Double {
        let ms = (player.media?.length.value as NSNumber?)?.intValue ?? 0
        return Double(ms) / 1000
    }

    private func applyMute() {
        player.audio?.volume = muted ? 0 : 100
    }

    /// Запоминает место остановки для длинных видео.
    func remember(_ url: URL) {
        let length = lengthSeconds
        guard length > 0 else { return }
        PlaybackMemory.save(seconds: Double(player.position) * length, duration: length, for: loadedURL ?? url)
    }

    override init() {
        super.init()
        player.delegate = self
    }

    static func refererOption(for url: URL) -> String? {
        API.shared.referer(for: url).map { ":http-referrer=\($0)" }
    }

    func load(_ url: URL) {
        failed = false
        let media = VLCMedia(url: url)
        if let option = Self.refererOption(for: url) {
            media.addOption(option)
        }
        player.media = media
        loadedURL = url
    }

    /// Создаём VLCMedia только для активной страницы галереи.
    /// При переиспользовании страницы обязательно заменяем медиа, если URL изменился.
    func activate(_ url: URL) {
        if loadedURL != url {
            if let loadedURL { remember(loadedURL) }
            releaseMedia()
            load(url)
            resumeSeconds = PlaybackMemory.position(for: url)
        }
        play()
    }

    func play() {
        if !player.isPlaying { player.play() }
    }

    func pause() {
        if player.isPlaying { player.pause() }
    }

    func toggle() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func stop() {
        player.stop()
    }

    /// Освобождает декодер и сетевые буферы после закрытия страницы.
    /// Drawable оставляем привязанным: SwiftUI может повторно использовать UIView.
    func releaseMedia() {
        player.stop()
        player.media = nil
        loadedURL = nil
        resumeSeconds = nil
        position = 0
        isPlaying = false
        timeText = "0:00 / 0:00"
    }

    // MARK: VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPlaying = self.player.isPlaying
            switch self.player.state {
            case .playing:
                self.applyMute()
                if let s = self.resumeSeconds {
                    let length = self.lengthSeconds
                    if length > 0 { self.player.position = Float(s / length) }
                    self.resumeSeconds = nil
                }
            case .ended:
                // Не запускаем заново уже освобождённый плеер после запоздалого callback.
                if self.player.media != nil {
                    self.player.stop()
                    self.player.play()
                }
            case .error:
                self.failed = true
            default:
                break
            }
        }
    }

    private let timeUpdateLock = NSLock()
    private var lastTimeUpdate: UInt64 = 0

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        // VLC может присылать несколько обновлений в секунду. Не ставим
        // каждое из них в очередь главного потока: это вызывало лишние
        // перерисовки всей панели управления и галереи.
        let now = DispatchTime.now().uptimeNanoseconds
        timeUpdateLock.lock()
        let shouldPublish = now &- lastTimeUpdate >= 250_000_000
        if shouldPublish { lastTimeUpdate = now }
        timeUpdateLock.unlock()
        guard shouldPublish else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.player.media != nil else { return }
            let position = Double(self.player.position)
            let current = self.player.time.stringValue ?? "0:00"
            let total = self.player.media?.length.stringValue ?? "0:00"
            let timeText = "\(current) / \(total)"
            if abs(self.position - position) > 0.002 { self.position = position }
            if self.timeText != timeText { self.timeText = timeText }
        }
    }
}

struct VLCSurface: UIViewRepresentable {
    let controller: VLCController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        controller.player.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Страница просмотрщика с плеером VLC и простыми кнопками управления.
struct VLCPage: View {
    let url: URL
    let isActive: Bool
    var muted: Bool = false
    @StateObject private var vc = VLCController()

    var body: some View {
        ZStack(alignment: .bottom) {
            VLCSurface(controller: vc)
                .onTapGesture { vc.toggle() }

            if vc.failed {
                Text("Не удалось воспроизвести файл. Скачайте его через меню сверху справа.")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 110)
                    .padding(.horizontal)
            }

            controls
        }
        .onAppear {
            vc.muted = muted
            if isActive { vc.activate(url) }
        }
        .onChange(of: isActive) { active in
            if active {
                vc.activate(url)
            } else {
                vc.remember(url)
                vc.releaseMedia()
            }
        }
        .onChange(of: url) { newURL in
            if isActive {
                vc.activate(newURL)
            } else {
                vc.remember(newURL)
                vc.releaseMedia()
            }
        }
        .onChange(of: muted) { value in vc.muted = value }
        .onDisappear {
            vc.remember(url)
            vc.releaseMedia()
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { vc.toggle() } label: {
                Image(systemName: vc.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 28)
            }
            Slider(
                value: Binding(
                    get: { vc.position },
                    set: { newValue in
                        vc.player.position = Float(newValue)
                        vc.position = newValue
                    }
                ),
                in: 0...1
            )
            Text(vc.timeText)
                .font(.caption.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .padding(.bottom, 34)
    }
}
