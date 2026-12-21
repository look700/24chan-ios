import Foundation
import CryptoKit

/// Общий переключатель приватности для локального хранения и повторного использования данных.
enum PrivacyMode {
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "paranoia")
    }
}

/// Простой кэш на диске (папка Caches): миниатюры, картинки, копии тредов и каталогов.
enum DiskCache {
    private static let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("reader2ch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func folder(_ bucket: String) -> URL {
        let d = root.appendingPathComponent(bucket, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func fileName(_ key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ bucket: String, key: String) -> Data? {
        // Не используем ранее сохранённые данные в режиме паранойи.
        guard !PrivacyMode.isEnabled else { return nil }
        let url = folder(bucket).appendingPathComponent(fileName(key))
        return try? Data(contentsOf: url)
    }

    static func write(_ bucket: String, key: String, data: Data) {
        guard !PrivacyMode.isEnabled else { return }
        let url = folder(bucket).appendingPathComponent(fileName(key))
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Размер всего кэша в байтах.
    static func totalSize() -> Int {
        var total = 0
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        for case let url as URL in en {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    /// Удаляет самые старые файлы, если папка раздулась.
    static func prune(_ bucket: String, maxBytes: Int) {
        let fm = FileManager.default
        let dir = folder(bucket)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }

        var items: [(url: URL, date: Date, size: Int)] = []
        var total = 0
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let size = v?.fileSize ?? 0
            items.append((u, v?.contentModificationDate ?? Date.distantPast, size))
            total += size
        }
        guard total > maxBytes else { return }

        items.sort { $0.date < $1.date }
        let target = maxBytes * 8 / 10
        for item in items {
            if total <= target { break }
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    static func pruneAll() {
        prune("img", maxBytes: 400 * 1024 * 1024)
        prune("threads", maxBytes: 60 * 1024 * 1024)
        prune("catalog", maxBytes: 30 * 1024 * 1024)
    }

    static func sizeText(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1 ? String(format: "%.1f МБ", mb) : String(format: "%.0f КБ", Double(bytes) / 1024)
    }
}
