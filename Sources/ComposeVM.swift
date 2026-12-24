import SwiftUI
import PhotosUI

// MARK: - Логика экрана

struct PostDraft {
    let board: String
    let thread: Int
    let name: String
    let email: String
    let subject: String
    let comment: String
    let files: [Attachment]
    let draftID: String?
    var opMark = false
}

@MainActor
final class ComposeVM: ObservableObject {
    enum Stage { case editing, captcha, sending }
    static let maxFiles = AttachmentLimits.maxFiles
    static let maxChars = PostingLimits.maxCommentCharacters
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
    @Published private(set) var submissionNeedsReview = false
    @Published private(set) var acceptedWithoutNumber = false
    @Published private(set) var discardDraftOnDismiss = false

    private var session: PostingAPI.Session?
    private var draft: PostDraft?
    private var prefetched: (begin: PostingAPI.Begin, date: Date)?
    private var prefetching = false
    private var cachedToken: (token: String, challenge: Int?, date: Date)?

    init(requiresSubmissionReview: Bool = false) {
        submissionNeedsReview = requiresSubmissionReview
        if requiresSubmissionReview {
            message = "Предыдущая отправка не получила подтверждения. Сначала проверьте тред: пост мог быть опубликован."
        }
    }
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
        let worker = Task.detached(priority: .userInitiated) { () -> Attachment? in
            guard !Task.isCancelled else { return nil }
            return Attachment.make(data: data, ext: ext)
        }
        let attachment = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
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

            var knownFileSize: Int?
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]) {
                knownFileSize = values.fileSize
            }
            if knownFileSize == nil,
               let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? NSNumber {
                knownFileSize = size.intValue
            }
            if let size = knownFileSize,
               let reason = AttachmentLimits.rejectionReason(
                    fileCount: files.count,
                    totalBytes: totalBytes,
                    incomingBytes: size
               ) {
                message = reason
                continue
            }

            do {
                let worker = Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { throw CancellationError() }
                    return try Data(contentsOf: url, options: .mappedIfSafe)
                }
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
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
                comment: String, opMark: Bool, draftID: String?) {
        guard stage == .editing, !busy else { return }
        draft = PostDraft(
            board: board,
            thread: thread,
            name: name,
            email: email,
            subject: subject,
            comment: comment,
            files: files,
            draftID: draftID,
            opMark: opMark
        )
        operationTask?.cancel()
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetching = false
        cachedToken = nil
        session = nil
        step = nil
        canRetry = false
        submissionNeedsReview = false
        acceptedWithoutNumber = false
        discardDraftOnDismiss = false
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
        guard draft != nil, canRetry, !submissionNeedsReview, cooldown == 0, !busy, stage == .editing else { return }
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

    /// Разрешаем повтор только после того, как пользователь сам проверил тред
    /// и убедился, что предыдущая отправка не появилась.
    func confirmPostNotFound(board: String, thread: Int) {
        guard submissionNeedsReview, !acceptedWithoutNumber, stage == .editing else { return }
        UserDefaults.standard.removeObject(forKey: "postSubmissionUncertain.\(board).\(thread)")
        submissionNeedsReview = false
        discardDraftOnDismiss = false
        canRetry = false
        message = nil
    }

    func confirmPostFound(board: String, thread: Int, draftID: String?) async {
        guard submissionNeedsReview, stage == .editing else { return }
        UserDefaults.standard.removeObject(forKey: "postSubmissionUncertain.\(board).\(thread)")
        UserDefaults.standard.removeObject(forKey: "draft.\(board).\(thread)")
        if let draftID {
            try? await ComposeDraftStore.shared.delete(id: draftID)
        }
        submissionNeedsReview = false
        discardDraftOnDismiss = true
        canRetry = false
        message = nil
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
        if !cached, let challenge = session?.challenge {
            solved = await Task.detached { PostingAPI.solve(challenge) }.value
        }

        let reviewKey = "postSubmissionUncertain.\(d.board).\(d.thread)"
        // Ставим блокировку до сетевого запроса: даже в режиме паранойи
        // сохраняем только технический флаг, чтобы не допустить дубль после сбоя.
        UserDefaults.standard.set(true, forKey: reviewKey)

        do {
            let result = try await PostingAPI.post(draft: d, captchaToken: token, challenge: solved)
            cachedToken = nil
            canRetry = false
            switch result {
            case .posted(let number):
                UserDefaults.standard.removeObject(forKey: "postSubmissionUncertain.\(d.board).\(d.thread)")
                UserDefaults.standard.removeObject(forKey: "draft.\(d.board).\(d.thread)")
                if let draftID = d.draftID {
                    try? await ComposeDraftStore.shared.delete(id: draftID)
                }
                let threadNumber = d.thread == 0 ? number : d.thread
                MyPosts.add(board: d.board, num: number, threadNum: threadNumber)
                postedNum = number
            case .acceptedWithoutNumber:
                // Не добавляем фиктивный номер в «Мои посты» и не разрешаем
                // повторную отправку: сервер уже подтвердил приём сообщения.
                UserDefaults.standard.removeObject(forKey: "postSubmissionUncertain.\(d.board).\(d.thread)")
                UserDefaults.standard.removeObject(forKey: "draft.\(d.board).\(d.thread)")
                if let draftID = d.draftID {
                    try? await ComposeDraftStore.shared.delete(id: draftID)
                }
                acceptedWithoutNumber = true
                message = "Двач подтвердил отправку, но не вернул номер поста. Не отправляйте сообщение повторно. Обновите тред и найдите свой пост."
                stage = .editing
            }
        } catch let failure as PostSubmissionFailure {
            if !failure.mayHaveBeenAccepted {
                UserDefaults.standard.removeObject(forKey: reviewKey)
            }
            let text = failure.localizedDescription
            AppLog.add("post", "\(d.board)/\(d.thread): \(text)")
            let lower = text.lowercased()
            let captchaProblem = lower.contains("капч") || lower.contains("captcha")

            if failure.mayHaveBeenAccepted {
                cachedToken = nil
                canRetry = false
                submissionNeedsReview = true
                message = text
                stage = .editing
                return
            }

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
            if let seconds = Self.waitSeconds(in: text) { startCooldown(seconds) }
            stage = .editing
        } catch {
            // Неизвестная ошибка после начала POST тоже не является
            // безопасным основанием для автоматического повтора.
            cachedToken = nil
            canRetry = false
            submissionNeedsReview = true
            message = "Не удалось подтвердить отправку: \(error.localizedDescription). Проверьте тред перед повторной публикацией."
            AppLog.add("post", "\(d.board)/\(d.thread): \(error.localizedDescription)")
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
