import SwiftUI
import UIKit

extension Notification.Name {
    static let reader2chTabBarVisibilityChanged = Notification.Name("Reader2ch.TabBarVisibilityChanged")
    static let reader2chTabReselected = Notification.Name("Reader2ch.TabReselected")
}

private struct ReaderTabBarStyleKey: EnvironmentKey {
    static let defaultValue = "system"
}

private struct ReaderTabBarAutoHideEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var readerTabBarStyle: String {
        get { self[ReaderTabBarStyleKey.self] }
        set { self[ReaderTabBarStyleKey.self] = newValue }
    }

    var readerTabBarAutoHideEnabled: Bool {
        get { self[ReaderTabBarAutoHideEnabledKey.self] }
        set { self[ReaderTabBarAutoHideEnabledKey.self] = newValue }
    }
}

/// Управляет общей нижней панелью при прокрутке вниз и возвращает её при прокрутке вверх.
/// Подпишитесь на прокрутку через `.background(TabBarAutoHide())` на ScrollView-содержимом или на List.
struct TabBarAutoHide: UIViewRepresentable {
    @Environment(\.readerTabBarStyle) private var tabBarStyle
    @Environment(\.readerTabBarAutoHideEnabled) private var autoHideTabBar
    /// Прятать вместе с нижней панелью ещё и верхнюю (панель навигации).
    var navBar = false
    var suspended = false

    private var shouldHideTabBarManually: Bool {
        guard autoHideTabBar else { return false }
        if tabBarStyle == "custom" { return true }
        // iOS 26+ управляет системной панелью самостоятельно через TabView.
        // Старым версиям оставляем прежнее совместимое поведение.
        if #available(iOS 26.0, *) { return false }
        return true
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
    private let popDelegate = PopGestureDelegate()
    private weak var originalPopDelegate: UIGestureRecognizerDelegate?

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
        // 1. Мы внутри прокручиваемого содержимого (ScrollView)
        var v: UIView? = superview
        while let cur = v {
            if let s = cur as? UIScrollView { return s }
            v = cur.superview
        }
        // 2. Мы рядом со списком (List): ищем в соседних ветках на пару уровней вверх
        var ancestor: UIView? = superview
        var level = 0
        while let a = ancestor, level < 4 {
            if let s = firstScrollView(in: a) { return s }
            ancestor = a.superview
            level += 1
        }
        return nil
    }

    private func firstScrollView(in root: UIView) -> UIScrollView? {
        // Если ScrollView не является предком, выбираем самый крупный вертикальный
        // контейнер. Это снижает риск привязаться к вложенной галерее или списку поиска.
        var queue = root.subviews.filter { $0 !== self }
        var index = 0
        var fallback: UIScrollView?
        var bestVerticalScroll: UIScrollView?
        var bestArea: CGFloat = 0

        while index < queue.count {
            let candidate = queue[index]
            index += 1
            if let scroll = candidate as? UIScrollView {
                let canScrollVertically = scroll.alwaysBounceVertical ||
                    scroll.contentSize.height > scroll.bounds.height + 1
                if canScrollVertically {
                    let area = max(0, scroll.bounds.width) * max(0, scroll.bounds.height)
                    if bestVerticalScroll == nil || area > bestArea {
                        bestVerticalScroll = scroll
                        bestArea = area
                    }
                } else if fallback == nil {
                    fallback = scroll
                }
            }
            queue.append(contentsOf: candidate.subviews.filter { $0 !== self })
        }
        return bestVerticalScroll ?? fallback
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
        // Нижний «отскок» игнорируем, чтобы панель не мигала
        if y > maxY { return }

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
            navController?.setNavigationBarHidden(hide, animated: true)
            // Сохраняем системный жест «назад», когда скрыта верхняя панель.
            enablePopGesture(hide)
        }
        if hidesTabBar { publishVisibility(hide) }
    }

    private func restoreTabBar() {
        let wasHidden = barHidden
        barHidden = false
        if wasHidden && hidesTabBar { publishVisibility(false) }
        if hidesNavBar {
            navController?.setNavigationBarHidden(false, animated: false)
            enablePopGesture(false)
        }
    }

    private func publishVisibility(_ hidden: Bool) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .reader2chTabBarVisibilityChanged,
                object: hidden
            )
        }
    }

    private func enablePopGesture(_ on: Bool) {
        guard let nav = navController, let g = nav.interactivePopGestureRecognizer else { return }
        if on {
            if g.delegate !== popDelegate { originalPopDelegate = g.delegate }
            popDelegate.nav = nav
            g.delegate = popDelegate
            g.isEnabled = true
        } else if g.delegate === popDelegate {
            g.delegate = originalPopDelegate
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
