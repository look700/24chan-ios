import SwiftUI
import UIKit
import CryptoKit
import PhotosUI
import UniformTypeIdentifiers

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

/// Содержимое черновика без вложений: безопасно сериализуется и обратно
/// совместимо с прежним форматом, где сохранялся только текст комментария.
struct ComposeDraft: Codable, Equatable {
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
    let id = UUID()
    let name: String
    let mime: String
    let data: Data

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
    var id: String { "\(board)/\(num)" }
}

enum MyPosts {
    private static let key = "myPosts"
    private static let orderKey = "myPostsOrder"
    private static var cache: Set<String> = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    private static var ordered: [String] = {
        let saved = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        return saved.isEmpty ? Array(cache) : saved
    }()

    static func add(board: String, num: Int) {
        guard num > 0, !UserDefaults.standard.bool(forKey: "paranoia") else { return }
        let value = "\(board)/\(num)"
        cache.insert(value)
        ordered.removeAll { $0 == value }
        ordered.insert(value, at: 0)
        if ordered.count > 3000 { ordered = Array(ordered.prefix(2000)); cache = Set(ordered) }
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
            return MyPostEntry(board: parts[0], num: num)
        }
    }

    static func remove(_ entry: MyPostEntry) {
        cache.remove(entry.id)
        ordered.removeAll { $0 == entry.id }
        persist()
    }

    static func clear() {
        cache.removeAll()
        ordered.removeAll()
        persist()
    }

    static func reload() {
        cache = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let saved = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        ordered = saved.isEmpty ? Array(cache) : saved.filter { cache.contains($0) }
        for value in cache where !ordered.contains(value) { ordered.append(value) }
    }

    private static func persist() {
        UserDefaults.standard.set(Array(cache), forKey: key)
        UserDefaults.standard.set(ordered, forKey: orderKey)
    }
}

// MARK: - Сеть

enum PostingAPI {
    struct Challenge {
        let hash: String
        let limit: Int
        let template: String
    }

    struct Session {
        let id: String
        let challenge: Challenge?
    }

    enum Begin {
        case captcha(Session, CaptchaStep)
        case noCaptcha(Session)
    }

    // MARK: Вспомогательное

    private static func jsonRequest(_ url: URL) -> URLRequest {
        var r = API.shared.request(url)
        r.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        r.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        return r
    }

    static func networkErrorMessage(for code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet:
            return "Нет подключения к интернету. Проверьте сеть и повторите попытку."
        case .timedOut:
            return "Истекло время ожидания ответа сервера. Попробуйте ещё раз."
        case .cannotFindHost, .dnsLookupFailed:
            return "Не удалось найти сервер 2ch.su."
        case .cannotConnectToHost, .networkConnectionLost, .cannotLoadFromNetwork:
            return "Не удалось подключиться к серверу. Проверьте соединение."
        default:
            return "Сетевая ошибка: \(URLError(code).localizedDescription)"
        }
    }

    private static func fetchJSON(_ req: URLRequest) async throws -> [String: Any] {
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            guard let h = resp as? HTTPURLResponse else {
                throw PostingError(text: "Сервер вернул некорректный сетевой ответ.")
            }
            if !(200..<300).contains(h.statusCode) {
                AppLog.add("сеть", "\(req.httpMethod ?? "GET") \(req.url?.host ?? "") \(req.url?.path ?? ""): HTTP \(h.statusCode)")
                if let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    throw PostingError(text: errorText(obj))
                }
                throw PostingError(text: "Сервер вернул ошибку HTTP \(h.statusCode).")
            }
            guard let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                AppLog.add("post", "Непонятный JSON-ответ: \(req.url?.path ?? "")")
                throw PostingError(text: "Сервер прислал ответ в неизвестном формате.")
            }
            return obj
        } catch let error as PostingError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            AppLog.add("сеть", "\(req.httpMethod ?? "GET") \(req.url?.host ?? "") \(req.url?.path ?? ""): \(error.localizedDescription)")
            throw PostingError(text: networkErrorMessage(for: error.code))
        } catch {
            AppLog.add("сеть", "\(req.httpMethod ?? "GET") \(req.url?.host ?? "") \(req.url?.path ?? ""): \(error.localizedDescription)")
            throw error
        }
    }
    /// Короткое текстовое описание ответа (длинные строки-картинки скрываются).
    static func describe(_ obj: [String: Any]) -> String {
        var parts: [String] = []
        for (k, v) in obj.sorted(by: { $0.key < $1.key }) {
            if let s = v as? String {
                parts.append("\(k): " + (s.count > 120 ? "…" : s))
            } else if let d = v as? [String: Any] {
                parts.append("\(k): {" + describe(d) + "}")
            } else if v is [Any] {
                parts.append("\(k): […]")
            } else {
                parts.append("\(k): \(v)")
            }
        }
        return parts.joined(separator: "; ")
    }

    private static func decodeImage(_ s: String) -> UIImage? {
        var str = s
        if let r = str.range(of: "base64,") { str = String(str[r.upperBound...]) }
        guard let d = Data(base64Encoded: str, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: d)
    }

    private static func longestString(_ v: Any, skipKey: String) -> String? {
        if let s = v as? String { return s.count > 1000 ? s : nil }
        if let d = v as? [String: Any] {
            var best: String?
            for (k, x) in d where k != skipKey {
                if let s = longestString(x, skipKey: skipKey), s.count > (best?.count ?? 0) {
                    best = s
                }
            }
            return best
        }
        return nil
    }

    private static func parseStep(_ obj: [String: Any]) -> CaptchaStep? {
        var kb: [UIImage] = []
        if let arr = obj["keyboard"] as? [Any] {
            for el in arr {
                if let s = el as? String, let im = decodeImage(s) {
                    kb.append(im)
                } else if let d = el as? [String: Any],
                          let s = d.values.compactMap({ $0 as? String }).max(by: { $0.count < $1.count }),
                          let im = decodeImage(s) {
                    kb.append(im)
                }
            }
        }
        var image: UIImage?
        if let s = longestString(obj, skipKey: "keyboard") { image = decodeImage(s) }
        if image == nil && kb.isEmpty { return nil }
        return CaptchaStep(image: image, keyboard: kb)
    }

    private static func parseChallenge(_ obj: [String: Any]) -> Challenge? {
        guard let c = obj["challenge"] as? [String: Any],
              let h = c["hash"] as? String,
              let t = c["template"] as? String else { return nil }
        return Challenge(hash: h, limit: (c["limit"] as? Int) ?? 20000, template: t)
    }

    // MARK: Пасскод

    static func passLogin(_ code: String) async throws {
        guard let u = API.shared.url("/user/passlogin?json=1") else {
            throw PostingError(text: "Неверный адрес сайта")
        }
        var req = jsonRequest(u)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(API.shared.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        let enc = code.addingPercentEncoding(withAllowedCharacters: allowed) ?? code
        req.httpBody = "passcode=\(enc)".data(using: .utf8)
        let obj = try await fetchJSON(req)
        if (obj["result"] as? Int) == 1 { return }
        throw PostingError(text: errorText(obj))
    }

    static func logout() {
        let storage = HTTPCookieStorage.shared
        for c in storage.cookies(for: API.shared.baseURL) ?? [] {
            storage.deleteCookie(c)
        }
    }

    // MARK: Капча

    static func begin() async throws -> Begin {
        guard let u = API.shared.url("/api/captcha/emoji/id") else {
            throw PostingError(text: "Неверный адрес сайта")
        }
        let obj = try await fetchJSON(jsonRequest(u))
        let result = (obj["result"] as? Int) ?? -1
        let challenge = parseChallenge(obj)

        if result == 2 {
            return .noCaptcha(Session(id: "", challenge: challenge))
        }
        if result == 3 {
            throw PostingError(text: "Пасскод истёк. Войдите заново в Настройки → Постинг.")
        }
        guard result == 1, let id = obj["id"] as? String, !id.isEmpty else {
            throw PostingError(text: "Капча не выдана: \(describe(obj))")
        }

        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        guard let su = API.shared.url("/api/captcha/emoji/show?id=\(enc)") else {
            throw PostingError(text: "Неверный адрес капчи")
        }
        let show = try await fetchJSON(jsonRequest(su))
        guard let step = parseStep(show) else {
            let keys = show.keys.sorted().joined(separator: ", ")
            throw PostingError(text: "Не удалось разобрать картинку капчи. Поля ответа: \(keys)")
        }
        return .captcha(Session(id: id, challenge: challenge), step)
    }

    static func click(session: Session, number: Int) async throws -> CaptchaResult {
        guard let u = API.shared.url("/api/captcha/emoji/click") else {
            throw PostingError(text: "Неверный адрес капчи")
        }
        var req = jsonRequest(u)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["captchaTokenID": session.id, "emojiNumber": number]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let obj = try await fetchJSON(req)
        if let s = obj["success"] as? String, !s.isEmpty { return .success(s) }
        if let step = parseStep(obj) { return .step(step) }
        throw PostingError(text: "Ответ капчи: \(describe(obj))")
    }

    /// Проверка «работой»: ищем число i, при котором sha512(template с %d → i) равен hash.
    static func solve(_ c: Challenge) -> Int? {
        guard let r = c.template.range(of: "%d") else { return nil }
        let prefix = String(c.template[..<r.lowerBound])
        let suffix = String(c.template[r.upperBound...])
        let target = c.hash.lowercased()
        var i = 0
        while i < c.limit {
            let digest = SHA512.hash(data: Data((prefix + String(i) + suffix).utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            if hex == target { return i }
            i += 1
        }
        return nil
    }

    // MARK: Отправка

    static func post(draft d: PostDraft, captchaToken: String, challenge: Int?) async throws -> Int {
        guard let u = API.shared.url("/user/posting?nc=1") else {
            throw PostingError(text: "Неверный адрес сайта")
        }
        let boundary = "----Reader2ch" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var body = Data()
        func add(_ field: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(field)\"\r\n\r\n".data(using: .utf8)!)
            body.append((value + "\r\n").data(using: .utf8)!)
        }
        add("task", "post")
        add("board", d.board)
        add("thread", String(d.thread))
        add("usercode", "")
        add("code", "")
        add("captcha_type", "emoji_captcha")
        add("email", d.email)
        add("name", d.name)
        add("subject", d.subject)
        add("comment", d.comment)
        add("emoji_captcha_id", captchaToken)
        if d.opMark { add("op_mark", "1") }
        add("sticker0", "")
        add("makaba_id", "")
        add("makaba_answer", "")
        if let c = challenge { add("2ch_challenge", String(c)) }
        for f in d.files {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"file[]\"; filename=\"\(f.name)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(f.mime)\r\n\r\n".data(using: .utf8)!)
            body.append(f.data)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = jsonRequest(u)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue(API.shared.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        let refPath = d.thread == 0 ? "/\(d.board)/" : "/\(d.board)/res/\(d.thread).html"
        req.setValue(API.shared.baseURL.absoluteString + refPath, forHTTPHeaderField: "Referer")
        req.httpBody = body
        req.timeoutInterval = d.files.isEmpty ? 60 : 180

        let obj = try await fetchJSON(req)
        if (obj["result"] as? Int) == 1 {
            return (obj["num"] as? Int) ?? (obj["thread"] as? Int) ?? 0
        }
        throw PostingError(text: errorText(obj))
    }

    private static func errorText(_ obj: [String: Any]) -> String {
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String, !m.isEmpty { return m }
        if let m = obj["message"] as? String, !m.isEmpty { return m }
        if let e = obj["error"] as? String, !e.isEmpty { return e }
        return "Сайт отклонил запрос: \(describe(obj))"
    }
}

// MARK: - Логика экрана

struct PostDraft {
    let board: String
    let thread: Int
    let name: String
    let email: String
    let subject: String
    let comment: String
    let files: [Attachment]
    var opMark = false
}

@MainActor
final class ComposeVM: ObservableObject {
    enum Stage { case editing, captcha, sending }
    static let maxFiles = AttachmentLimits.maxFiles
    static let maxChars = 15000
    static let maxBytes = AttachmentLimits.maxBytes

    var totalBytes: Int { files.reduce(0) { $0 + $1.data.count } }

    @Published var stage: Stage = .editing
    @Published var message: String?
    @Published var step: CaptchaStep?
    @Published var busy = false
    @Published var clicks = 0
    @Published var postedNum: Int?
    @Published var files: [Attachment] = []
    @Published private(set) var isImportingFiles = false

    @Published var cooldown = 0
    @Published var canRetry = false

    private var session: PostingAPI.Session?
    private var draft: PostDraft?
    private var prefetched: (begin: PostingAPI.Begin, date: Date)?
    private var prefetching = false
    private var cachedToken: (token: String, challenge: Int?, date: Date)?
    private var cooldownTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    // MARK: Файлы

    private func appendAttachment(data: Data, ext: String) async {
        // Не декодируем и не сжимаем файл, который уже прикреплён.
        guard !files.contains(where: { $0.data == data }) else {
            message = "Этот файл уже добавлен"
            return
        }
        if let reason = AttachmentLimits.rejectionReason(
            fileCount: files.count,
            totalBytes: totalBytes,
            incomingBytes: data.count
        ) {
            message = reason
            return
        }
        let attachment = await Task.detached(priority: .userInitiated) {
            Attachment.make(data: data, ext: ext)
        }.value
        guard !Task.isCancelled else { return }
        guard let attachment else {
            message = "Не удалось обработать файл этого типа"
            return
        }
        if let reason = AttachmentLimits.rejectionReason(
            fileCount: files.count,
            totalBytes: totalBytes,
            incomingBytes: attachment.data.count
        ) {
            message = reason
            return
        }
        guard !files.contains(where: { $0.data == attachment.data }) else {
            message = "Этот файл уже добавлен"
            return
        }
        files.append(attachment)
    }

    func addPicked(_ items: [PhotosPickerItem]) async {
        guard !isImportingFiles else { return }
        isImportingFiles = true
        defer { isImportingFiles = false }
        for item in items {
            guard !Task.isCancelled else { return }
            if files.count >= Self.maxFiles {
                message = "Максимум файлов: \(Self.maxFiles)"
                break
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    message = "Не удалось прочитать выбранный файл"
                    continue
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                await appendAttachment(data: data, ext: ext)
            } catch is CancellationError {
                return
            } catch {
                message = "Не удалось загрузить вложение: \(error.localizedDescription)"
            }
        }
    }

    /// Читаем файлы вне главного потока, чтобы большие видео и документы
    /// не блокировали редактор во время импорта.
    func addFiles(urls: [URL]) async {
        guard !isImportingFiles else { return }
        isImportingFiles = true
        defer { isImportingFiles = false }
        for url in urls {
            guard !Task.isCancelled else { return }
            if files.count >= Self.maxFiles {
                message = "Максимум файлов: \(Self.maxFiles)"
                break
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }

            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize,
               let reason = AttachmentLimits.rejectionReason(
                    fileCount: files.count,
                    totalBytes: totalBytes,
                    incomingBytes: size
               ) {
                message = reason
                continue
            }

            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: url, options: .mappedIfSafe)
                }.value
                guard !Task.isCancelled else { return }
                await appendAttachment(data: data, ext: url.pathExtension)
            } catch is CancellationError {
                return
            } catch {
                message = "Не удалось прочитать файл: \(error.localizedDescription)"
            }
        }
    }

    func remove(_ a: Attachment) {
        files.removeAll { $0.id == a.id }
    }

    // MARK: Отправка

    func submit(board: String, thread: Int, name: String, email: String, subject: String,
                comment: String, opMark: Bool) {
        guard stage == .editing, !busy else { return }
        draft = PostDraft(board: board, thread: thread, name: name, email: email,
                          subject: subject, comment: comment, files: files, opMark: opMark)
        operationTask?.cancel()
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetching = false
        cachedToken = nil
        session = nil
        step = nil
        canRetry = false
        cooldownTask?.cancel()
        cooldown = 0
        message = nil
        stage = .captcha
        operationTask = Task { [weak self] in
            guard let self else { return }
            await self.loadCaptcha()
        }
    }

    /// Заранее берёт капчу, пока человек пишет текст: после «Отправить» она уже готова.
    func prefetch() {
        guard prefetched == nil, !prefetching else { return }
        prefetching = true
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            let result = try? await PostingAPI.begin()
            guard !Task.isCancelled, let self else { return }
            self.prefetching = false
            if let result { self.prefetched = (result, Date()) }
        }
    }

    /// Отменяет только подготовительные запросы. Отправку уже начатого поста
    /// не прерываем: отмена HTTP-запроса не гарантирует, что сервер его не принял.
    func cancelPendingWork() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetching = false
        guard stage != .sending else { return }
        operationTask?.cancel()
        operationTask = nil
        busy = false
        session = nil
        step = nil
        if stage == .captcha { stage = .editing }
    }

    func loadCaptcha(fresh: Bool = false) async {
        busy = true
        defer { busy = false }
        step = nil
        message = nil
        clicks = 0
        guard !Task.isCancelled else { return }

        if !fresh, let p = prefetched, Date().timeIntervalSince(p.date) < 120 {
            prefetched = nil
            await apply(p.begin)
            return
        }
        prefetched = nil
        do {
            let result = try await PostingAPI.begin()
            guard !Task.isCancelled else { return }
            await apply(result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
            AppLog.add("captcha", error.localizedDescription)
        }
    }

    private func apply(_ b: PostingAPI.Begin) async {
        switch b {
        case .captcha(let s, let st):
            session = s
            step = st
        case .noCaptcha(let s):
            session = s
            await send(token: "")
        }
    }

    /// Повторная отправка того же поста. Если капча ещё свежая, берём её же,
    /// если сайт её не принял, сразу показываем новую.
    func retry() {
        guard draft != nil, cooldown == 0, !busy, stage == .editing else { return }
        message = nil
        canRetry = false
        busy = true
        operationTask?.cancel()
        if let c = cachedToken, Date().timeIntervalSince(c.date) < 240 {
            operationTask = Task { [weak self] in
                guard let self else { return }
                await self.send(token: c.token, reuse: c.challenge, cached: true)
            }
        } else {
            cachedToken = nil
            stage = .captcha
            operationTask = Task { [weak self] in
                guard let self else { return }
                await self.loadCaptcha(fresh: true)
            }
        }
    }

    private func startCooldown(_ seconds: Int) {
        cooldownTask?.cancel()
        cooldown = seconds
        cooldownTask = Task { [weak self] in
            while let self, self.cooldown > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                self.cooldown -= 1
            }
        }
    }

    /// Ищет в ответе сайта «подождите N секунд».
    private static func waitSeconds(in text: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: "(\\d{1,3})\\s*(?:сек|с\\b|c\\b|sec)", options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: m.range(at: 1))), n > 0, n <= 600 else { return nil }
        return n
    }

    func pick(number: Int) {
        guard let s = session, !busy, stage == .captcha else { return }
        busy = true
        message = nil
        operationTask?.cancel()
        operationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            do {
                let result = try await PostingAPI.click(session: s, number: number)
                guard !Task.isCancelled else { return }
                switch result {
                case .step(let next):
                    self.step = next
                    self.clicks += 1
                case .success(let token):
                    await self.send(token: token)
                }
            } catch is CancellationError {
                // Возврат к редактору отменяет запрос капчи без показа ошибки.
            } catch {
                if !Task.isCancelled { self.message = error.localizedDescription }
            }
        }
    }

    private func send(token: String, reuse: Int? = nil, cached: Bool = false) async {
        guard let d = draft, stage != .editing || cached else { return }
        stage = .sending
        busy = true
        defer { busy = false }
        var solved = reuse
        if !cached, let c = session?.challenge {
            solved = await Task.detached { PostingAPI.solve(c) }.value
        }
        do {
            let num = try await PostingAPI.post(draft: d, captchaToken: token, challenge: solved)
            MyPosts.add(board: d.board, num: num)
            cachedToken = nil
            postedNum = num
        } catch is CancellationError {
            return
        } catch {
            let text = error.localizedDescription
            AppLog.add("post", "\(d.board)/\(d.thread): \(text)")
            let lower = text.lowercased()
            let captchaProblem = lower.contains("капч") || lower.contains("captcha")
            if cached && captchaProblem {
                cachedToken = nil
                stage = .captcha
                await loadCaptcha(fresh: true)
                return
            }
            if captchaProblem || token.isEmpty {
                cachedToken = nil
            } else {
                cachedToken = (token, solved, Date())
            }
            message = text
            canRetry = true
            if let secs = Self.waitSeconds(in: text) { startCooldown(secs) }
            stage = .editing
        }
    }

    func backToEditing() {
        guard stage != .sending else { return }
        operationTask?.cancel()
        operationTask = nil
        busy = false
        session = nil
        step = nil
        stage = .editing
    }
}

// MARK: - Поле ввода с форматированием

final class TextController: ObservableObject {
    weak var textView: UITextView?

    func wrap(_ open: String, _ close: String) {
        guard let tv = textView else { return }
        let ns = (tv.text ?? "") as NSString
        let range = tv.selectedRange
        let sel = ns.substring(with: range)
        tv.text = ns.replacingCharacters(in: range, with: open + sel + close)
        tv.selectedRange = NSRange(location: range.location + open.utf16.count, length: sel.utf16.count)
        tv.delegate?.textViewDidChange?(tv)
        tv.becomeFirstResponder()
    }

    func quoteLine() {
        guard let tv = textView else { return }
        let ns = (tv.text ?? "") as NSString
        let range = tv.selectedRange
        let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
        tv.text = ns.replacingCharacters(in: NSRange(location: line.location, length: 0), with: ">")
        tv.selectedRange = NSRange(location: range.location + 1, length: range.length)
        tv.delegate?.textViewDidChange?(tv)
        tv.becomeFirstResponder()
    }
}

struct FormatTextView: UIViewRepresentable {
    @Binding var text: String
    let controller: TextController

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        tv.delegate = context.coordinator
        tv.text = text
        controller.textView = tv
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        controller.textView = tv
        if tv.text != text { tv.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: FormatTextView
        init(_ p: FormatTextView) { parent = p }
        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
        }
    }
}

// MARK: - Экран ответа / нового треда

struct ComposeView: View {
    let board: String
    let thread: Int          // 0 — новый тред
    let onPosted: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm = ComposeVM()
    @StateObject private var controller = TextController()
    @AppStorage("postName") private var name = ""
    @AppStorage("emojiBase") private var emojiBase = 0
    @AppStorage("paranoia") private var paranoia = false
    @State private var text: String
    @State private var subject = ""
    @State private var sage = false
    @State private var opMark = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var previewing = false
    @AppStorage("stripMetadata") private var stripMetadata = true

    private var draftKey: String { "draft.\(board).\(thread)" }
    private var isNew: Bool { thread == 0 }

    init(board: String, thread: Int, initialText: String, onPosted: @escaping (Int) -> Void) {
        self.board = board
        self.thread = thread
        self.onPosted = onPosted
        let key = "draft.\(board).\(thread)"
        let savedDraft: ComposeDraft?
        if !UserDefaults.standard.bool(forKey: "paranoia") {
            savedDraft = ComposeDraft.decode(UserDefaults.standard.data(forKey: key))
                ?? UserDefaults.standard.string(forKey: key).map {
                    ComposeDraft(text: $0, subject: "", sage: false, opMark: false)
                }
        } else {
            savedDraft = nil
        }
        let savedText = savedDraft?.text ?? ""
        let start = savedText.isEmpty
            ? initialText
            : (initialText.isEmpty ? savedText : savedText + "\n" + initialText)
        _text = State(initialValue: start)
        _subject = State(initialValue: savedDraft?.subject ?? "")
        _sage = State(initialValue: savedDraft?.sage ?? false)
        _opMark = State(initialValue: savedDraft?.opMark ?? false)
    }

    private var overLimit: Bool {
        text.count > ComposeVM.maxChars || vm.totalBytes > ComposeVM.maxBytes
    }

    private var canSend: Bool {
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !vm.files.isEmpty) && !overLimit
    }

    /// Ненавязчивый счётчик лимитов сайта: 15000 знаков, 4 файла, 40 МБ.
    private var limits: some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(vm.totalBytes), countStyle: .file)
        return Text("\(text.count) / \(ComposeVM.maxChars) · файлов \(vm.files.count) / \(ComposeVM.maxFiles) · \(size) / 40 МБ")
            .font(.caption2)
            .foregroundStyle(overLimit ? Color.red : Color.secondary)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch vm.stage {
                case .editing: editor
                case .captcha: captcha
                case .sending:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Отправляю…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(isNew ? "Новый тред" : "Ответ в тред")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                        .disabled(vm.stage == .sending)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if vm.stage == .editing {
                        Button("Отправить") {
                            vm.submit(
                                board: board,
                                thread: thread,
                                name: name.trimmingCharacters(in: .whitespaces),
                                email: sage ? "sage" : "",
                                subject: subject,
                                comment: text,
                                opMark: opMark && !isNew
                            )
                        }
                        .bold()
                        .disabled(!canSend || vm.busy || vm.isImportingFiles)
                    } else if vm.stage == .captcha {
                        Button("Назад") { vm.backToEditing() }
                    }
                }
            }
            .onAppear { vm.prefetch() }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
                vm.cancelPendingWork()
            }
            .interactiveDismissDisabled(vm.stage == .sending)
            .sheet(isPresented: $previewing) {
                PostPreviewView(subject: isNew ? subject : "", text: text, files: vm.files)
            }
            .onChange(of: vm.postedNum) { num in
                if let n = num {
                    UserDefaults.standard.removeObject(forKey: draftKey)
                    onPosted(n)
                    dismiss()
                }
            }
            .onChange(of: text) { _ in persistDraft() }
            .onChange(of: subject) { _ in persistDraft() }
            .onChange(of: sage) { _ in persistDraft() }
            .onChange(of: opMark) { _ in persistDraft() }
            .onChange(of: pickerItems) { items in
                guard !items.isEmpty else { return }
                importTask?.cancel()
                importTask = Task {
                    await vm.addPicked(items)
                    if !Task.isCancelled {
                        pickerItems = []
                        importTask = nil
                    }
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [.image, .movie, .audio, .data],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    importTask?.cancel()
                    importTask = Task {
                        await vm.addFiles(urls: urls)
                        if !Task.isCancelled { importTask = nil }
                    }
                }
            }
        }
    }

    private func persistDraft() {
        guard !paranoia else { return }
        let draft = ComposeDraft(text: text, subject: subject, sage: sage, opMark: opMark)
        if let data = draft.encoded() {
            UserDefaults.standard.set(data, forKey: draftKey)
        }
    }

    private var editor: some View {
        Form {
            if isNew {
                Section {
                    TextField("Тема (необязательно)", text: $subject)
                }
            }
            Section {
                formatBar
                FormatTextView(text: $text, controller: controller)
                    .frame(height: 190)
            } footer: {
                limits
            }
            Section {
                if !vm.files.isEmpty {
                    ForEach(vm.files) { f in
                        HStack(spacing: 10) {
                            ComposeAttachmentThumbnail(attachment: f)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.name).font(.footnote)
                                Text(f.sizeText).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                vm.remove(f)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if vm.isImportingFiles {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Добавляю вложения…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if vm.files.count < ComposeVM.maxFiles {
                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: ComposeVM.maxFiles - vm.files.count,
                        matching: .any(of: [.images, .videos])
                    ) {
                        Label("Фото и видео из галереи", systemImage: "photo.on.rectangle")
                    }
                    .disabled(vm.isImportingFiles)
                    Button {
                        importing = true
                    } label: {
                        Label("Файл из «Файлов»", systemImage: "folder")
                    }
                    .disabled(vm.isImportingFiles)
                }
            } header: {
                Text("Файлы (до \(ComposeVM.maxFiles))")
            } footer: {
                Text(stripMetadata
                     ? "Имя файла заменяется случайным, из картинок удаляются EXIF и геотеги. HEIC-фото конвертируются в JPEG."
                     : "Имя файла заменяется случайным. HEIC-фото конвертируются в JPEG. Очистка EXIF выключена в настройках.")
            }
            Section {
                TextField("Имя (необязательно)", text: $name)
                Toggle("Sage", isOn: $sage)
                if !isNew {
                    Toggle("ОП треда", isOn: $opMark)
                }
            }
            if let m = vm.message {
                Section {
                    Text(m).font(.footnote).foregroundStyle(.red)
                    if vm.canRetry {
                        Button {
                            vm.retry()
                        } label: {
                            Label(
                                vm.cooldown > 0 ? "Повторить через \(vm.cooldown) с" : "Повторить отправку",
                                systemImage: "arrow.clockwise"
                            )
                        }
                        .disabled(vm.cooldown > 0)
                    }
                }
            }
        }
    }

    private var formatBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                fmt("B", bold: true) { controller.wrap("[b]", "[/b]") }
                fmt("I", italic: true) { controller.wrap("[i]", "[/i]") }
                fmt("U", underline: true) { controller.wrap("[u]", "[/u]") }
                fmt("S", strike: true) { controller.wrap("[s]", "[/s]") }
                fmt("Спойлер") { controller.wrap("[spoiler]", "[/spoiler]") }
                fmt("x²") { controller.wrap("[sup]", "[/sup]") }
                fmt("x₂") { controller.wrap("[sub]", "[/sub]") }
                fmt(">") { controller.quoteLine() }
                Button {
                    previewing = true
                } label: {
                    Label("Просмотр", systemImage: "eye")
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func fmt(_ title: String, bold: Bool = false, italic: Bool = false,
                     underline: Bool = false, strike: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .fontWeight(bold ? .bold : .regular)
                .italic(italic)
                .underline(underline)
                .strikethrough(strike)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private var captcha: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let st = vm.step {
                    if let img = st.image {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 360)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Text("Выберите эмодзи с картинки (нажато: \(vm.clicks))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                        spacing: 10
                    ) {
                        ForEach(Array(st.keyboard.enumerated()), id: \.offset) { i, img in
                            Button {
                                vm.pick(number: i + emojiBase)
                            } label: {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 52)
                                    .padding(8)
                                    .frame(maxWidth: .infinity)
                                    .background(Color(.secondarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .disabled(vm.busy)
                        }
                    }
                    .frame(maxWidth: 360)
                } else if vm.busy {
                    ProgressView("Загружаю капчу…").padding(.top, 40)
                }

                if vm.busy && vm.step != nil {
                    ProgressView()
                }

                if let m = vm.message {
                    Text(m)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    Button {
                        Task { await vm.loadCaptcha(fresh: true) }
                    } label: {
                        Label("Новая капча", systemImage: "arrow.clockwise")
                    }
                    .disabled(vm.busy)

                    Spacer()

                    Menu {
                        Picker("Нумерация эмодзи", selection: $emojiBase) {
                            Text("Первая клавиша = 0").tag(0)
                            Text("Первая клавиша = 1").tag(1)
                        }
                    } label: {
                        Label("Нумерация: с \(emojiBase)", systemImage: "number")
                            .font(.footnote)
                    }
                }
                .frame(maxWidth: 360)
            }
            .padding()
        }
    }
}


/// Асинхронная миниатюра в редакторе: повторное обновление формы
/// не должно синхронно декодировать вложенный оригинал на главном потоке.
private struct ComposeAttachmentThumbnail: View {
    let attachment: Attachment
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: attachment.isVideo ? "film" : "doc")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.tertiarySystemFill))
            }
        }
        .frame(width: 54, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("Предпросмотр вложения")
        .task(id: attachment.id) {
            guard !attachment.isVideo else { return }
            let data = attachment.data
            let decoded = await Task.detached(priority: .utility) {
                ImageCache.decode(data, maxPixelSize: 512)
            }.value
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}
