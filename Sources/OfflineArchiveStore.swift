import SwiftUI

struct OfflineArchiveEntry: Codable, Hashable, Identifiable {
    let board: String
    let num: Int
    var title: String
    var archivedAt: Date
    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title, isOffline: true) }
}

/// Метаданные офлайн-архива; содержимое хранится отдельно в DiskCache.
final class OfflineArchiveStore: ObservableObject {
    static let shared = OfflineArchiveStore()
    @Published private(set) var entries: [OfflineArchiveEntry] = []
    private let key = "offlineArchiveEntries"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([OfflineArchiveEntry].self, from: data) {
            entries = saved.sorted { $0.archivedAt > $1.archivedAt }
        }
    }

    func add(_ ref: ThreadRef) {
        entries.removeAll { $0.id == "\(ref.board)/\(ref.num)" }
        entries.insert(
            OfflineArchiveEntry(board: ref.board, num: ref.num, title: ref.title, archivedAt: Date()),
            at: 0
        )
        persist()
    }

    func contains(_ entry: OfflineArchiveEntry) -> Bool {
        API.shared.cachedArchivedThread(board: entry.board, num: entry.num) != nil
    }

    /// Число уникальных вложений, которых не хватает в постоянном архиве.
    /// Некорректные пути тоже считаются проблемой, а не теряются через compactMap.
    func missingMediaCount(_ entry: OfflineArchiveEntry) -> Int? {
        guard let posts = API.shared.cachedArchivedThread(board: entry.board, num: entry.num) else { return nil }
        var checked = Set<String>()
        var missing = Set<String>()
        for file in posts.flatMap({ $0.files }) {
            for path in [file.path, file.thumbnail] where !path.isEmpty {
                guard let url = API.shared.url(path) else {
                    missing.insert("invalid:\(path)")
                    continue
                }
                let key = url.absoluteString
                guard checked.insert(key).inserted else { continue }
                if DiskCache.localURL("archiveMedia", key: key) == nil { missing.insert(key) }
            }
        }
        return missing.count
    }

    func remove(_ entry: OfflineArchiveEntry) {
        remove([entry])
    }

    /// Удаляет одну или несколько записей без чтения больших JSON-файлов на главном потоке.
    /// При пакетном удалении каждый оставшийся архив обходится только один раз.
    func remove(_ removedEntries: [OfflineArchiveEntry]) {
        guard !removedEntries.isEmpty else { return }
        let removedIDs = Set(removedEntries.map(\.id))
        entries.removeAll { removedIDs.contains($0.id) }

        let removed = removedEntries.map { (board: $0.board, num: $0.num) }
        let retained = entries.map { (board: $0.board, num: $0.num) }
        persist()

        Task.detached(priority: .utility) {
            var ownedMediaKeys = Set<String>()
            for item in removed {
                let cacheKey = API.shared.cacheStorageKey(
                    board: item.board,
                    resource: String(item.num)
                )
                // Сначала читаем список вложений, затем удаляем JSON архива.
                let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num) ?? []
                for file in posts.flatMap({ $0.files }) {
                    for path in [file.path, file.thumbnail] where !path.isEmpty {
                        if let url = API.shared.url(path) {
                            ownedMediaKeys.insert(url.absoluteString)
                        }
                    }
                }
                DiskCache.remove("archiveThreads", key: cacheKey)
            }

            var retainedMediaKeys = Set<String>()
            for item in retained {
                guard let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num) else {
                    continue
                }
                for file in posts.flatMap({ $0.files }) {
                    for path in [file.path, file.thumbnail] where !path.isEmpty {
                        if let url = API.shared.url(path) {
                            retainedMediaKeys.insert(url.absoluteString)
                        }
                    }
                }
            }

            for mediaKey in ownedMediaKeys.subtracting(retainedMediaKeys) {
                DiskCache.remove("archiveMedia", key: mediaKey)
            }
        }
    }

    func removeAll() {
        remove(entries)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Прогресс чтения: номер последнего просмотренного поста в каждом треде.
/// Не ObservableObject, чтобы прокрутка не перерисовывала интерфейс.