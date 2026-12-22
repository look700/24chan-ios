import SwiftUI
import UIKit

/// Прячет нижнюю панель вкладок при прокрутке вниз и возвращает при прокрутке вверх.
/// Подпишитесь на прокрутку через `.background(TabBarAutoHide())` на ScrollView-содержимом или на List.
struct TabBarAutoHide: UIViewRepresentable {
    /// Прятать вместе с нижней панелью ещё и верхнюю (панель навигации).
    var navBar = false
    var suspended = false

    func makeUIView(context: Context) -> TabBarHideView {
        let v = TabBarHideView()
        v.hidesNavBar = navBar
        v.isSuspended = suspended
        return v
    }

    func updateUIView(_ uiView: TabBarHideView, context: Context) {
        uiView.hidesNavBar = navBar
        uiView.isSuspended = suspended
    }

    static func dismantleUIView(_ uiView: TabBarHideView, coordinator: ()) {
        uiView.teardown()
    }
}

final class TabBarHideView: UIView {
    private var observation: NSKeyValueObservation?
    private weak var tabBar: UITabBar?
    private var lastOffset: CGFloat = 0
    private var barHidden = false
    private weak var navController: UINavigationController?
    private var ignoreUntil = Date.distantPast
    /// Локально приостанавливает автоскрытие для жеста текущего экрана.
    var isSuspended = false {
        didSet {
            if isSuspended && !oldValue {
                setBarHidden(false)
            }
        }
    }
    private var wasSuspended = false
    private let popDelegate = PopGestureDelegate()
    private weak var originalPopDelegate: UIGestureRecognizerDelegate?

    var hidesNavBar = false {
        didSet {
            if !hidesNavBar && oldValue {
                navController?.setNavigationBarHidden(false, animated: true)
                enablePopGesture(false)
            }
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
        if window == nil {
            teardown()
        } else {
            // Иерархия ещё достраивается, поэтому ищем прокрутку чуть позже
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.attach()
            }
        }
    }

    func teardown() {
        observation = nil
        restoreTabBar()
    }

    private func attach() {
        guard window != nil, observation == nil else { return }
        tabBar = findTabBarController()?.tabBar
        navController = findNavigationController()
        guard tabBar != nil, let scroll = findScrollView() else { return }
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

    private func findTabBarController() -> UITabBarController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController, let tbc = vc.tabBarController {
                return tbc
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
        for sub in root.subviews where sub !== self {
            if let s = sub as? UIScrollView { return s }
            if let s = firstScrollView(in: sub) { return s }
        }
        return nil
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
        guard hide != barHidden, let tabBar else { return }
        barHidden = hide
        if hidesNavBar, let nav = navController {
            ignoreUntil = Date().addingTimeInterval(0.6)
            nav.setNavigationBarHidden(hide, animated: true)
            // Со скрытой верхней панелью системный жест «назад» по умолчанию отключается
            enablePopGesture(hide)
        }
        if hide {
            UIView.animate(withDuration: 0.22, animations: {
                tabBar.alpha = 0
            }, completion: { [weak self] _ in
                if self?.barHidden == true { tabBar.isHidden = true }
            })
        } else {
            tabBar.isHidden = false
            UIView.animate(withDuration: 0.22) {
                tabBar.alpha = 1
            }
        }
    }

    private func restoreTabBar() {
        barHidden = false
        tabBar?.isHidden = false
        tabBar?.alpha = 1
        if hidesNavBar {
            navController?.setNavigationBarHidden(false, animated: false)
            enablePopGesture(false)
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
