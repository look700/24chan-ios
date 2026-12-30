import SwiftUI
import AVFoundation

@main
struct Chan24App: App {
    init() {
        // Звук видео должен играть даже при выключенном беззвучном режиме
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        ThreadNotificationService.register()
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
    @AppStorage("appearanceStyle") private var appearanceStyle = ReaderStyle.dvach.rawValue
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
    @AppStorage("tabBarStyle") private var tabBarStyle = "custom"
    @AppStorage("autoHideTabBar") private var autoHideTabBar = true
    @State private var selectedTab: AppTab = .boards
    @State private var selectedSystemTab: AppTab = .boards
    @State private var visitedCustomTabs: Set<AppTab> = []
    @State private var showDownloads = false
    @State private var showThreadsHistoryMenu = false
    @AppStorage("systemThreadsHistorySection") private var systemThreadsHistorySection = "bookmarks"
    @State private var tabBarHidden = false
    @State private var systemTabBarHidden = false
    @ObservedObject private var downloadUI = OfflineDownloadManager.shared.ui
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

    private var customOrderedTabs: [AppTab] {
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

    private var systemOrderedTabs: [AppTab] {
        var result: [AppTab] = []
        for tab in customOrderedTabs {
            let destination: AppTab = tab == .history ? .bookmarks : tab
            if !result.contains(destination) { result.append(destination) }
        }
        return result
    }

    private var systemTabSelection: Binding<AppTab> {
        Binding(
            get: { selectedSystemTab },
            set: { nextTab in
                if nextTab == .bookmarks { showThreadsHistoryMenu = true }
                guard nextTab != selectedSystemTab else {
                    if nextTab != .bookmarks, #unavailable(iOS 18.0), reselectTabReturnsToRoot {
                        NotificationCenter.default.post(name: .chan24TabReselected, object: nextTab.rawValue)
                    }
                    return
                }
                selectedSystemTab = nextTab
            }
        )
    }

    private func tabContent(for tab: AppTab) -> AnyView {
        let content: AnyView
        switch tab {
        case .boards: content = AnyView(BoardsView())
        case .favorites: content = AnyView(FavoritesView())
        case .bookmarks: content = AnyView(OpenThreadsView())
        case .media: content = AnyView(MediaLibraryView())
        case .history: content = AnyView(HistoryView())
        case .settings: content = AnyView(SettingsView())
        }

        return content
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
            }
            .onChange(of: selectedSystemTab) { _ in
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

    private var rootTabs: some View {
        ZStack {
            systemTabView
                .overlay(alignment: .bottom) {
                    if tabBarStyle == "system" {
                        DownloadIndicator { showDownloads = true }
                            .padding(.bottom, 49)
                    }
                }
                .opacity(tabBarStyle == "system" ? 1 : 0)
                .allowsHitTesting(tabBarStyle == "system")
                .accessibilityHidden(tabBarStyle != "system")
            customTabView
                .opacity(tabBarStyle == "custom" ? 1 : 0)
                .allowsHitTesting(tabBarStyle == "custom")
                .accessibilityHidden(tabBarStyle != "custom")
        }
        .sheet(isPresented: $showDownloads) {
            NavigationStack {
                DownloadsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { showDownloads = false }
                        }
                    }
            }
            .environment(\.readerAppearance, readerAppearance)
        }
        .confirmationDialog("Треды и история", isPresented: $showThreadsHistoryMenu, titleVisibility: .visible) {
            Button("Треды") { systemThreadsHistorySection = "bookmarks" }
            Button("История") { systemThreadsHistorySection = "history" }
            Button("Отмена", role: .cancel) {}
        }
    }

    /// Both navigation trees remain mounted so changing bar style does not
    /// discard their NavigationStack state.
    private var systemTabView: some View {
        TabView(selection: systemTabSelection) {
            ForEach(systemOrderedTabs) { tab in
                systemTabContent(for: tab)
                    .toolbar(
                        tabBarStyle == "system" && !systemTabBarHidden ? .visible : .hidden,
                        for: .tabBar
                    )
                    .toolbarBackground(
                        readerAppearance.style == .modern
                            ? AnyShapeStyle(.bar)
                            : AnyShapeStyle(readerAppearance.palette.barSurface),
                        for: .tabBar
                    )
                    .toolbarBackground(
                        tabBarStyle == "system" ? .visible : .hidden,
                        for: .tabBar
                    )
                    .toolbarColorScheme(readerAppearance.colorScheme, for: .tabBar)
                    .toolbarBackground(
                        readerAppearance.style == .modern
                            ? AnyShapeStyle(.bar)
                            : AnyShapeStyle(readerAppearance.palette.barSurface),
                        for: .navigationBar
                    )
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(readerAppearance.colorScheme, for: .navigationBar)
                    .environment(\.isActiveAppTab, selectedSystemTab == tab)
                    .tabItem {
                        Label(tab == .bookmarks ? "Треды и история" : tab.title, systemImage: tab.symbol)
                    }
                    .badge(tab == .bookmarks ? downloadUI.activeIDs.count : 0)
                    .tag(tab)
            }
        }

    }

    private var customTabView: some View {
        // Tabs are created on first visit (not all six at launch) and then kept
        // alive, so NavigationStack state and scroll position are retained.
        // Панель — часть раскладки (VStack), а не safeAreaInset: содержимое вкладок
        // физически заканчивается над панелью и не может оказаться под ней.
        VStack(spacing: 0) {
            ZStack {
                ForEach(customOrderedTabs) { tab in
                    if visitedCustomTabs.contains(tab) || selectedTab == tab {
                        tabContent(for: tab)
                            .opacity(selectedTab == tab ? 1 : 0)
                            .allowsHitTesting(selectedTab == tab)
                            .accessibilityHidden(selectedTab != tab)
                            .environment(\.isActiveAppTab, selectedTab == tab)
                            .zIndex(selectedTab == tab ? 1 : 0)
                    }
                }
            }
            if tabBarStyle == "custom" {
                DownloadIndicator { showDownloads = true }
                    .opacity(tabBarHidden ? 0 : 1)
            }
            if tabBarStyle == "custom" {
                bottomTabBar
                    .frame(height: tabBarHidden ? 0 : readerAppearance.metrics.tabBarHeight, alignment: .top)
                    .animation(.easeInOut(duration: 0.22), value: tabBarHidden)
            }
        }
        .onAppear { visitedCustomTabs.insert(selectedTab) }
        .onChange(of: selectedTab) { visitedCustomTabs.insert($0) }
    }

    @ViewBuilder
    private func systemTabContent(for tab: AppTab) -> some View {
        if tab == .bookmarks {
            if systemThreadsHistorySection == "history" { HistoryView() }
            else { OpenThreadsView() }
        } else {
            tabContent(for: tab)
        }
    }

    private var bottomTabBar: some View {
        HStack(spacing: 0) {
            ForEach(customOrderedTabs) { tab in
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
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .overlay(readerAppearance.palette.barSurface.opacity(0.48))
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
        // При скрытии (автоскрытие при прокрутке) высота панели в раскладке
        // схлопывается — см. customTabView.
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
                Haptics.selection()
                selectedTab = tab
            }
        } label: {
            VStack(spacing: readerAppearance.metrics.tabItemSpacing) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: tab.symbol)
                        .font(.system(size: readerAppearance.metrics.tabIconSize, weight: selectedTab == tab ? .semibold : .regular, design: readerAppearance.resolvedFontFamily.fontDesign))
                        // Fixed icon height keeps all labels on one baseline.
                        .frame(height: readerAppearance.metrics.tabIconSize * 1.3)
                    if tab == .bookmarks && downloadUI.activeIDs.count > 0 {
                        Text("\(downloadUI.activeIDs.count)")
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
            ThreadNotificationService.scheduleNext()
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
            selectedTab = customOrderedTabs.first ?? .settings
        }
        if selectedSystemTab == .bookmarks && systemThreadsHistorySection == "history" {
            systemThreadsHistorySection = "bookmarks"
        }
    }

    private func ensureSelectedTabIsVisible() {
        if !customOrderedTabs.contains(selectedTab) {
            selectedTab = customOrderedTabs.first ?? .settings
        }
        if !systemOrderedTabs.contains(selectedSystemTab) {
            selectedSystemTab = systemOrderedTabs.first ?? .settings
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
