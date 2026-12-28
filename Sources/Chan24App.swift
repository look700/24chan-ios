import SwiftUI
import AVFoundation

@main
struct Chan24App: App {
    init() {
        // Звук видео должен играть даже при выключенном беззвучном режиме
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        PrivacyShield.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @AppStorage("theme") private var theme = 0
    @AppStorage("appearanceStyle") private var appearanceStyle = ReaderStyle.modern.rawValue
    @AppStorage("appearanceFontFamily") private var appearanceFontFamily = ReaderFontFamily.styleDefault.rawValue
    @AppStorage("appearanceLayoutDensity") private var appearanceLayoutDensity = ReaderLayoutDensity.styleDefault.rawValue
    @AppStorage("fontStep") private var fontStep = 2
    @AppStorage("appLock") private var appLock = false
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("ageChoiceMade") private var ageChoiceMade = false
    @AppStorage("disableAnimations") private var noAnimations = false
    @AppStorage("disableHistory") private var disableHistory = false
    @AppStorage("tabOrder") private var tabOrder = AppTab.defaultOrder
    @AppStorage("hiddenTabs") private var hiddenTabs = ""
    @AppStorage("reselectTabReturnsToRoot") private var reselectTabReturnsToRoot = true
    @AppStorage("tabBarStyle") private var tabBarStyle = "system"
    @AppStorage("autoHideTabBar") private var autoHideTabBar = true
    @State private var selectedTab: AppTab = .boards
    @State private var tabBarHidden = false
    @State private var systemTabBarHidden = false
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var locked = true
    @State private var authenticating = false

    private static let sizes: [DynamicTypeSize] = [
        .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge, .accessibility1
    ]

    private var scheme: ColorScheme? {
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    private var readerAppearance: ReaderAppearance {
        ReaderAppearance(
            style: ReaderStyle(rawValue: appearanceStyle) ?? .modern,
            colorScheme: scheme ?? systemColorScheme,
            fontFamily: ReaderFontFamily(rawValue: appearanceFontFamily) ?? .styleDefault,
            layoutDensity: ReaderLayoutDensity(rawValue: appearanceLayoutDensity) ?? .styleDefault
        )
    }

    private var orderedTabs: [AppTab] {
        let saved = tabOrder.split(separator: ",").compactMap { AppTab(rawValue: String($0)) }
        var result: [AppTab] = []
        for tab in saved where !result.contains(tab) { result.append(tab) }
        if !result.contains(.favorites) {
            let insertionIndex = result.firstIndex(of: .boards).map { $0 + 1 } ?? 0
            result.insert(.favorites, at: insertionIndex)
        }
        for tab in AppTab.allCases where !result.contains(tab) { result.append(tab) }
        let hidden = Set(hiddenTabs.split(separator: ",").map(String.init))
        let visible = result.filter { $0 == .settings || !hidden.contains($0.rawValue) && !($0 == .history && disableHistory) }
        return visible.isEmpty ? [.settings] : visible
    }

    private var systemTabSelection: Binding<AppTab> {
        Binding(
            get: { selectedTab },
            set: { nextTab in
                guard nextTab == selectedTab else {
                    selectedTab = nextTab
                    return
                }
                // iOS 18+ already pops the active NavigationStack on tab reselect.
                // On iOS 16–17, forward the same action through our public SwiftUI binding.
                if #unavailable(iOS 18.0), reselectTabReturnsToRoot {
                    NotificationCenter.default.post(
                        name: .chan24TabReselected,
                        object: nextTab.rawValue
                    )
                }
            }
        )
    }

    private func tabContent(for tab: AppTab) -> AnyView {
        switch tab {
        case .boards: return AnyView(BoardsView())
        case .favorites: return AnyView(FavoritesView())
        case .bookmarks: return AnyView(OpenThreadsView())
        case .media: return AnyView(MediaLibraryView())
        case .history: return AnyView(HistoryView())
        case .settings: return AnyView(SettingsView())
        }
    }

    var body: some View {
        rootTabs
            .environment(\.readerAppearance, readerAppearance)
            .environment(\.readerTabBarAutoHideEnabled, autoHideTabBar)
            .tint(readerAppearance.palette.accent)
            .readerFontDesign(readerAppearance.resolvedFontFamily.fontDesign)
            .background(readerAppearance.palette.canvas.ignoresSafeArea())
            .dynamicTypeSize(RootView.sizes[min(max(fontStep, 0), 6)])
            .preferredColorScheme(scheme)
            .transaction { transaction in
                if noAnimations {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .alert("Доски 18+", isPresented: Binding(
                get: { !ageChoiceMade },
                set: { _ in }
            )) {
                Button("Скрыть доски 18+") {
                    hideNSFW = true
                    ageChoiceMade = true
                }
                Button("Мне есть 18, показывать") {
                    hideNSFW = false
                    ageChoiceMade = true
                }
            } message: {
                Text("Некоторые доски содержат материалы для взрослых. Показывать их в списке досок? Выбор можно изменить в Настройки → Фильтры.")
            }
            .overlay {
                if appLock && (locked || phase != .active) {
                    LockView { Task { await unlock() } }
                }
            }
            .onChange(of: phase) { handleScenePhase($0) }
            .task {
                if appLock { await unlock() }
            }
            .task {
                enforceHistoryPreference()
            }
            .onChange(of: disableHistory) { handleHistoryPreference($0) }
            .onReceive(NotificationCenter.default.publisher(for: .chan24TabBarVisibilityChanged)) { notification in
                let hidden = autoHideTabBar && (notification.object as? Bool ?? false)
                tabBarHidden = tabBarStyle == "custom" ? hidden : false
                systemTabBarHidden = tabBarStyle == "system" ? hidden : false
            }
            .onChange(of: selectedTab) { _ in
                tabBarHidden = false
                systemTabBarHidden = false
            }
            .onChange(of: tabBarStyle) { _ in
                tabBarHidden = false
                systemTabBarHidden = false
            }
            .onChange(of: autoHideTabBar) { enabled in
                if !enabled {
                    tabBarHidden = false
                    systemTabBarHidden = false
                }
            }
            .onChange(of: hiddenTabs) { _ in
                ensureSelectedTabIsVisible()
            }
            .onChange(of: tabOrder) { _ in
                ensureSelectedTabIsVisible()
            }
            .onAppear {
                ensureSelectedTabIsVisible()
            }
            .task {
                API.shared.pruneThreadMetadata()
                await Task.detached(priority: .background) { DiskCache.pruneAll() }.value
            }
    }

    @ViewBuilder
    private var rootTabs: some View {
        if tabBarStyle == "system" {
            systemTabView
        } else {
            tabPages
        }
    }

    @ViewBuilder
    private var systemTabView: some View {
        let tabs = TabView(selection: systemTabSelection) {
            ForEach(orderedTabs) { tab in
                tabContent(for: tab)
                    // Each tab owns its own NavigationStack. Apply tab-bar visibility
                    // inside that stack so SwiftUI updates the actual hosting toolbar
                    // on both the legacy and the newer system tab-bar implementations.
                    .toolbar(systemTabBarHidden ? .hidden : .visible, for: .tabBar)
                    .toolbarBackground(readerAppearance.style == .modern ? AnyShapeStyle(.bar) : AnyShapeStyle(readerAppearance.palette.barSurface), for: .tabBar)
                    .toolbarBackground(.visible, for: .tabBar)
                    .toolbarColorScheme(readerAppearance.colorScheme, for: .tabBar)
                    .toolbarBackground(readerAppearance.style == .modern ? AnyShapeStyle(.bar) : AnyShapeStyle(readerAppearance.palette.barSurface), for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(readerAppearance.colorScheme, for: .navigationBar)
                    .environment(\.isActiveAppTab, selectedTab == tab)
                    .tabItem {
                        Label(tab.title, systemImage: tab.symbol)
                    }
                    .badge(tab == .bookmarks ? offlineDownloads.activeCount : 0)
                    .tag(tab)
            }
        }
        tabs
    }

    private var tabPages: some View {
        ZStack {
            ForEach(AppTab.allCases) { tab in
                RetainedTabContent(
                    isSelected: selectedTab == tab,
                    content: tabContent(for: tab),
                    customTabBar: tabBarStyle == "custom" ? AnyView(bottomTabBar) : nil
                )
                .id(tab)
            }
        }
        // Выбранная вкладка рендерится сразу; остальные загружаются при первом выборе.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomTabBar: some View {
        HStack(spacing: 0) {
            ForEach(orderedTabs) { tab in
                tabButton(for: tab)
            }
        }
        .padding(.horizontal, readerAppearance.metrics.tabBarHorizontalInset)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        // The safeAreaInset must reserve exactly the same height as the visible
        // controls. Keep the home-indicator area exclusively in the background below.
        .frame(height: readerAppearance.metrics.tabBarHeight)
        .background {
            Group {
                if readerAppearance.palette.usesMaterialBar {
                    Rectangle().fill(.ultraThinMaterial)
                } else {
                    readerAppearance.palette.barSurface
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(readerAppearance.palette.separator)
                .frame(height: readerAppearance.palette.borderWidth)
        }
        // Сохраняем место панели в safe area даже в скрытом состоянии:
        // контент не меняет высоту и не прыгает при прокрутке.
        .offset(y: tabBarHidden ? readerAppearance.metrics.tabBarHeight + 6 : 0)
        .opacity(tabBarHidden ? 0 : 1)
        .allowsHitTesting(!tabBarHidden)
        .accessibilityHidden(tabBarHidden)
        .animation(.easeInOut(duration: 0.22), value: tabBarHidden)
    }

    private func tabButton(for tab: AppTab) -> some View {
        Button {
            if selectedTab == tab {
                if reselectTabReturnsToRoot {
                    NotificationCenter.default.post(name: .chan24TabReselected, object: tab.rawValue)
                }
            } else {
                selectedTab = tab
            }
        } label: {
            VStack(spacing: readerAppearance.metrics.tabItemSpacing) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: tab.symbol)
                        .font(.system(size: readerAppearance.metrics.tabIconSize, weight: selectedTab == tab ? .semibold : .regular, design: readerAppearance.resolvedFontFamily.fontDesign))
                    if tab == .bookmarks && offlineDownloads.activeCount > 0 {
                        Text("\(offlineDownloads.activeCount)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.red, in: Circle())
                            .offset(x: 9, y: -7)
                    }
                }
                Text(tab.title)
                    .font(.system(size: readerAppearance.metrics.tabLabelSize, weight: selectedTab == tab ? .semibold : .regular, design: readerAppearance.resolvedFontFamily.fontDesign))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(selectedTab == tab ? readerAppearance.palette.accent : readerAppearance.palette.secondaryText)
            .frame(maxWidth: .infinity)
            .frame(height: readerAppearance.metrics.tabBarHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityHint(selectedTab == tab ? "Вернуться к началу раздела" : "Переключить вкладку")
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private func handleScenePhase(_ newPhase: ScenePhase) {
        if newPhase == .background {
            AppStore.flushPersistence()
            ReadStore.shared.flushAndWait()
            if appLock { locked = true }
        }
        if newPhase == .active && appLock && locked {
            Task { await unlock() }
        }
    }

    private func enforceHistoryPreference() {
        guard disableHistory else { return }
        AppStore.shared.history = []
        OpenThreadStore.shared.closeAll()
    }

    private func handleHistoryPreference(_ disabled: Bool) {
        guard disabled else { return }
        AppStore.shared.history = []
        OpenThreadStore.shared.closeAll()
        if selectedTab == .history {
            selectedTab = orderedTabs.first ?? .settings
        }
    }

    private func ensureSelectedTabIsVisible() {
        if !orderedTabs.contains(selectedTab) {
            selectedTab = orderedTabs.first ?? .settings
        }
    }

    private func unlock() async {
        guard !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        if await AppLock.authenticate(reason: "Разблокировать \(AppInfo.name)") {
            locked = false
        }
    }
}

private struct RetainedTabContent: View {
    @Environment(\.readerAppearance) private var appearance
    let isSelected: Bool
    let content: AnyView
    let customTabBar: AnyView?
    @State private var isLoaded = false

    private var pageContent: AnyView {
        if let customTabBar {
            return AnyView(
                content.safeAreaInset(edge: .bottom, spacing: 0) {
                    customTabBar
                }
            )
        } else {
            return content
        }
    }

    var body: some View {
        Group {
            if isSelected || isLoaded {
                pageContent
                    .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
                    .environment(\.isActiveAppTab, isSelected)
                    .opacity(isSelected ? 1 : 0)
                    .allowsHitTesting(isSelected)
                    .accessibilityHidden(!isSelected)
            }
        }
        .onAppear {
            if isSelected { isLoaded = true }
        }
        .onChange(of: isSelected) { selected in
            if selected { isLoaded = true }
        }
    }
}

private struct IsActiveAppTabKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var isActiveAppTab: Bool {
        get { self[IsActiveAppTabKey.self] }
        set { self[IsActiveAppTabKey.self] = newValue }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case boards, favorites, media, bookmarks, history, settings
    static let defaultOrder = "boards,favorites,media,bookmarks,history,settings"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .boards: return "Доски"
        case .favorites: return "Избранное"
        case .media: return "Медиа"
        case .bookmarks: return "Треды"
        case .history: return "История"
        case .settings: return "Настройки"
        }
    }
    var symbol: String {
        switch self {
        case .boards: return "square.grid.2x2.fill"
        case .favorites: return "star.fill"
        case .media: return "photo.on.rectangle.angled"
        case .bookmarks: return "text.book.closed.fill"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "slider.horizontal.3"
        }
    }
}
