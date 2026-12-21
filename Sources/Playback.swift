import Foundation

/// Запоминает, где остановились на длинных видео (от минуты).
enum PlaybackMemory {
    private static let key = "playbackPositions"
    private static let minDuration = 60.0

    private static func all() -> [String: [Double]] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode([String: [Double]].self, from: d) else { return [:] }
        return v
    }

    private static func store(_ v: [String: [Double]]) {
        if let d = try? JSONEncoder().encode(v) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    /// Секунды, с которых продолжить просмотр.
    static func position(for url: URL) -> Double? {
        guard !PrivacyMode.isEnabled,
              let v = all()[url.absoluteString],
              let s = v.first, s > 1 else { return nil }
        return s
    }

    static func save(seconds: Double, duration: Double, for url: URL) {
        if PrivacyMode.isEnabled { return }
        var v = all()
        let k = url.absoluteString
        let tooShort = duration < minDuration
        let atEdge = seconds < 5 || seconds > duration - 5
        if tooShort || atEdge || !seconds.isFinite || !duration.isFinite {
            if v.removeValue(forKey: k) != nil { store(v) }
            return
        }
        v[k] = [seconds, Date().timeIntervalSince1970]
        // Удаляем по одному самому старому элементу без полной сортировки
        // словаря: обычное сохранение позиции остаётся линейным по размеру истории.
        while v.count > 200 {
            guard let oldestKey = v.min(by: {
                ($0.value.last ?? 0) < ($1.value.last ?? 0)
            })?.key else { break }
            v.removeValue(forKey: oldestKey)
        }
        store(v)
    }
}
