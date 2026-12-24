import SwiftUI
import UIKit

extension Notification.Name {
    static let reader2chTabReselected = Notification.Name("Reader2ch.TabReselected")
}

/// Автоскрытие применяется только к верхней панели треда.
/// Нижняя панель вкладок не зависит от поиска UIScrollView и прокрутки.
struct TabBarAutoHide: UIViewRepresentable {
    var navBar = false
    var suspended = false

    func makeUIView(context: Context) -> TabBarHideView {
        let view = TabBarHideView()
        view.hidesNavBar = navBar
        view.isSuspended = suspended
        return view
    }

    func updateUIView(_ uiView: TabBarHideView, context: Context) {
        uiView.isSuspended = suspended
        uiView.hidesNavBar = navBar
    }

    static func dismantleUIView(_ uiView: TabBarHideView, coordinator: ()) {
        uiView.teardown()
    }
}

private struct ReaderTabBarAutoHideModifier: ViewModifier {
    func body(content: Content) -> some View { content }
}

extension View {
    /// Оставлен как совместимый no-op: нижняя панель теперь всегда занимает safe area.
    func readerAutoHidesTabBar() -> some View {
        modifier(ReaderTabBarAutoHideModifier())
    }
}

final class TabBarHideView: UIView {
    private var observation: NSKeyValueObservation?
    private var attachGeneration: UInt64 = 0
    private var attachAttempts = 0
    private var lastOffset: CGFloat = 0
    private var barHidden = false
    private weak var navController: UINavigationController?
    private var ignoreUntil = Date.distantPast
    private let popDelegate = PopGestureDelegate()
    private weak var originalPopDelegate: UIGestureRecognizerDelegate?

    var isSuspended = false {
        didSet {
            if isSuspended && !oldValue { setBarHidden(false) }
            else if !isSuspended && oldValue { ignoreUntil = Date().addingTimeInterval(0.8) }
        }
    }

    var hidesNavBar = false {
        didSet {
            guard hidesNavBar != oldValue else { return }
            if hidesNavBar { beginObserving() }
            else { teardown() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    deinit { observation = nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { teardown() }
        else if hidesNavBar { beginObserving() }
    }

    private func beginObserving() {
        guard hidesNavBar, window != nil else { return }
        attachGeneration &+= 1
        attachAttempts = 0
        scheduleAttach(generation: attachGeneration)
    }

    private func scheduleAttach(generation: UInt64) {
        guard hidesNavBar, attachAttempts < 10, observation == nil else { return }
        attachAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.window != nil, self.hidesNavBar,
                  self.attachGeneration == generation, self.observation == nil else { return }
            self.attach()
            if self.observation == nil { self.scheduleAttach(generation: generation) }
        }
    }

    func teardown() {
        attachGeneration &+= 1
        observation = nil
        restoreNavigationBar()
    }

    private func attach() {
        guard hidesNavBar, window != nil, observation == nil else { return }
        navController = findNavigationController()
        guard let scroll = findScrollView() else { return }
        lastOffset = scroll.contentOffset.y
        barHidden = false
        observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            self?.scrolled(scrollView)
        }
    }

    private func findNavigationController() -> UINavigationController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController, let navigation = controller.navigationController {
                return navigation
            }
            responder = current.next
        }
        return nil
    }

    private func findScrollView() -> UIScrollView? {
        var view: UIView? = superview
        while let current = view {
            if let scroll = current as? UIScrollView { return scroll }
            view = current.superview
        }
        var ancestor: UIView? = superview
        var level = 0
        while let current = ancestor, level < 4 {
            if let scroll = firstScrollView(in: current) { return scroll }
            ancestor = current.superview
            level += 1
        }
        return nil
    }

    private func firstScrollView(in root: UIView) -> UIScrollView? {
        var queue = root.subviews.filter { $0 !== self }
        var index = 0
        var fallback: UIScrollView?
        while index < queue.count {
            let candidate = queue[index]
            index += 1
            if let scroll = candidate as? UIScrollView {
                if scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1 { return scroll }
                if fallback == nil { fallback = scroll }
            }
            queue.append(contentsOf: candidate.subviews.filter { $0 !== self })
        }
        return fallback
    }

    private func scrolled(_ scrollView: UIScrollView) {
        let y = scrollView.contentOffset.y
        if isSuspended {
            setBarHidden(false)
            lastOffset = y
            return
        }
        if Date() < ignoreUntil {
            lastOffset = y
            return
        }
        let top = -scrollView.adjustedContentInset.top
        let maxY = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        guard scrollView.contentSize.height > scrollView.bounds.height else {
            setBarHidden(false)
            lastOffset = y
            return
        }
        if y <= top + 20 {
            setBarHidden(false)
            lastOffset = y
            return
        }
        if y > maxY { return }
        let delta = y - lastOffset
        guard abs(delta) > 14 else { return }
        setBarHidden(delta > 0)
        lastOffset = y
    }

    private func setBarHidden(_ hide: Bool) {
        guard hidesNavBar, hide != barHidden else { return }
        barHidden = hide
        ignoreUntil = Date().addingTimeInterval(0.6)
        navController?.setNavigationBarHidden(hide, animated: true)
        enablePopGesture(hide)
    }

    private func restoreNavigationBar() {
        barHidden = false
        navController?.setNavigationBarHidden(false, animated: false)
        enablePopGesture(false)
    }

    private func enablePopGesture(_ enabled: Bool) {
        guard let navigation = navController, let gesture = navigation.interactivePopGestureRecognizer else { return }
        if enabled {
            if gesture.delegate !== popDelegate { originalPopDelegate = gesture.delegate }
            popDelegate.navigationController = navigation
            gesture.delegate = popDelegate
            gesture.isEnabled = true
        } else if gesture.delegate === popDelegate {
            gesture.delegate = originalPopDelegate
        }
    }
}

private final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (navigationController?.viewControllers.count ?? 0) > 1
    }
}
