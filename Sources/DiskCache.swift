import Foundation
import CryptoKit

/// Общий переключатель приватности для локального хранения и повторного использования данных.
enum PrivacyMode {
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "paranoia")
    }
}

/// Кэш медиа остаётся в Caches, а снимки каталогов/тредов/досок
/// хранятся в Application Support, чтобы iOS не удаляла их при нехватке места.
enum DiskCache {
    private static let bucketLimits = [
        "img": 400 * 1024 * 1024,
        "threads": 60 * 1024 * 1024,
        "archiveThreads": 500 * 1024 * 1024,
        "archiveMedia": 1024 * 1024 * 1024,
        "catalog": 30 * 1024 * 1024,
        "boards": 2 * 1024 * 1024
    ]
    static let persistentBuckets: Set<String> = ["boards", "catalog", "threads", "archiveThreads", "archiveMedia", "savedMedia"]
    private static let protectedOfflineBuckets: Set<String> = ["archiveThreads", "archiveMedia", "savedMedia"]

    static func isClearableOfflineBucket(_ bucket: String) -> Bool {
        !protectedOfflineBuckets.contains(bucket)
    }
    static let pruneInterval = 16
    private static let maintenanceLock = NSLock()
    private static let folderLock = NSLock()
    private static let pruneLock = NSLock()
    // Координирует очистку с записями: очистка не должна удалить каталог
    // между вычислением пути и атомарной записью нового файла.
    private static let clearLock = NSLock()
    private static var createdFolders: Set<String> = []
    private static let offlineRootLock = NSLock()
    private static var offlineRootReady = false
    private static var writesSincePrune: [String: Int] = [:]

    static func shouldPrune(writeCount: Int) -> Bool {
        writeCount >= pruneInterval
    }

    private static let cacheRoot: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("reader2ch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let offlineRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("reader2ch/Offline", isDirectory: true)
    }()

    /// Вызывается и после очистки: заново созданная папка тоже должна быть
    /// исключена из резервного копирования iCloud/iTunes.
    private static func ensureOfflineRoot() {
        offlineRootLock.lock()
        defer { offlineRootLock.unlock() }
        // Создание каталога и установка backup-флага — одноразовая операция.
        // Раньше она выполнялась при каждом чтении любого офлайн-файла.
        guard !offlineRootReady else { return }
        do {
            try FileManager.default.createDirectory(at: offlineRoot, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = offlineRoot
            try mutableURL.setResourceValues(values)
            offlineRootReady = true
        } catch {
            // При временной ошибке повторим настройку при следующем обращении.
        }
    }

    static var persistentStorageExcludedFromBackup: Bool {
        ensureOfflineRoot()
        let values = try? offlineRoot.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup == true
    }

    private static func root(for bucket: String) -> URL {
        persistentBuckets.contains(bucket) ? offlineRoot : cacheRoot
    }

    private static func folder(_ bucket: String) -> URL {
        if persistentBuckets.contains(bucket) { ensureOfflineRoot() }
        let d = root(for: bucket).appendingPathComponent(bucket, isDirectory: true)
        folderLock.lock()
        defer { folderLock.unlock() }
        if !createdFolders.contains(bucket) {
            do {
                try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                createdFolders.insert(bucket)
            } catch {
                // Не кэшируем ошибку: следующая операция попробует снова.
            }
        }
        return d
    }

    private static func fileName(_ key: String, fileExtension: String? = nil) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let base = digest.map { String(format: "%02x", $0) }.joined()
        let suffix = (fileExtension ?? "").lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        let ext = String(String.UnicodeScalarView(suffix.prefix(12)))
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    static func read(_ bucket: String, key: String, allowPrivacyRead: Bool = false) -> Data? {
        // Обычное чтение отключено в режиме паранойи. Разрешение нужно только
        // внутренней очистке, чтобы удалить медиа, связанные с архивными JSON.
        guard allowPrivacyRead || !PrivacyMode.isEnabled else { return nil }
        let name = fileName(key)
        let url = folder(bucket).appendingPathComponent(name)
        if isNonEmptyRegularFile(at: url),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           !data.isEmpty {
            return data
        }
        if isZeroByteRegularFile(at: url) { try? FileManager.default.removeItem(at: url) }

        // Однократно переносим старые снимки из Caches в постоянное хранилище,
        // чтобы обновление приложения не уничтожало уже накопленные офлайн-копии.
        guard persistentBuckets.contains(bucket) else { return nil }
        let legacyURL = cacheRoot.appendingPathComponent(bucket, isDirectory: true)
            .appendingPathComponent(name)
        guard isNonEmptyRegularFile(at: legacyURL),
              let legacyData = try? Data(contentsOf: legacyURL, options: .mappedIfSafe),
              !legacyData.isEmpty else {
            if isZeroByteRegularFile(at: legacyURL) { try? FileManager.default.removeItem(at: legacyURL) }
            return nil
        }
        write(bucket, key: key, data: legacyData)
        return legacyData
    }

    @discardableResult
    static func write(_ bucket: String, key: String, data: Data) -> Bool {
        guard !PrivacyMode.isEnabled else { return false }

        clearLock.lock()
        let url = folder(bucket).appendingPathComponent(fileName(key))
        let didWrite: Bool
        do {
            try data.write(to: url, options: .atomic)
            didWrite = true
        } catch {
            didWrite = false
        }
        clearLock.unlock()
        guard didWrite else { return false }

        guard let maxBytes = bucketLimits[bucket] else { return true }
        maintenanceLock.lock()
        let count = (writesSincePrune[bucket] ?? 0) + 1
        let needsPrune = shouldPrune(writeCount: count)
        writesSincePrune[bucket] = needsPrune ? 0 : count
        maintenanceLock.unlock()

        // Не сканируем каталог после каждой миниатюры, но и не ждём
        // следующего запуска приложения для соблюдения лимита кэша.
        if needsPrune { prune(bucket, maxBytes: maxBytes) }
        return true
    }

    /// Сохраняет файл в кэш без загрузки всего содержимого в RAM.
    /// По умолчанию копирует источник: он может принадлежать постоянному офлайн-архиву.
    /// Перемещение разрешено только для временных файлов, которыми владеет вызывающий код.
    @discardableResult
    static func writeFile(
        _ bucket: String,
        key: String,
        from sourceURL: URL,
        fileExtension: String? = nil,
        moveSource: Bool = false
    ) -> Bool {
        guard !PrivacyMode.isEnabled,
              isNonEmptyRegularFile(at: sourceURL) else { return false }

        clearLock.lock()
        let directory = folder(bucket)
        let destination = directory.appendingPathComponent(fileName(key, fileExtension: fileExtension))
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        var didWrite = false
        do {
            if moveSource {
                // Временные загрузки можно переместить без лишнего копирования.
                do {
                    try FileManager.default.moveItem(at: sourceURL, to: temporary)
                } catch {
                    try FileManager.default.copyItem(at: sourceURL, to: temporary)
                }
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: temporary)
            }
            if isNonEmptyRegularFile(at: destination) {
                try? FileManager.default.removeItem(at: temporary)
                didWrite = true
            } else {
                // Старый нулевой или повреждённый файл не должен блокировать замену.
                try? FileManager.default.removeItem(at: destination)
                do {
                    try FileManager.default.moveItem(at: temporary, to: destination)
                    didWrite = true
                } catch {
                    // Параллельная загрузка могла первой сохранить тот же URL.
                    if isNonEmptyRegularFile(at: destination) {
                        try? FileManager.default.removeItem(at: temporary)
                        didWrite = true
                    } else {
                        throw error
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
        }
        clearLock.unlock()

        guard didWrite else { return false }
        guard let maxBytes = bucketLimits[bucket] else { return true }
        maintenanceLock.lock()
        let count = (writesSincePrune[bucket] ?? 0) + 1
        let needsPrune = shouldPrune(writeCount: count)
        writesSincePrune[bucket] = needsPrune ? 0 : count
        maintenanceLock.unlock()
        if needsPrune { prune(bucket, maxBytes: maxBytes) }
        return true
    }

    private static func isZeroByteRegularFile(at url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return false }
        return size.int64Value == 0
    }

    /// Файл кэша считается пригодным только если это обычный файл с содержимым.
    static func isNonEmptyRegularFile(at url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    static func localURL(_ bucket: String, key: String, fileExtension: String? = nil) -> URL? {
        guard !PrivacyMode.isEnabled else { return nil }
        let url = folder(bucket).appendingPathComponent(fileName(key, fileExtension: fileExtension))
        return isNonEmptyRegularFile(at: url) ? url : nil
    }

    static func remove(_ bucket: String, key: String, fileExtension: String? = nil) {
        clearLock.lock()
        let name = fileName(key)
        let url = folder(bucket).appendingPathComponent(fileName(key, fileExtension: fileExtension))
        try? FileManager.default.removeItem(at: url)
        // Удаляем и старую копию из Caches: иначе следующий read() может
        // импортировать её обратно после того, как пользователь удалил архив.
        if persistentBuckets.contains(bucket) {
            let legacyURL = cacheRoot.appendingPathComponent(bucket, isDirectory: true)
                .appendingPathComponent(name)
            try? FileManager.default.removeItem(at: legacyURL)
        }
        clearLock.unlock()
    }

    static func hasFiles(in bucket: String) -> Bool {
        clearLock.lock()
        defer { clearLock.unlock() }
        let directories = [
            folder(bucket),
            cacheRoot.appendingPathComponent(bucket, isDirectory: true)
        ]
        return directories.contains { directory in
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { return false }
            return !files.isEmpty
        }
    }

    /// Удаляет только файлы archiveMedia, на которые больше не ссылаются
    /// проверенные архивы. Вызывающая сторона обязана дождаться завершения загрузок.
    static func removeUnreferencedFiles(
        _ bucket: String,
        keeping keys: Set<String>,
        retainedArchivesReadable: Bool
    ) {
        guard bucket == "archiveMedia", retainedArchivesReadable else { return }
        let retainedNames = Set(keys.map { fileName($0) })
        clearLock.lock()
        defer { clearLock.unlock() }

        let directories = [
            folder(bucket),
            cacheRoot.appendingPathComponent(bucket, isDirectory: true)
        ]
        for directory in directories {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }
            let existingNames = Set(files.map(\.lastPathComponent))
            let unusedNames = existingNames.subtracting(retainedNames)
            for name in unusedNames {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    static func clear() {
        clearLock.lock()
        defer { clearLock.unlock() }
        ensureOfflineRoot()
        folderLock.lock()
        defer { folderLock.unlock() }
        try? FileManager.default.removeItem(at: cacheRoot)
        // Явно сохранённые пользователем архивы не затрагиваем.
        if let items = try? FileManager.default.contentsOfDirectory(at: offlineRoot, includingPropertiesForKeys: nil) {
            for item in items where isClearableOfflineBucket(item.lastPathComponent) {
                try? FileManager.default.removeItem(at: item)
            }
        }
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        createdFolders.removeAll()
        maintenanceLock.lock()
        writesSincePrune.removeAll()
        maintenanceLock.unlock()
    }


    /// Очищает только известные временные/перестраиваемые разделы.
    /// Постоянные офлайн-архивы намеренно исключены из белого списка.
    @discardableResult
    static func clearCacheBucket(_ bucket: String) -> Bool {
        let clearableBuckets: Set<String> = ["img", "threads", "catalog", "boards"]
        guard clearableBuckets.contains(bucket) else { return false }

        clearLock.lock()
        defer { clearLock.unlock() }
        if persistentBuckets.contains(bucket) { ensureOfflineRoot() }

        let directory = root(for: bucket).appendingPathComponent(bucket, isDirectory: true)
        folderLock.lock()
        defer { folderLock.unlock() }

        do {
            // Отсутствующий каталог — уже очищенное состояние, а не ошибка.
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            createdFolders.insert(bucket)
            maintenanceLock.lock()
            writesSincePrune[bucket] = 0
            maintenanceLock.unlock()
            return true
        } catch {
            createdFolders.remove(bucket)
            return false
        }
    }

    /// Свободное место на устройстве, доступное приложению для важных данных.
    static func availableCapacityBytes() -> Int? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: offlineRoot.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.intValue
    }

    /// Размер отдельной папки хранилища в байтах.
    static func bucketSize(_ bucket: String) -> Int {
        let fm = FileManager.default
        let dir = folder(bucket)
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    /// Размер временного и постоянного офлайн-кэша в байтах.
    static func totalSize() -> Int {
        let fm = FileManager.default
        return [cacheRoot, offlineRoot].reduce(into: 0) { total, root in
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return }
            for case let url as URL in en {
                total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
        }
    }

    /// Размер данных, которые удалит кнопка «Очистить кэш» (без постоянных архивов).
    static func clearableSize() -> Int {
        let fm = FileManager.default
        var roots = [cacheRoot]
        if let items = try? fm.contentsOfDirectory(at: offlineRoot, includingPropertiesForKeys: nil) {
            roots.append(contentsOf: items.filter {
                isClearableOfflineBucket($0.lastPathComponent)
            })
        }
        return roots.reduce(into: 0) { total, root in
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return }
            for case let url as URL in enumerator {
                total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
        }
    }

    /// Удаляет самые старые файлы, если папка раздулась.
    static func prune(_ bucket: String, maxBytes: Int) {
        // Явно сохранённые пользователем архивы нельзя удалять автоматически:
        // иначе в списке останется запись, но тред окажется неполным.
        guard bucket != "archiveThreads", bucket != "archiveMedia" else { return }
        pruneLock.lock()
        defer { pruneLock.unlock() }
        // Очистка и pruning не должны одновременно обходить/удалять один каталог.
        clearLock.lock()
        defer { clearLock.unlock() }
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
        for (bucket, maxBytes) in bucketLimits {
            prune(bucket, maxBytes: maxBytes)
        }
    }

    static func sizeText(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1 ? String(format: "%.1f МБ", mb) : String(format: "%.0f КБ", Double(bytes) / 1024)
    }
}
