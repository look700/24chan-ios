import UIKit

/// Лёгкая тактильная отдача для ключевых действий. Выключается в
/// Настройки → Приватность и поведение → «Тактильный отклик» (по умолчанию включено).
/// Намеренно мало: только переключение вкладки, закладка и результат отправки поста.
enum Haptics {
    static let key = "hapticsEnabled"

    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// Тихий «тик»: смена вкладки, выбор.
    static func selection() {
        guard isEnabled else { return }
        DispatchQueue.main.async { UISelectionFeedbackGenerator().selectionChanged() }
    }

    /// Мягкое касание: добавление/снятие закладки.
    static func light() {
        guard isEnabled else { return }
        DispatchQueue.main.async { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    static func success() {
        guard isEnabled else { return }
        DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    static func error() {
        guard isEnabled else { return }
        DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    }
}
