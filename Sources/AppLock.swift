import SwiftUI
import LocalAuthentication

/// Проверка Face ID / Touch ID. Если биометрия недоступна, система предложит код-пароль.
enum AppLock {
    static func authenticate(reason: String) async -> Bool {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
        let ok = try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        return ok ?? false
    }
}

/// Экран-заглушка, закрывающий приложение, пока оно заблокировано.
struct LockView: View {
    @Environment(\.readerAppearance) private var appearance
    let unlock: () -> Void

    var body: some View {
        ZStack {
            appearance.palette.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(appearance.palette.accent)
                Text("\(AppInfo.name) заблокирован")
                    .font(.headline)
                    .foregroundStyle(appearance.palette.primaryText)
                Button("Разблокировать", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .tint(appearance.palette.accent)
            }
        }
    }
}
