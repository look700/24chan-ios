import SwiftUI
import ImageIO

// MARK: - Загрузка картинок с кэшем

enum ImageCache {
    static let memoryLimit = 96 * 1024 * 1024

    static let shared: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 400
        c.totalCostLimit = memoryLimit
        return c
    }()

    /// Оценка декодированного bitmap в памяти, а не сжатого JPEG/PNG на диске.
    static func memoryCost(width: Int, height: Int) -> Int {
        guard width > 0, height > 0 else { return 1 }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow else { return Int.max }
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        return byteOverflow ? Int.max : max(1, bytes)
    }

    /// Декодирует изображение в ограниченном разрешении, чтобы огромные исходники
    /// не занимали десятки мегабайт и не блокировали главный поток при первом показе.
    static func decode(_ data: Data, maxPixelSize: Int = 4096) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    static func image(for url: URL) -> UIImage? {
        guard !PrivacyMode.isEnabled else { return nil }
        return shared.object(forKey: url as NSURL)
    }

    static func store(_ image: UIImage, for url: URL) {
        guard !PrivacyMode.isEnabled else { return }
        let width = image.cgImage?.width ?? Int(image.size.width * image.scale)
        let height = image.cgImage?.height ?? Int(image.size.height * image.scale)
        shared.setObject(image, forKey: url as NSURL, cost: memoryCost(width: width, height: height))
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var showsBackground: Bool = true
    /// Ограничиваем размер декодированного bitmap для превью и больших картинок.
    var maxPixelSize: Int = 2048

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if showsBackground { Color.gray.opacity(0.15) }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        // Сбрасываем состояние при смене URL: старое изображение не должно
        // оставаться на экране, если новая загрузка завершится ошибкой.
        image = nil
        failed = false
        guard let url else { failed = true; return }
        guard !Task.isCancelled else { return }

        if let cached = ImageCache.image(for: url) {
            guard !Task.isCancelled else { return }
            image = cached
            return
        }

        let key = url.absoluteString
        let fromDisk: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
            // Архивные вложения не обязаны дублироваться во временном img-кэше.
            // Проверяем постоянный архив первым, чтобы картинки треда работали офлайн.
            guard let d = DiskCache.read("archiveMedia", key: key)
                ?? DiskCache.read("img", key: key) else { return nil }
            return ImageCache.decode(d, maxPixelSize: maxPixelSize)
        }.value
        guard !Task.isCancelled else { return }
        if let fromDisk {
            ImageCache.store(fromDisk, for: url)
            image = fromDisk
            return
        }

        do {
            let data = try await API.shared.data(url)
            guard !Task.isCancelled else { return }
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageCache.decode(data, maxPixelSize: maxPixelSize)
            }.value
            guard !Task.isCancelled else { return }
            guard let img = decoded else { failed = true; return }
            ImageCache.store(img, for: url)
            image = img
            Task.detached(priority: .utility) { DiskCache.write("img", key: key, data: data) }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

// MARK: - Миниатюра файла

struct Thumb: View {
    let file: MediaFile
    var size: CGFloat? = nil
    @AppStorage("blurThumbs") private var blur = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("showMediaExt") private var showExt = false
    @AppStorage("showMediaSize") private var showSize = false

    var body: some View {
        base
            .blur(radius: blur ? 14 : 0)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) { badge }
            .overlay(alignment: .bottomLeading) { caption }
    }

    @ViewBuilder
    private var content: some View {
        if disableMedia {
            ZStack {
                Color.gray.opacity(0.15)
                VStack(spacing: 2) {
                    Image(systemName: file.kind == .image ? "photo" : "play.rectangle")
                    Text(file.ext.uppercased()).font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        } else {
            RemoteImage(url: API.shared.url(file.thumbnail), contentMode: .fill, maxPixelSize: 512)
        }
    }

    @ViewBuilder
    private var base: some View {
        if let size {
            content
                .frame(width: size, height: size)
                .clipped()
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay(content)
                .clipped()
        }
    }

    @ViewBuilder
    private var caption: some View {
        let items: [String?] = [showExt ? file.ext.uppercased() : nil, showSize ? file.sizeText : nil]
        let parts = items.compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.black.opacity(0.65), in: Capsule())
                .padding(4)
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch file.kind {
        case .video, .vlc, .audio:
            HStack(spacing: 3) {
                Image(systemName: "play.fill")
                if !file.duration.isEmpty { Text(file.duration) }
            }
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.black.opacity(0.65), in: Capsule())
            .padding(4)
        case .gif:
            Text("GIF")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.black.opacity(0.65), in: Capsule())
                .padding(4)
        default:
            EmptyView()
        }
    }
}

// MARK: - Переходы по доскам и тредам (общие для всех вкладок)

extension View {
    func appDestinations() -> some View {
        self
            .navigationDestination(for: Board.self) { CatalogView(board: $0) }
            .navigationDestination(for: ThreadRef.self) { ThreadView(ref: $0) }
    }
}

// MARK: - Ширина чтения на iPad

struct ReadableWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        if sizeClass == .regular {
            content
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}

extension View {
    func readableWidth() -> some View { modifier(ReadableWidth()) }
}

// MARK: - Пустые состояния

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 76, height: 76)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 24))
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: 340)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Ошибка с кнопкой «Повторить»

struct ErrorView: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Повторить", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}


/// Кнопка обновления для верхней панели: пока идёт обновление, значок вращается.
struct RefreshButton: View {
    let action: () async -> Void
    @State private var angle = 0.0
    @State private var spinning = false

    var body: some View {
        Button {
            guard !spinning else { return }
            Task {
                spinning = true
                angle = 0
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                    angle = 360
                }
                let start = Date()
                await action()
                let spent = Date().timeIntervalSince(start)
                if spent < 0.8 {
                    try? await Task.sleep(nanoseconds: UInt64((0.8 - spent) * 1_000_000_000))
                }
                withAnimation(.linear(duration: 0.01)) { angle = 0 }
                spinning = false
            }
        } label: {
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(angle))
        }
        .disabled(spinning)
    }
}
