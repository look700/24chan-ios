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

    private let storageKey = "savedMediaEntries.v1"
    private var savingIDs = Set<String>()

    private init() {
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
}
