import Foundation
import UIKit

// MARK: - Модели

struct CaptchaStep {
    var image: UIImage?
    var keyboard: [UIImage]
}

enum CaptchaResult {
    case step(CaptchaStep)
    case success(String)
}

struct PostingError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Результат именно POST-запроса. Отправка не повторяется автоматически:
/// после сетевого обрыва нельзя надёжно узнать, принял ли сайт сообщение.
enum PostSubmissionResult {
    case posted(Int)
    case acceptedWithoutNumber
}

enum PostSubmissionFailure: LocalizedError {
    case rejected(String)
    case uncertain(String)

    var mayHaveBeenAccepted: Bool {
        if case .uncertain = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .rejected(let message), .uncertain(let message):
            return message
        }
    }
}

/// Содержимое черновика без вложений: безопасно сериализуется и обратно
/// совместимо с прежним форматом, где сохранялся только текст комментария.
struct ComposeDraft: Codable, Equatable, Sendable {
    var text: String
    var subject: String
    var sage: Bool
    var opMark: Bool

    static func decode(_ data: Data?) -> ComposeDraft? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(ComposeDraft.self, from: data)
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }
}

/// Прикреплённый к посту файл.
struct Attachment: Identifiable, Sendable {
    let id: UUID
    let name: String
    let mime: String
    let data: Data

    init(id: UUID = UUID(), name: String, mime: String, data: Data) {
        self.id = id
        self.name = name
        self.mime = mime
        self.data = data
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
    var isVideo: Bool { mime.hasPrefix("video") }

    /// Имя файла случайное, чтобы не выдавать настоящее имя.
    static func make(data: Data, ext rawExt: String) -> Attachment? {
        var ext = rawExt.lowercased()
        var payload = data
        let passthrough = ["jpg", "jpeg", "png", "gif", "webp", "mp4", "webm", "mkv", "mov", "ogg", "mp3", "m4a", "wav", "opus"]

        // Уменьшаем только очень большие фотографии: GIF и видео остаются
        // побайтно неизменными, PNG сохраняет прозрачность.
        if ["jpg", "jpeg", "png"].contains(ext), let image = UIImage(data: data) {
            let width = image.cgImage?.width ?? Int(image.size.width * image.scale)
            let height = image.cgImage?.height ?? Int(image.size.height * image.scale)
            let longest = max(width, height)
            let needsResize = longest > 2560
            let needsJPEGCompression = ext != "png" && data.count > 2 * 1024 * 1024
            if needsResize || needsJPEGCompression {
                let factor = min(1, 2560.0 / Double(max(1, longest)))
                let size = CGSize(
                    width: max(1, Int((Double(width) * factor).rounded())),
                    height: max(1, Int((Double(height) * factor).rounded()))
                )
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let renderer = UIGraphicsImageRenderer(size: size, format: format)
                let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                if ext == "png", let png = resized.pngData() {
                    payload = png
                } else if let jpg = resized.jpegData(compressionQuality: 0.88) {
                    payload = jpg
                    ext = "jpg"
                }
            }
        } else if !passthrough.contains(ext) {
            // HEIC и прочие поддерживаемые UIImage форматы конвертируем в JPEG.
            guard let img = UIImage(data: data), let jpg = img.jpegData(compressionQuality: 0.90) else { return nil }
            payload = jpg
            ext = "jpg"
        }
        let mimes = [
            "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif",
            "webp": "image/webp", "mp4": "video/mp4", "webm": "video/webm", "mkv": "video/x-matroska",
            "mov": "video/quicktime", "ogg": "audio/ogg", "mp3": "audio/mpeg", "m4a": "audio/mp4",
            "wav": "audio/wav", "opus": "audio/ogg"
        ]
        if MetadataStripper.enabled {
            payload = MetadataStripper.clean(payload, ext: ext)
        }
        let short = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
        return Attachment(name: "\(short).\(ext)", mime: mimes[ext] ?? "application/octet-stream", data: payload)
    }
}

/// Общие ограничения текста публикации для интерфейса и сетевой проверки.
enum PostingLimits {
    static let maxCommentCharacters = 15_000
}

/// Общие лимиты вложений для UI и тестов. Проверяем размер до сохранения
/// файла в черновике, чтобы не удерживать заведомо лишние данные в памяти.
enum AttachmentLimits {
    static let maxFiles = 4
    static let maxBytes = 40 * 1024 * 1024

    static func rejectionReason(fileCount: Int, totalBytes: Int, incomingBytes: Int) -> String? {
        guard incomingBytes > 0 else { return "Файл пустой" }
        guard fileCount < maxFiles else { return "Максимум файлов: \(maxFiles)" }
        let remaining = max(0, maxBytes - totalBytes)
        guard incomingBytes <= remaining else {
            return "Общий размер вложений не должен превышать 40 МБ"
        }
        return nil
    }
}

// MARK: - Мои посты

struct MyPostEntry: Identifiable, Hashable {
    let board: String
    let num: Int
    let threadNum: Int
    var id: String { "\(board)/\(num)" }
}

struct MyPostReplyEntry: Identifiable, Codable, Hashable {
    let board: String
    let threadNum: Int
    let replyNum: Int
    let targetPostNum: Int
    let timestamp: Int
    var id: String { "\(board)/\(threadNum)/\(replyNum)/\(targetPostNum)" }
    var date: Date {
        timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(timestamp)) : .distantPast
    }

    static func detected(
        board: String,
        threadNum: Int,
        replyNum: Int,
        referencedPostNumbers: [Int],
        ownedPostNumbers: Set<Int>,
        timestamp: Int
    ) -> [MyPostReplyEntry] {
        Set(referencedPostNumbers)
            .intersection(ownedPostNumbers)
            .sorted()
            .map {
                MyPostReplyEntry(
                    board: board,
                    threadNum: threadNum,
                    replyNum: replyNum,
                    targetPostNum: $0,
                    timestamp: timestamp
                )
            }
    }
}

enum MyPosts {
    private static let key = "myPosts"
    private static let orderKey = "myPostsOrder"
    private static let threadMapKey = "myPostThreads"
    private static let repliesKey = "myPostReplies"
    private static var cache: Set<String> = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    private static var ordered: [String] = {
        let saved = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        return saved.isEmpty ? Array(cache) : saved
    }()
    private static var threadByPost: [String: Int] =
        UserDefaults.standard.dictionary(forKey: threadMapKey) as? [String: Int] ?? [:]
    private static var replyCache: [MyPostReplyEntry] = {
        guard let data = UserDefaults.standard.data(forKey: repliesKey),
              let entries = try? JSONDecoder().decode([MyPostReplyEntry].self, from: data) else { return [] }
        return entries
    }()

    static func add(board: String, num: Int, threadNum: Int) {
        guard num > 0, !UserDefaults.standard.bool(forKey: "paranoia") else { return }
        let value = "\(board)/\(num)"
        cache.insert(value)
        ordered.removeAll { $0 == value }
        ordered.insert(value, at: 0)
        threadByPost[value] = threadNum > 0 ? threadNum : num
        if ordered.count > 3000 {
            ordered = Array(ordered.prefix(2000))
            cache = Set(ordered)
            threadByPost = threadByPost.filter { cache.contains($0.key) }
        }
        persist()
    }

    static func contains(board: String, num: Int) -> Bool {
        guard !UserDefaults.standard.bool(forKey: "paranoia") else { return false }
        return cache.contains("\(board)/\(num)")
    }

    static func entries() -> [MyPostEntry] {
        guard !UserDefaults.standard.bool(forKey: "paranoia") else { return [] }
        return ordered.compactMap { value in
            let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, let num = Int(parts[1]), num > 0 else { return nil }
            return MyPostEntry(board: parts[0], num: num, threadNum: max(1, threadByPost[value] ?? num))
        }
    }

    /// Обнаруживает ссылки на свои посты в уже загруженном треде, без дополнительных запросов.
    /// Для старых записей одновременно восстанавливает номер исходного треда.
    static func recordReplies(board: String, threadNum: Int, posts: [Post]) {
        guard !UserDefaults.standard.bool(forKey: "paranoia"), threadNum > 0 else { return }
        let loadedNumbers = Set(posts.map(\.num))
        for entry in entries() where entry.board == board && loadedNumbers.contains(entry.num) {
            threadByPost[entry.id] = threadNum
        }
        let ownedNumbers = Set(entries().filter {
            $0.board == board && $0.threadNum == threadNum
        }.map(\.num))
        guard !ownedNumbers.isEmpty else {
            persist()
            return
        }

        var known = Set(replyCache.map(\.id))
        for post in posts {
            let found = MyPostReplyEntry.detected(
                board: board,
                threadNum: threadNum,
                replyNum: post.num,
                referencedPostNumbers: post.refs,
                ownedPostNumbers: ownedNumbers,
                timestamp: post.timestamp
            )
            for reply in found where known.insert(reply.id).inserted {
                replyCache.append(reply)
            }
        }
        replyCache.sort { $0.timestamp > $1.timestamp }
        if replyCache.count > 5000 { replyCache = Array(replyCache.prefix(5000)) }
        persist()
    }

    static func replies() -> [MyPostReplyEntry] {
        guard !UserDefaults.standard.bool(forKey: "paranoia") else { return [] }
        return replyCache.sorted { $0.timestamp > $1.timestamp }
    }

    static func remove(_ entry: MyPostEntry) {
        cache.remove(entry.id)
        ordered.removeAll { $0 == entry.id }
        threadByPost.removeValue(forKey: entry.id)
        replyCache.removeAll { $0.board == entry.board && $0.targetPostNum == entry.num }
        persist()
    }

    static func removeReply(_ entry: MyPostReplyEntry) {
        replyCache.removeAll { $0.id == entry.id }
        persist()
    }

    static func clearReplies() {
        replyCache = []
        persist()
    }

    static func clear() {
        cache.removeAll()
        ordered.removeAll()
        threadByPost.removeAll()
        replyCache = []
        persist()
    }

    static func reload() {
        cache = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let saved = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        ordered = saved.isEmpty ? Array(cache) : saved.filter { cache.contains($0) }
        for value in cache where !ordered.contains(value) { ordered.append(value) }
        threadByPost = UserDefaults.standard.dictionary(forKey: threadMapKey) as? [String: Int] ?? [:]
        if let data = UserDefaults.standard.data(forKey: repliesKey),
           let entries = try? JSONDecoder().decode([MyPostReplyEntry].self, from: data) {
            replyCache = entries
        } else {
            replyCache = []
        }
    }

    private static func persist() {
        let defaults = UserDefaults.standard
        defaults.set(Array(cache), forKey: key)
        defaults.set(ordered, forKey: orderKey)
        defaults.set(threadByPost, forKey: threadMapKey)
        if let data = try? JSONEncoder().encode(replyCache) {
            defaults.set(data, forKey: repliesKey)
        }
    }
}
