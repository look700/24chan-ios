import SwiftUI
import AVFoundation

@main
struct Reader2chApp: App {
    init() {
        // Миграция старой настройки: приложение теперь работает только с 2ch.su.
        UserDefaults.standard.removeObject(forKey: "host")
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
    @AppStorage("fontStep") private var fontStep = 2
    @AppStorage("appLock") private var appLock = false
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("ageChoiceMade") private var ageChoiceMade = false
    @AppStorage("disableAnimations") private var noAnimations = false
    @AppStorage("disableHistory") private var disableHistory = false
    @AppStorage("tabOrder") private var tabOrder = AppTab.defaultOrder
    @AppStorage("hiddenTabs") private var hiddenTabs = ""
    @State private var selectedTab: AppTab = .boards
    @State private var tabBarHidden = false
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @Environment(\.scenePhase) private var phase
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
        ZStack {
            ForEach(AppTab.allCases) { tab in
                RetainedTabContent(isSelected: selectedTab == tab, content: tabContent(for: tab))
                    .id(tab)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !tabBarHidden {
                HStack(spacing: 0) {
                    ForEach(orderedTabs) { tab in
                        Button {
                            selectedTab = tab
                        } label: {
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: tab.symbol)
                                        .font(.system(size: 18, weight: selectedTab == tab ? .semibold : .regular))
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
                                    .font(.system(size: 10, weight: selectedTab == tab ? .semibold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.title)
                        .accessibilityHint("Переключить вкладку")
                        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 3)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) { Divider().opacity(0.6) }
            }
            .animation(.easeInOut(duration: 0.22), value: tabBarHidden)
        }
        .tint(Color(red: 0.30, green: 0.52, blue: 0.94))
        .dynamicTypeSize(RootView.sizes[min(max(fontStep, 0), 6)])
        .preferredColorScheme(scheme)
        .transaction { t in
            if noAnimations {
                t.animation = nil
                t.disablesAnimations = true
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
            Text("Некоторые доски содержат материалы для взрослых. Показывать их в списке досок? Выбор можно изменить в Настройках → Фильтры.")
        }
        .overlay {
            if appLock && (locked || phase != .active) {
                LockView { Task { await unlock() } }
            }
        }
        .onChange(of: phase) { newPhase in
            if newPhase == .background {
                // Сбрасываем отложенные данные до приостановки приложения.
                AppStore.flushPersistence()
                ReadStore.shared.flushAndWait()
                if appLock { locked = true }
            }
            if newPhase == .active && appLock && locked { Task { await unlock() } }
        }
        .task {
            if appLock { await unlock() }
        }
        .task {
            if disableHistory {
                AppStore.shared.history = []
                OpenThreadStore.shared.closeAll()
            }
        }
        .onChange(of: disableHistory) { disabled in
            if disabled {
                AppStore.shared.history = []
                OpenThreadStore.shared.closeAll()
                if selectedTab == .history { selectedTab = orderedTabs.first ?? .settings }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reader2chTabBarVisibilityChanged)) { notification in
            tabBarHidden = notification.object as? Bool ?? false
        }
        .onChange(of: selectedTab) { _ in
            tabBarHidden = false
        }
        .onChange(of: hiddenTabs) { _ in
            if !orderedTabs.contains(selectedTab) {
                selectedTab = orderedTabs.first ?? .settings
            }
        }
        .onChange(of: tabOrder) { _ in
            if !orderedTabs.contains(selectedTab) {
                selectedTab = orderedTabs.first ?? .settings
            }
        }
        .onAppear {
            if !orderedTabs.contains(selectedTab) {
                selectedTab = orderedTabs.first ?? .settings
            }
        }
        .task {
            await Task.detached(priority: .background) { DiskCache.pruneAll() }.value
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
    let isSelected: Bool
    let content: AnyView
    @State private var isLoaded = false

    var body: some View {
        Group {
            if isLoaded {
                content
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
