import SwiftUI
import ImageIO
import UIKit
import AVFoundation

// MARK: - Загрузка картинок с кэшем

enum ImageCache {
    static let memoryLimit = 96 * 1024 * 1024
    private static let pixelBuckets = [512, 1024, 2048, 4096]

    // Одна ссылка может использоваться миниатюрой и полноэкранным просмотрщиком.
    // Ключ только по URL приводил к тому, что миниатюра 512 px навсегда подменяла
    // оригинал при открытии и увеличении изображения.
    static let shared: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 600
        c.totalCostLimit = memoryLimit
        return c
    }()

    /// Очищаем декодированные bitmap-ы при системном предупреждении о памяти.
    /// NSCache умеет вытеснять объекты самостоятельно, но явная очистка быстрее
    /// освобождает крупные изображения, если пользователь долго листал галерею.
    private static let memoryWarningObserver: NSObjectProtocol = {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            shared.removeAllObjects()
        }
    }()

    static func pixelBucket(for requestedSize: Int) -> Int {
        let requested = max(1, requestedSize)
        return pixelBuckets.first(where: { $0 >= requested }) ?? pixelBuckets[pixelBuckets.count - 1]
    }

    static func cacheKey(for url: URL, maxPixelSize: Int) -> NSString {
        "\(url.absoluteString)|\(pixelBucket(for: maxPixelSize))" as NSString
    }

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

    static func image(for url: URL, maxPixelSize: Int) -> UIImage? {
        _ = memoryWarningObserver
        guard !PrivacyMode.isEnabled else { return nil }
        return shared.object(forKey: cacheKey(for: url, maxPixelSize: maxPixelSize))
    }

    static func store(_ image: UIImage, for url: URL, maxPixelSize: Int) {
        _ = memoryWarningObserver
        guard !PrivacyMode.isEnabled else { return }
        let width = image.cgImage?.width ?? Int(image.size.width * image.scale)
        let height = image.cgImage?.height ?? Int(image.size.height * image.scale)
        shared.setObject(
            image,
            forKey: cacheKey(for: url, maxPixelSize: maxPixelSize),
            cost: memoryCost(width: width, height: height)
        )
    }
}

struct RemoteImage: View {
    @Environment(\.readerAppearance) private var appearance
    let url: URL?
    var contentMode: ContentMode = .fill
    var showsBackground: Bool = true
    /// Ограничиваем размер декодированного bitmap для превью и больших картинок.
    var maxPixelSize: Int = 2048
    /// Для медиатеки можно запретить сеть и показывать только уже имеющиеся копии.
    var allowsNetwork: Bool = true

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if showsBackground { appearance.palette.separator.opacity(0.15) }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                VStack(spacing: 4) {
                    Image(systemName: "photo").foregroundStyle(appearance.palette.secondaryText)
                    if !allowsNetwork {
                        Text("Нет локальной копии")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(appearance.palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
            } else {
                MediaLoadingPlaceholder(title: "Загружаем изображение", compact: true)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        image = nil
        failed = false
        guard let url else {
            failed = true
            return
        }
        guard !Task.isCancelled else { return }

        // Единый загрузчик обслуживает и миниатюры, и полноэкранный просмотр:
        // один путь к памяти, диску, сети и декодированию вместо двух реализаций.
        let loaded = await ImageLoader.load(
            url,
            maxPixelSize: maxPixelSize,
            allowsNetwork: allowsNetwork
        )
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
        } else {
            failed = true
        }
    }
}

/// Генерирует постер из уже скачанного видео. Не скачивает видео целиком ради миниатюры.
struct LocalVideoThumbnail: View {
    @Environment(\.readerAppearance) private var appearance
    let url: URL
    var fallbackURL: URL? = nil
    var allowsNetwork = false

    @State private var image: UIImage?
    @State private var generationFailed = false

    var body: some View {
        ZStack {
            appearance.palette.surface
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if generationFailed, let fallbackURL {
                RemoteImage(
                    url: fallbackURL,
                    contentMode: .fill,
                    maxPixelSize: 512,
                    allowsNetwork: allowsNetwork
                )
            } else {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(appearance.palette.secondaryText)
            }
        }
        .clipped()
        .task(id: url) {
            await generateThumbnail()
        }
    }

    private func generateThumbnail() async {
        image = ImageCache.image(for: url, maxPixelSize: 512)
        generationFailed = false
        if image != nil { return }
        guard !PrivacyMode.isEnabled, url.isFileURL else {
            generationFailed = true
            return
        }

        if let cachedData = DiskCache.read("img", key: url.absoluteString),
           let cached = ImageCache.decode(cachedData, maxPixelSize: 512) {
            ImageCache.store(cached, for: url, maxPixelSize: 512)
            image = cached
            return
        }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 512, height: 512)

        // Асинхронный API AVFoundation не блокирует главный поток при построении постера.
        // Для очень коротких роликов после отметки 1 с пробуем первый кадр.
        let times = [
            CMTime(seconds: 1, preferredTimescale: 600),
            CMTime.zero
        ]
        var generated: UIImage?
        for time in times {
            guard !Task.isCancelled else { return }
            if let frame = try? await generator.image(at: time) {
                generated = UIImage(cgImage: frame.image)
                break
            }
        }

        guard !Task.isCancelled else { return }
        if let generated {
            ImageCache.store(generated, for: url, maxPixelSize: 512)
            if let data = generated.jpegData(compressionQuality: 0.78) {
                DiskCache.write("img", key: url.absoluteString, data: data)
            }
            image = generated
        } else {
            generationFailed = true
        }
    }
}

/// Понятная заглушка для аудио и форматов, для которых нельзя получить постер.
struct MediaFileThumbnailFallback: View {
    @Environment(\.readerAppearance) private var appearance
    let file: MediaFile

    private var symbol: String {
        switch file.kind {
        case .audio: return "waveform"
        case .other: return "doc"
        case .image, .gif: return "photo"
        case .video, .vlc: return "play.rectangle"
        }
    }

    var body: some View {
        ZStack {
            appearance.palette.surface
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.title2)
                Text(file.ext.uppercased())
                    .font(.caption2.bold())
            }
            .foregroundStyle(appearance.palette.secondaryText)
        }
    }
}

/// Небольшой единый индикатор загрузки для превью и видеоплееров.
struct MediaLoadingIndicator: View {
    @State private var rotating = false
    let size: CGFloat
    let color: Color

    init(size: CGFloat = 15, color: Color = .white) {
        self.size = size
        self.color = color
    }

    var body: some View {
        Image(systemName: "arrow.2.circlepath")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(color)
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .animation(.linear(duration: 0.85).repeatForever(autoreverses: false), value: rotating)
            .onAppear { rotating = true }
            .onDisappear { rotating = false }
    }
}

/// Общий визуальный стиль загрузки для изображений и видеоплееров.
struct MediaLoadingPlaceholder: View {
    @Environment(\.readerAppearance) private var appearance
    let title: String
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 4 : 6) {
            MediaLoadingIndicator(
                size: compact ? 12 : 15,
                color: compact ? appearance.palette.secondaryText : .white
            )
            Text(compact ? "Загрузка…" : title)
                .font(.system(size: compact ? 10 : 11, weight: .medium))
                .foregroundStyle(compact ? appearance.palette.secondaryText : .white)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 6 : 8)
        .background(
            compact ? appearance.palette.surface : Color.black.opacity(0.58),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(compact ? appearance.palette.separator : Color.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }
}

// MARK: - Локальный URL для медиа

/// В скачанном треде никогда не подменяем отсутствующий файл сетевым URL.
func resolvedMediaURL(for path: String, offline: Bool) -> URL? {
    guard let remote = API.shared.url(path) else { return nil }
    let local = DiskCache.localURL("archiveMedia", key: remote.absoluteString)
    return offline ? local : (local ?? remote)
}

// MARK: - Миниатюра файла

struct Thumb: View {
    let file: MediaFile
    var size: CGFloat? = nil
    var isOffline: Bool = false
    /// Не запрашивает медиа из сети; разрешены память и локальные дисковые кэши.
    var localOnly: Bool = false
    /// Для пользовательских загрузок показываем сохранённый оригинал без сети.
    var localFileURL: URL? = nil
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
            MediaFileThumbnailFallback(file: file)
        } else {
            switch file.kind {
            case .video, .vlc:
                let thumbnailURL = file.thumbnail.isEmpty
                    ? nil
                    : resolvedMediaURL(for: file.thumbnail, offline: isOffline)
                let archivedVideoURL = resolvedMediaURL(for: file.path, offline: isOffline)
                let localVideoURL = localFileURL?.isFileURL == true
                    ? localFileURL
                    : archivedVideoURL.flatMap { $0.isFileURL ? $0 : nil }
                if let localVideoURL {
                    LocalVideoThumbnail(
                        url: localVideoURL,
                        fallbackURL: thumbnailURL,
                        allowsNetwork: !localOnly
                    )
                } else if let thumbnailURL {
                    RemoteImage(
                        url: thumbnailURL,
                        contentMode: .fill,
                        maxPixelSize: 512,
                        allowsNetwork: !localOnly
                    )
                } else {
                    MediaFileThumbnailFallback(file: file)
                }
            case .audio, .other:
                MediaFileThumbnailFallback(file: file)
            case .image, .gif:
                RemoteImage(
                    url: localFileURL
                        ?? resolvedMediaURL(for: file.thumbnail, offline: isOffline)
                        ?? resolvedMediaURL(for: file.path, offline: isOffline),
                    contentMode: .fill,
                    maxPixelSize: 512,
                    allowsNetwork: !localOnly
                )
            }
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

    @ViewBuilder
    func readableWidth(for style: ReaderStyle) -> some View {
        if style.usesFullBleedThreadLayout {
            self
        } else {
            readableWidth()
        }
    }

    @ViewBuilder
    func readerCatalogListStyle(for style: ReaderStyle) -> some View {
        if style.usesFullBleedThreadLayout {
            listStyle(.plain)
        } else {
            listStyle(.insetGrouped)
        }
    }
}

// MARK: - Пустые состояния

struct EmptyStateView: View {
    @Environment(\.readerAppearance) private var appearance
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(appearance.palette.accent)
                .frame(width: 76, height: 76)
                .background(appearance.palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius + 10))
            Text(title)
                .font(.headline)
                .foregroundStyle(appearance.palette.primaryText)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(appearance.palette.secondaryText)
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
    @Environment(\.readerAppearance) private var appearance
    let text: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(appearance.palette.accent)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(appearance.palette.secondaryText)
            Button("Повторить", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(appearance.palette.accent)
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


// MARK: - Единый поиск, открываемый кнопкой
/// Вместо постоянно активного системного search drawer показывает компактное поле
/// только по запросу пользователя. Само значение остаётся у экрана-владельца,
/// поэтому существующая фильтрация и сохранённые запросы не меняют поведения.
private struct CompactSearchModifier: ViewModifier {
    @Environment(\.readerAppearance) private var appearance
    @Binding var text: String
    let prompt: String
    @State private var isPresented = false
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if isPresented {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(appearance.palette.secondaryText)
                        TextField(prompt, text: $text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($isFocused)
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                            .accessibilityLabel("Очистить поиск")
                        }
                        Button {
                            isFocused = false
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isPresented = false
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .foregroundStyle(appearance.palette.secondaryText)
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
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if isPresented {
                            isFocused = false
                        }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isPresented.toggle()
                        }
                        if !isPresented { return }
                        isFocused = true
                    } label: {
                        Image(systemName: isPresented ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    }
                    .accessibilityLabel(isPresented ? "Скрыть поиск" : "Открыть поиск")
                }
            }
            .onChange(of: isPresented) { presented in
                isFocused = presented
            }
    }
}

extension View {
    func compactSearch(text: Binding<String>, prompt: String) -> some View {
        modifier(CompactSearchModifier(text: text, prompt: prompt))
    }
}
