import SwiftUI
import UIKit

extension Notification.Name {
    static let chan24TabBarVisibilityChanged = Notification.Name("Chan24.TabBarVisibilityChanged")
    static let chan24TabReselected = Notification.Name("Chan24.TabReselected")
}

private struct ReaderTabBarAutoHideEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var readerTabBarAutoHideEnabled: Bool {
        get { self[ReaderTabBarAutoHideEnabledKey.self] }
        set { self[ReaderTabBarAutoHideEnabledKey.self] = newValue }
    }
}

/// Управляет общей нижней панелью при прокрутке вниз и возвращает её при прокрутке вверх.
/// Подпишитесь на прокрутку через `.background(TabBarAutoHide())` на ScrollView-содержимом или на List.
struct TabBarAutoHide: UIViewRepresentable {
    @Environment(\.readerTabBarAutoHideEnabled) private var autoHideTabBar
    /// Прятать вместе с нижней панелью ещё и верхнюю (панель навигации).
    var navBar = false
    var suspended = false

    private var shouldHideTabBarManually: Bool {
        // Один и тот же проверенный механизм используется с системной и
        // пользовательской панелью на всём диапазоне поддерживаемых iOS.
        autoHideTabBar
    }

    func makeUIView(context: Context) -> TabBarHideView {
        let v = TabBarHideView()
        v.hidesNavBar = navBar
        v.hidesTabBar = shouldHideTabBarManually
        v.isSuspended = suspended
        return v
    }

    func updateUIView(_ uiView: TabBarHideView, context: Context) {
        uiView.hidesNavBar = navBar
        uiView.hidesTabBar = shouldHideTabBarManually
        uiView.isSuspended = suspended
    }

    static func dismantleUIView(_ uiView: TabBarHideView, coordinator: ()) {
        uiView.teardown()
    }
}

private struct ReaderTabBarAutoHideModifier: ViewModifier {
    @Environment(\.isActiveAppTab) private var isActiveAppTab

    func body(content: Content) -> some View {
        content.background(TabBarAutoHide(suspended: !isActiveAppTab))
    }
}

extension View {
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
    /// Локально приостанавливает автоскрытие для жеста текущего экрана.
    var isSuspended = false {
        didSet {
            if isSuspended && !oldValue {
                setBarHidden(false)
            } else if !isSuspended && oldValue {
                wasSuspended = true
                ignoreUntil = Date().addingTimeInterval(0.8)
            }
        }
    }
    private var wasSuspended = false

    var hidesNavBar = false {
        didSet {
            guard hidesNavBar != oldValue else { return }
            if hidesNavBar || hidesTabBar { beginObserving() }
            else { teardown() }
        }
    }

    var hidesTabBar = false {
        didSet {
            guard hidesTabBar != oldValue else { return }
            if !hidesTabBar { publishVisibility(false) }
            if hidesTabBar || hidesNavBar { beginObserving() }
            else { teardown() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        observation = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { teardown() }
        else { beginObserving() }
    }

    private func beginObserving() {
        guard window != nil, hidesNavBar || hidesTabBar else { return }
        attachGeneration &+= 1
        attachAttempts = 0
        scheduleAttach(generation: attachGeneration)
    }

    private func scheduleAttach(generation: UInt64) {
        guard (hidesNavBar || hidesTabBar), attachAttempts < 10 else { return }
        attachAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self,
                  self.window != nil,
                  self.attachGeneration == generation,
                  self.observation == nil else { return }
            self.attach()
            if self.observation == nil {
                self.scheduleAttach(generation: generation)
            }
        }
    }

    func teardown() {
        attachGeneration &+= 1
        observation = nil
        restoreTabBar()
    }

    private func attach() {
        guard (hidesNavBar || hidesTabBar), window != nil, observation == nil else { return }
        navController = findNavigationController()
        guard let scroll = findScrollView() else { return }
        lastOffset = scroll.contentOffset.y
        barHidden = false
        observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            self?.scrolled(sv)
        }
    }

    // MARK: Поиск нужных объектов

    private func findNavigationController() -> UINavigationController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController, let nav = vc.navigationController {
                return nav
            }
            responder = r.next
        }
        return nil
    }

    private func findScrollView() -> UIScrollView? {
        // A ScrollView is the most reliable match when it is an actual ancestor
        // of this marker. This covers regular SwiftUI ScrollView content.
        var ancestor: UIView? = superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView, isVerticallyScrollable(scroll) {
                return scroll
            }
            // Skip horizontal/non-scrollable ancestors and keep looking for
            // the enclosing vertical container.
            ancestor = current.superview
        }

        // SwiftUI List does not consistently expose its UITableView/UICollectionView
        // as an ancestor of a background representable. Search nearby branches, but
        // only accept a scroll view whose visible viewport contains this marker.
        // Among nested candidates choose the smallest containing viewport: it is
        // the closest scroll container for this piece of content, not an unrelated
        // full-screen or horizontally scrolling sibling.
        guard let window else { return nil }
        let anchor = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
        var ancestorRoot: UIView? = superview
        var level = 0
        while let root = ancestorRoot, level < 4 {
            if let match = nearestContainingScrollView(in: root, anchor: anchor, window: window) {
                return match
            }
            ancestorRoot = root.superview
            level += 1
        }
        return nil
    }

    private func isVerticallyScrollable(_ scroll: UIScrollView) -> Bool {
        guard !scroll.isHidden, scroll.alpha > 0.01,
              scroll.bounds.width > 1, scroll.bounds.height > 1 else { return false }
        return scroll.alwaysBounceVertical ||
            scroll.contentSize.height > scroll.bounds.height + 1
    }

    private func nearestContainingScrollView(
        in root: UIView,
        anchor: CGPoint,
        window: UIWindow
    ) -> UIScrollView? {
        var queue = root.subviews.filter { $0 !== self }
        var index = 0
        var best: UIScrollView?
        var bestArea = CGFloat.greatestFiniteMagnitude
        var bestDistance = CGFloat.greatestFiniteMagnitude

        while index < queue.count {
            let candidate = queue[index]
            index += 1
            if let scroll = candidate as? UIScrollView,
               scroll.window === window,
               isVerticallyScrollable(scroll) {
                let viewport = scroll.convert(scroll.bounds, to: window)
                if viewport.contains(anchor) {
                    let area = viewport.width * viewport.height
                    let center = CGPoint(x: viewport.midX, y: viewport.midY)
                    let dx = center.x - anchor.x
                    let dy = center.y - anchor.y
                    let distance = dx * dx + dy * dy
                    if area < bestArea || (area == bestArea && distance < bestDistance) {
                        best = scroll
                        bestArea = area
                        bestDistance = distance
                    }
                }
            }
            queue.append(contentsOf: candidate.subviews.filter { $0 !== self })
        }
        return best
    }

    // MARK: Реакция на прокрутку

    private func scrolled(_ sv: UIScrollView) {
        let y = sv.contentOffset.y
        if isSuspended {
            wasSuspended = true
            setBarHidden(false)
            lastOffset = y
            return
        }
        if wasSuspended {
            wasSuspended = false
            ignoreUntil = Date().addingTimeInterval(0.8)
            lastOffset = y
            return
        }
        // После скрытия или показа панели размер области меняется, и прокрутка «прыгает»: пропускаем это
        if Date() < ignoreUntil {
            lastOffset = y
            return
        }
        let top = -sv.adjustedContentInset.top
        let maxY = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom

        // Контента мало: ничего не прячем
        if sv.contentSize.height <= sv.bounds.height {
            setBarHidden(false)
            lastOffset = y
            return
        }
        // У самого верха панель всегда видна
        if y <= top + 20 {
            setBarHidden(false)
            lastOffset = y
            return
        }
        // Нижний «отскок» не должен накапливать устаревшее смещение.
        // Иначе при возврате из overscroll сравнение с lastOffset до отскока
        // даёт ложный большой delta и панель может скрыться/показаться не вовремя.
        if y > maxY {
            lastOffset = maxY
            return
        }

        let delta = y - lastOffset
        guard abs(delta) > 14 else { return }
        setBarHidden(delta > 0)
        lastOffset = y
    }

    private func setBarHidden(_ hide: Bool) {
        guard hide != barHidden else { return }
        barHidden = hide
        ignoreUntil = Date().addingTimeInterval(0.6)
        if hidesNavBar {
            setNavigationBarVisuallyHidden(hide, animated: true)
        }
        if hidesTabBar { publishVisibility(hide) }
    }

    private func restoreTabBar() {
        let wasHidden = barHidden
        barHidden = false
        if wasHidden && hidesTabBar { publishVisibility(false) }
        if hidesNavBar {
            setNavigationBarVisuallyHidden(false, animated: false)
        }
    }

    private func publishVisibility(_ hidden: Bool) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .chan24TabBarVisibilityChanged,
                object: hidden
            )
        }
    }

    /// Скрывает панель визуально, не меняя её место в layout и safe area.
    private func setNavigationBarVisuallyHidden(_ hidden: Bool, animated: Bool) {
        guard let bar = navController?.navigationBar else { return }
        let height = max(bar.bounds.height, 1)
        bar.isUserInteractionEnabled = !hidden
        bar.accessibilityElementsHidden = hidden
        let changes = {
            bar.transform = hidden ? CGAffineTransform(translationX: 0, y: -(height + 2)) : .identity
            bar.alpha = hidden ? 0 : 1
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut], animations: changes)
        } else {
            UIView.performWithoutAnimation(changes)
        }
    }
}

/// Разрешает жест «смахнуть вправо от края — назад», даже когда верхняя панель скрыта.
final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var nav: UINavigationController?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (nav?.viewControllers.count ?? 0) > 1
    }
}
