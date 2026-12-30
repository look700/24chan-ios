import SwiftUI
import Photos

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            // Файл нужен системному меню до завершения действия, затем удаляем
            // и сам файл, и созданную для него временную папку.
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum Downloader {
    /// Имя файла из URL не должно содержать компоненты пути или управляющие символы.
    private static func safeFileName(_ rawValue: String) -> String {
        let raw = rawValue.removingPercentEncoding ?? rawValue
        let cleaned = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- ()")).contains($0)
        }
        let name = String(String.UnicodeScalarView(cleaned))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty || name == "." || name == ".." ? "download" : String(name.prefix(180))
    }

    private static func safeFileName(for remote: URL) -> String {
        safeFileName(remote.lastPathComponent)
    }

    private static func safeFolder(_ value: String) -> String {
        let allowed = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_- ")).contains($0)
        }
        let result = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? "Загрузки" : String(result.prefix(80))
    }

    private static func validateRemote(_ remote: URL) throws {
        guard remote.scheme?.lowercased() == "https", remote.host != nil,
              remote.user == nil, remote.password == nil else { throw APIError.badURL }
    }

    /// Скачивает файл во временную папку и возвращает путь (для меню «Поделиться»).
    static func downloadToTemp(_ remote: URL, fileName: String? = nil) async throws -> URL {
        if !remote.isFileURL { try validateRemote(remote) }
        try Task.checkCancellation()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dest = dir.appendingPathComponent(fileName.map(safeFileName) ?? safeFileName(for: remote))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if remote.isFileURL {
                guard FileManager.default.fileExists(atPath: remote.path) else { throw APIError.empty }
                try FileManager.default.copyItem(at: remote, to: dest)
            } else {
                let (tmp, _) = try await API.shared.download(remote)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            return dest
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// Путь, по которому `saveToDocuments` кладёт файл (для подсчёта размера).
    static func documentsDestination(for remote: URL, folder: String, fileName: String? = nil) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("2ch", isDirectory: true)
            .appendingPathComponent(safeFolder(folder), isDirectory: true)
        return dir.appendingPathComponent(fileName.map(safeFileName) ?? safeFileName(for: remote))
    }

    /// Сохраняет файл в Documents/2ch/<папка>/ (видно в приложении «Файлы»).
    static func saveToDocuments(_ remote: URL, folder: String, fileName: String? = nil) async throws {
        try Task.checkCancellation()
        if !remote.isFileURL { try validateRemote(remote) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("2ch", isDirectory: true)
            .appendingPathComponent(safeFolder(folder), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(fileName.map(safeFileName) ?? safeFileName(for: remote))
        if FileManager.default.fileExists(atPath: dest.path) { return }

        if remote.isFileURL {
            guard FileManager.default.fileExists(atPath: remote.path) else { throw APIError.empty }
            try Task.checkCancellation()
            do {
                try FileManager.default.copyItem(at: remote, to: dest)
            } catch {
                if FileManager.default.fileExists(atPath: dest.path) { return }
                throw error
            }
            return
        }

        // URLSession's async download API propagates task cancellation to the
        // underlying URLSessionTask. Check again before moving the temp file so
        // a cancelled download can never be committed as a completed file.
        let (tmp, _) = try await API.shared.download(remote)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Task.checkCancellation()
        do {
            try FileManager.default.moveItem(at: tmp, to: dest)
        } catch {
            // Another concurrent download may have won the same filename.
            if FileManager.default.fileExists(atPath: dest.path) { return }
            throw error
        }
    }

    /// Пакетное сохранение с ограниченным числом одновременных загрузок.
    /// Прогресс вызывается на главном actor после завершения каждого файла.
    static func saveBatchToDocuments(
        _ remotes: [URL],
        folder: String,
        maxConcurrent: Int = 3,
        fileNames: [String]? = nil,
        progress: @MainActor (Int, Int) -> Void
    ) async -> (saved: Int, failed: Int) {
        guard !remotes.isEmpty, !Task.isCancelled else { return (0, 0) }

        // Один и тот же URL может встретиться в нескольких постах. Не скачиваем
        // его повторно и заранее делаем имена уникальными внутри пакета.
        var unique: [(offset: Int, url: URL)] = []
        var seenURLs = Set<String>()
        for (offset, remote) in remotes.enumerated() {
            if seenURLs.insert(remote.absoluteString).inserted {
                unique.append((offset, remote))
            }
        }
        var namesByIndex: [Int: String] = [:]
        var usedNames = Set<String>()
        for item in unique {
            let raw = fileNames.flatMap { item.offset < $0.count ? $0[item.offset] : nil }
                ?? safeFileName(for: item.url)
            let safe = safeFileName(raw)
            let ext = (safe as NSString).pathExtension
            let stem = (safe as NSString).deletingPathExtension
            var candidate = safe
            var suffix = 2
            while !usedNames.insert(candidate.lowercased()).inserted {
                candidate = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                suffix += 1
            }
            namesByIndex[item.offset] = candidate
        }

        var saved = 0
        var failed = 0
        var iterator = unique.makeIterator()
        let limit = min(max(1, maxConcurrent), unique.count)

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<limit {
                guard let item = iterator.next() else { break }
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let name = namesByIndex[item.offset]
                        try await Self.saveToDocuments(item.url, folder: folder, fileName: name)
                        return true
                    } catch {
                        return false
                    }
                }
            }

            while let succeeded = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }

                if succeeded { saved += 1 } else { failed += 1 }
                await progress(saved + failed, unique.count)

                if let item = iterator.next() {
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            let name = namesByIndex[item.offset]
                            try await Self.saveToDocuments(item.url, folder: folder, fileName: name)
                            return true
                        } catch {
                            return false
                        }
                    }
                }
            }
        }

        return (saved, failed)
    }

    /// Скачивает файл и кладёт его в Фото (картинка, GIF или видео).
    static func saveToPhotos(_ remote: URL, kind: MediaKind, fileName: String? = nil) async throws {
        try Task.checkCancellation()
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }

        let local = try await downloadToTemp(remote, fileName: fileName)
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        try Task.checkCancellation()

        try await PHPhotoLibrary.shared().performChanges {
            switch kind {
            case .video, .vlc:
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: local)
            case .gif:
                _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: local)
            default:
                if let img = UIImage(contentsOfFile: local.path) {
                    _ = PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
            }
        }
    }
}

enum SaveError: LocalizedError {
    case denied

    var errorDescription: String? {
        "Нет доступа к Фото. Разрешите добавление в Настройки → \(AppInfo.name) → Фото."
    }
}
