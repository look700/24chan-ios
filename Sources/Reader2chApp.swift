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

    var body: some View {
        TabView {
            BoardsView()
                .tabItem { Label("Доски", systemImage: "square.grid.2x2.fill") }
            FavoritesView()
                .tabItem { Label("Избранное", systemImage: "star.fill") }
            OpenThreadsView()
                .tabItem { Label("Закладки", systemImage: "bookmark.fill") }
            HistoryView()
                .tabItem { Label("История", systemImage: "clock.arrow.circlepath") }
            SettingsView()
                .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }
        }
        .tint(Color(red: 0.30, green: 0.52, blue: 0.94))
        .toolbarBackground(.ultraThinMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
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
