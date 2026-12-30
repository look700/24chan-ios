import Foundation
import SwiftUI

struct MediaOrigin: Hashable, Sendable {
    let board: String
    let threadNumber: Int
    let threadTitle: String
    let postNumber: Int?
    let isDownloaded: Bool

    init(
        board: String,
        threadNumber: Int,
        threadTitle: String,
        postNumber: Int? = nil,
        isDownloaded: Bool = false
    ) {
        self.board = board
        self.threadNumber = threadNumber
        self.threadTitle = threadTitle
        self.postNumber = postNumber
        self.isDownloaded = isDownloaded
    }
}

struct SavedMediaRequest: Sendable {
    let file: MediaFile
    /// Канонический HTTPS URL используется для дедупликации и идентификатора.
    let remoteURL: URL
    /// Может быть HTTPS или локальной копией офлайн-архива.
    let sourceURL: URL
    let origin: MediaOrigin?
}

struct SavedMediaEntry: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let path: String
    let thumbnail: String
    let name: String
    let size: Int
    let width: Int
    let height: Int
    let duration: String
    let board: String?
    let threadNumber: Int?
    let threadTitle: String?
    let postNumber: Int?
    let isDownloaded: Bool
    let savedAt: Date
    /// Виртуальная папка «Скачанных» (nil — корень). Файл на диске не перемещается.
    var folderID: String? = nil
    /// Имя, заданное пользователем. Расширение берётся из `path`, оригинал не теряется.
    var customName: String? = nil

    var displayName: String { customName ?? name }

    var file: MediaFile {
        MediaFile(
            path: path,
            thumbnail: thumbnail,
            name: name,
            size: size,
            width: width,
            height: height,
            duration: duration
        )
    }

    var origin: MediaOrigin? {
        guard let board, let threadNumber else { return nil }
        return MediaOrigin(
            board: board,
            threadNumber: threadNumber,
            threadTitle: threadTitle ?? "",
            postNumber: postNumber,
            isDownloaded: isDownloaded
        )
    }

    var localURL: URL? {
        DiskCache.localURL("savedMedia", key: id, fileExtension: file.ext)
    }
}

struct SavedMediaBatchResult: Sendable {
    let saved: Int
    let alreadySaved: Int
    let failed: Int
}

struct SavedMediaFolder: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var parentID: String?
    let createdAt: Date
}

enum MediaLibraryStoragePolicy {
    static func includesDownloadedMedia(kind: MediaKind, hasArchiveEntry: Bool) -> Bool {
        kind != .other && hasArchiveEntry
    }

    static func includesCachedMedia(
        kind: MediaKind,
        hasOriginalCache: Bool,
        hasOfflineArchive: Bool
    ) -> Bool {
        // Миниатюра не считается скачанным оригиналом: иначе её можно было бы
        // открыть или сохранить как полноценный файл.
        kind == .image && hasOriginalCache && !hasOfflineArchive
    }

    static func isAlreadySaved(manifestEntryExists: Bool, storedFileExists: Bool) -> Bool {
        manifestEntryExists && storedFileExists
    }
}

enum SavedMediaError: LocalizedError {
    case privacyMode
    case storageWriteFailed

    var errorDescription: String? {
        switch self {
        case .privacyMode:
            return "Сохранение медиа отключено в режиме повышенной приватности."
        case .storageWriteFailed:
            return "Не удалось сохранить файл в медиатеку. Проверьте свободное место на устройстве."
        }
    }
}

@MainActor
final class SavedMediaStore: ObservableObject {
    static let shared = SavedMediaStore()

    @Published private(set) var entries: [SavedMediaEntry] = []
    @Published private(set) var folders: [SavedMediaFolder] = []

    private let storageKey = "savedMediaEntries.v1"
    private let foldersKey = "savedMediaFolders.v1"
    private var savingIDs = Set<String>()

    private init() {
        if let folderData = UserDefaults.standard.data(forKey: foldersKey),
           let savedFolders = try? JSONDecoder().decode([SavedMediaFolder].self, from: folderData) {
            folders = savedFolders
        }
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([SavedMediaEntry].self, from: data) else { return }
        entries = saved.sorted { $0.savedAt > $1.savedAt }
    }

    /// Сохраняет отдельную копию в защищённом постоянном хранилище.
    /// Повторное сохранение того же URL не создаёт дубликат и не скачивает файл заново.
    @discardableResult
    func save(_ request: SavedMediaRequest) async throws -> Bool {
        guard !PrivacyMode.isEnabled else { throw SavedMediaError.privacyMode }
        guard request.remoteURL.scheme?.lowercased() == "https",
              request.remoteURL.host != nil else { throw APIError.badURL }

        let id = request.remoteURL.absoluteString
        if MediaLibraryStoragePolicy.isAlreadySaved(
            manifestEntryExists: entries.contains(where: { $0.id == id }),
            storedFileExists: DiskCache.localURL("savedMedia", key: id, fileExtension: request.file.ext) != nil
        ) {
            return false
        }
        guard savingIDs.insert(id).inserted else { return false }
        defer { savingIDs.remove(id) }

        let temporaryURL = try await Downloader.downloadToTemp(
            request.sourceURL,
            fileName: request.file.name
        )
        defer {
            try? FileManager.default.removeItem(at: temporaryURL.deletingLastPathComponent())
        }

        try Task.checkCancellation()
        guard DiskCache.writeFile(
            "savedMedia",
            key: id,
            from: temporaryURL,
            fileExtension: request.file.ext
        ), let storedURL = DiskCache.localURL(
            "savedMedia",
            key: id,
            fileExtension: request.file.ext
        ) else {
            throw SavedMediaError.storageWriteFailed
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: storedURL.path)
        let byteCount = (attributes?[.size] as? NSNumber)?.intValue ?? max(0, request.file.size) * 1024
        let sizeKB = max(request.file.size, (byteCount + 1023) / 1024)
        let origin = request.origin
        let entry = SavedMediaEntry(
            id: id,
            path: request.remoteURL.absoluteString,
            thumbnail: request.file.thumbnail,
            name: request.file.name,
            size: sizeKB,
            width: request.file.width,
            height: request.file.height,
            duration: request.file.duration,
            board: origin?.board,
            threadNumber: origin?.threadNumber,
            threadTitle: origin?.threadTitle,
            postNumber: origin?.postNumber,
            isDownloaded: origin?.isDownloaded ?? false,
            savedAt: Date()
        )

        entries.removeAll { $0.id == id }
        entries.insert(entry, at: 0)
        persist()
        return true
    }

    /// Последовательная пакетная запись ограничивает одновременное потребление памяти
    /// и не запускает сотни сетевых загрузок при выборе большого количества файлов.
    func saveBatch(
        _ requests: [SavedMediaRequest],
        progress: @MainActor (Int, Int) -> Void
    ) async -> SavedMediaBatchResult {
        var seen = Set<String>()
        let unique = requests.filter { seen.insert($0.remoteURL.absoluteString).inserted }
        var saved = 0
        var alreadySaved = 0
        var failed = 0
        var completed = 0

        for request in unique {
            guard !Task.isCancelled else { break }
            do {
                if try await save(request) {
                    saved += 1
                } else {
                    alreadySaved += 1
                }
            } catch is CancellationError {
                break
            } catch {
                failed += 1
            }
            completed += 1
            progress(completed, unique.count)
        }

        return SavedMediaBatchResult(
            saved: saved,
            alreadySaved: alreadySaved,
            failed: failed
        )
    }

    func remove(_ entry: SavedMediaEntry) {
        DiskCache.remove("savedMedia", key: entry.id, fileExtension: entry.file.ext)
        entries.removeAll { $0.id == entry.id }
        persist()
    }

    /// Убирает из индекса только записи, у которых действительно пропал сохранённый файл.
    /// Проверка выполняется вне главного потока; режим приватности не трактуем как потерю файлов.
    func reconcileMissingFiles() async {
        guard !PrivacyMode.isEnabled else { return }
        let snapshot = entries
        let snapshotIDs = Set(snapshot.map(\.id))
        let available = await Task.detached(priority: .utility) {
            snapshot.filter {
                DiskCache.localURL("savedMedia", key: $0.id, fileExtension: $0.file.ext) != nil
            }
        }.value
        let availableIDs = Set(available.map(\.id))

        // Пока выполнялась проверка, пользователь мог добавить или удалить файл.
        // Сверяемся с актуальным массивом, чтобы не потерять новые записи и не воскресить удалённые.
        let reconciled = entries.filter { entry in
            guard snapshotIDs.contains(entry.id) else { return true }
            if availableIDs.contains(entry.id) { return true }
            return DiskCache.localURL("savedMedia", key: entry.id, fileExtension: entry.file.ext) != nil
        }
        guard reconciled.count != entries.count else { return }
        entries = reconciled
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func persistFolders() {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        UserDefaults.standard.set(data, forKey: foldersKey)
    }

    // MARK: Папки и операции с файлами

    func subfolders(in parent: String?) -> [SavedMediaFolder] {
        folders.filter { $0.parentID == parent }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func folder(_ id: String?) -> SavedMediaFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    /// Цепочка папок от корня до `id` (для «хлебных крошек»).
    func breadcrumbs(to id: String?) -> [SavedMediaFolder] {
        var chain: [SavedMediaFolder] = []
        var current = id
        var guardCount = 0
        while let value = current, let f = folder(value), guardCount < 32 {
            chain.insert(f, at: 0)
            current = f.parentID
            guardCount += 1
        }
        return chain
    }

    func entryCount(in folderID: String?) -> Int {
        entries.filter { $0.folderID == folderID }.count
    }

    /// Папка и все вложенные (чтобы не дать переместить папку саму в себя).
    func descendantIDs(of id: String) -> Set<String> {
        var result: Set<String> = [id]
        var queue = [id]
        while let next = queue.popLast() {
            for child in folders where child.parentID == next && result.insert(child.id).inserted {
                queue.append(child.id)
            }
        }
        return result
    }

    private func cleanName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        return String(trimmed.prefix(80))
    }

    private func uniqueFolderName(_ base: String, parent: String?, excluding: String? = nil) -> String {
        let taken = Set(folders.filter { $0.parentID == parent && $0.id != excluding }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    @discardableResult
    func createFolder(name: String, parent: String?) -> SavedMediaFolder? {
        let clean = cleanName(name)
        guard !clean.isEmpty else { return nil }
        let folder = SavedMediaFolder(
            id: UUID().uuidString,
            name: uniqueFolderName(clean, parent: parent),
            parentID: parent,
            createdAt: Date()
        )
        folders.append(folder)
        persistFolders()
        return folder
    }

    func renameFolder(_ id: String, to name: String) {
        let clean = cleanName(name)
        guard !clean.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = uniqueFolderName(clean, parent: folders[i].parentID, excluding: id)
        persistFolders()
    }

    /// Удаляет только папку: файлы и вложенные папки поднимаются на уровень выше.
    func deleteFolder(_ id: String) {
        guard let target = folders.first(where: { $0.id == id }) else { return }
        for i in entries.indices where entries[i].folderID == id {
            entries[i].folderID = target.parentID
        }
        for i in folders.indices where folders[i].parentID == id {
            folders[i].parentID = target.parentID
        }
        folders.removeAll { $0.id == id }
        persist()
        persistFolders()
    }

    func moveFolder(_ id: String, to parent: String?) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        if let parent, descendantIDs(of: id).contains(parent) { return }
        folders[i].parentID = parent
        folders[i].name = uniqueFolderName(folders[i].name, parent: parent, excluding: id)
        persistFolders()
    }

    func move(_ ids: Set<String>, to folderID: String?) {
        var changed = false
        for i in entries.indices where ids.contains(entries[i].id) && entries[i].folderID != folderID {
            entries[i].folderID = folderID
            changed = true
        }
        if changed { persist() }
    }

    func rename(_ id: String, to name: String) {
        let clean = cleanName(name)
        guard !clean.isEmpty, let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].customName = clean == entries[i].name ? nil : clean
        persist()
    }

    /// Настоящая копия: отдельный файл на диске и отдельная запись.
    @discardableResult
    func copy(_ ids: Set<String>, to folderID: String?) async -> Int {
        guard !PrivacyMode.isEnabled else { return 0 }
        let sources = entries.filter { ids.contains($0.id) }
        var created = 0
        for entry in sources {
            guard let source = entry.localURL else { continue }
            let newID = "copy-\(UUID().uuidString)"
            let ext = entry.file.ext
            let ok = await Task.detached(priority: .utility) {
                DiskCache.writeFile("savedMedia", key: newID, from: source, fileExtension: ext)
            }.value
            guard ok else { continue }
            var name = entry.customName
            if folderID == entry.folderID {
                let base = entry.displayName
                let stem = (base as NSString).deletingPathExtension
                let suffix = (base as NSString).pathExtension
                name = suffix.isEmpty ? "\(stem) (копия)" : "\(stem) (копия).\(suffix)"
            }
            let copy = SavedMediaEntry(
                id: newID,
                path: entry.path,
                thumbnail: entry.thumbnail,
                name: entry.name,
                size: entry.size,
                width: entry.width,
                height: entry.height,
                duration: entry.duration,
                board: entry.board,
                threadNumber: entry.threadNumber,
                threadTitle: entry.threadTitle,
                postNumber: entry.postNumber,
                isDownloaded: entry.isDownloaded,
                savedAt: Date(),
                folderID: folderID,
                customName: name
            )
            entries.insert(copy, at: 0)
            created += 1
        }
        if created > 0 { persist() }
        return created
    }
}
