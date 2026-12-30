import SwiftUI
import WebKit
import UIKit

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private let spinner = UIImageView()
    private let failLabel = UILabel()
    private var imageSize = CGSize.zero
    private var laidOutSize = CGSize.zero
    private var lastZoomed = false
    var onZoomChange: ((Bool) -> Void)?
    var onRetry: (() -> Void)?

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

        spinner.image = UIImage(
            systemName: "arrow.2.circlepath",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        spinner.tintColor = .white
        spinner.contentMode = .center
        spinner.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        addSubview(spinner)
        startSpinner()

        failLabel.text = "Не удалось загрузить — коснитесь для повтора"
        failLabel.textColor = UIColor(white: 1, alpha: 0.6)
        failLabel.font = .preferredFont(forTextStyle: .footnote)
        failLabel.isHidden = true
        failLabel.sizeToFit()
        addSubview(failLabel)

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)

        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped(_:)))
        single.require(toFail: double)
        addGestureRecognizer(single)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showLoading() {
        imageView.image = nil
        imageSize = .zero
        contentSize = .zero
        contentInset = .zero
        contentOffset = .zero
        failLabel.isHidden = true
        startSpinner()
        setNeedsLayout()
    }

    private func startSpinner() {
        spinner.isHidden = false
        guard spinner.layer.animation(forKey: "mediaLoadingRotation") == nil else { return }
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = Double.pi * 2
        rotation.duration = 0.85
        rotation.repeatCount = .infinity
        rotation.isRemovedOnCompletion = false
        spinner.layer.add(rotation, forKey: "mediaLoadingRotation")
    }

    private func stopSpinner() {
        spinner.layer.removeAnimation(forKey: "mediaLoadingRotation")
        spinner.isHidden = true
    }

    func setImage(_ image: UIImage?) {
        stopSpinner()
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
        if bounds.size != laidOutSize {
            laidOutSize = bounds.size
            fitImage()
        }
        // Пока изображения нет (загрузка/ошибка), contentSize нулевой, и
        // центрирующий inset выводит индикатор в левый верхний угол. В этом
        // состоянии скролл «нейтральный»: без inset/offset, индикатор — в центре bounds.
        if imageView.image == nil {
            if contentInset != .zero { contentInset = .zero }
            if contentOffset != .zero { setContentOffset(.zero, animated: false) }
        } else {
            centerContent()
        }
        // UIScrollView positions its subviews in content coordinates. Keep the
        // loading/error overlay at the center of the visible viewport even when
        // centering insets produce a negative contentOffset.
        let visibleCenter = CGPoint(
            x: contentOffset.x + bounds.midX,
            y: contentOffset.y + bounds.midY
        )
        spinner.center = visibleCenter
        failLabel.sizeToFit()
        failLabel.center = visibleCenter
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

    @objc private func singleTapped(_ g: UITapGestureRecognizer) {
        guard !failLabel.isHidden else { return }
        onRetry?()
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
        view.onRetry = { [weak coordinator = context.coordinator] in coordinator?.retry() }
        if isActive {
            context.coordinator.activate(url)
        } else {
            context.coordinator.prepare(url)
        }
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.onZoomChange = { zoomed in DispatchQueue.main.async { isZoomed = zoomed } }
        view.onRetry = { [weak coordinator = context.coordinator] in coordinator?.retry() }
        if isActive {
            context.coordinator.activate(url)
        } else {
            context.coordinator.prepare(url)
            context.coordinator.deactivate()
        }
    }

    static func dismantleUIView(_ view: ZoomScrollView, coordinator: Coordinator) {
        view.onRetry = nil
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

        func retry() {
            guard isActive, let url else { return }
            task?.cancel()
            task = nil
            didAttemptCurrentURL = false
            view?.showLoading()
            activate(url)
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