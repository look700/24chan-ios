import SwiftUI

struct OfflineArchiveEntry: Codable, Hashable, Identifiable {
    let board: String
    let num: Int
    var title: String
    var archivedAt: Date
    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title, isOffline: true) }
}

/// Решения по очистке архива вынесены в чистую функцию, чтобы отдельно проверять
/// сохранность вложений, которые используются несколькими офлайн-тредами.
enum OfflineArchiveCleanup {
    /// Удалять вложения можно только когда удалось проверить все оставшиеся архивы.
    /// При неизвестных ссылках безопаснее оставить лишний файл, чем повредить другой архив.
    static func unusedMediaKeys(
        owned: Set<String>,
        retained: Set<String>,
        retainedArchivesReadable: Bool = true
    ) -> Set<String> {
        guard retainedArchivesReadable else { return [] }
        return owned.subtracting(retained)
    }
}

/// Метаданные офлайн-архива; содержимое хранится отдельно в DiskCache.
@MainActor
final class OfflineArchiveStore: ObservableObject {
    static let shared = OfflineArchiveStore()
    @Published private(set) var entries: [OfflineArchiveEntry] = []
    private let key = "offlineArchiveEntries"
    private var cleanupTask: Task<Void, Never>?
    private var cleanupGeneration: UInt64 = 0

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([OfflineArchiveEntry].self, from: data) {
            entries = saved.sorted { $0.archivedAt > $1.archivedAt }
        }
    }

    /// Новая загрузка должна дождаться удаления старых файлов, иначе очистка
    /// предыдущей копии может удалить только что записанные общие вложения.
    func waitForPendingCleanup() async {
        // Actor reentrancy means another removal may enqueue cleanup while this
        // method is suspended. Keep waiting until the observed generation is stable.
        while true {
            let generation = cleanupGeneration
            let pending = cleanupTask
            await pending?.value
            if generation == cleanupGeneration { return }
        }
    }

    /// Полная сверка выполняется только после завершения всех загрузок:
    /// незавершённые файлы могут понадобиться для восстановления скачивания.
    func cleanupOrphanedArchiveMedia() {
        let archives = entries.map { (board: $0.board, num: $0.num) }
        let previousCleanup = cleanupTask
        cleanupGeneration &+= 1
        cleanupTask = Task.detached(priority: .utility) {
            await previousCleanup?.value
            // Если метаданные списка потеряны, но файлы archiveThreads ещё есть,
            // нельзя считать все медиа бесхозными.
            if archives.isEmpty, DiskCache.hasFiles(in: "archiveThreads") { return }
            var retainedMediaKeys = Set<String>()
            var retainedArchivesReadable = true
            for archive in archives {
                guard let posts = API.shared.cachedArchivedThread(
                    board: archive.board,
                    num: archive.num,
                    allowPrivacyRead: true
                ) else {
                    retainedArchivesReadable = false
                    break
                }
                for file in posts.flatMap({ $0.files }) {
                    for path in [file.path, file.thumbnail] where !path.isEmpty {
                        guard let url = API.shared.url(path) else {
                            retainedArchivesReadable = false
                            break
                        }
                        retainedMediaKeys.insert(url.absoluteString)
                    }
                    if !retainedArchivesReadable { break }
                }
                if !retainedArchivesReadable { break }
            }
            DiskCache.removeUnreferencedFiles(
                "archiveMedia",
                keeping: retainedMediaKeys,
                retainedArchivesReadable: retainedArchivesReadable
            )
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
            guard !file.path.isEmpty, let url = API.shared.url(file.path) else {
                missing.insert("invalid:\(file.path)")
                continue
            }
            let key = url.absoluteString
            guard checked.insert(key).inserted else { continue }
            if DiskCache.localURL("archiveMedia", key: key) == nil { missing.insert(key) }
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

        let previousCleanup = cleanupTask
        cleanupGeneration &+= 1
        cleanupTask = Task.detached(priority: .utility) {
            // Очистки выполняются строго последовательно: две быстрые операции
            // удаления не должны одновременно вычислять разные наборы владельцев.
            await previousCleanup?.value

            var ownedMediaKeys = Set<String>()
            for item in removed {
                let cacheKey = API.shared.cacheStorageKey(
                    board: item.board,
                    resource: String(item.num)
                )
                // Сначала читаем список вложений, затем удаляем JSON архива.
                let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num, allowPrivacyRead: true) ?? []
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
            var retainedArchivesReadable = true
            for item in retained {
                guard let posts = API.shared.cachedArchivedThread(board: item.board, num: item.num, allowPrivacyRead: true) else {
                    retainedArchivesReadable = false
                    break
                }
                for file in posts.flatMap({ $0.files }) {
                    for path in [file.path, file.thumbnail] where !path.isEmpty {
                        guard let url = API.shared.url(path) else {
                            retainedArchivesReadable = false
                            continue
                        }
                        retainedMediaKeys.insert(url.absoluteString)
                    }
                }
            }

            for mediaKey in OfflineArchiveCleanup.unusedMediaKeys(
                owned: ownedMediaKeys,
                retained: retainedMediaKeys,
                retainedArchivesReadable: retainedArchivesReadable
            ) {
                DiskCache.remove("archiveMedia", key: mediaKey)
            }
        }
    }

    func removeAll() {
        remove(entries)
    }

    func removeAllAndWait() async {
        remove(entries)
        await waitForPendingCleanup()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Прогресс чтения: номер последнего просмотренного поста в каждом треде.
/// Не ObservableObject, чтобы прокрутка не перерисовывала интерфейс.