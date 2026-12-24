import Foundation
import UIKit
import CryptoKit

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
        // GET-операции (получение капчи/сессии) безопасно повторять при
        // временных сбоях. POST никогда не повторяем: сервер мог принять действие.
        let retryableGET = (req.httpMethod ?? "GET").uppercased() == "GET"
        let endpoint = "\(req.httpMethod ?? "GET") \(req.url?.host ?? "") \(req.url?.path ?? "")"

        for attempt in 0..<3 {
            var retryAfter: TimeInterval?
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                guard let h = resp as? HTTPURLResponse else {
                    throw PostingError(text: "Сервер вернул некорректный сетевой ответ.")
                }
                if !(200..<300).contains(h.statusCode) {
                    if retryableGET, attempt < 2, API.shouldRetry(APIError.http(h.statusCode)) {
                        if h.statusCode == 429,
                           let value = h.value(forHTTPHeaderField: "Retry-After") {
                            retryAfter = API.retryAfterInterval(value)
                        }
                        AppLog.add("сеть", "\(endpoint): HTTP \(h.statusCode) — повтор \(attempt + 1)/2")
                        try await Task.sleep(nanoseconds: API.retryDelayNanoseconds(attempt: attempt, retryAfter: retryAfter))
                        continue
                    }
                    AppLog.add("сеть", "\(endpoint): HTTP \(h.statusCode)")
                    if let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                        throw PostingError(text: errorText(obj))
                    }
                    throw PostingError(text: "Сервер вернул ошибку HTTP \(h.statusCode).")
                }
                guard !d.isEmpty else {
                    if retryableGET, attempt < 2 {
                        AppLog.add("сеть", "\(endpoint): пустой ответ — повтор \(attempt + 1)/2")
                        try await Task.sleep(nanoseconds: API.retryDelayNanoseconds(attempt: attempt, retryAfter: nil))
                        continue
                    }
                    throw PostingError(text: "Сервер вернул пустой ответ.")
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
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                guard retryableGET, attempt < 2, API.shouldRetry(error) else {
                    AppLog.add("сеть", "\(endpoint): \(error.localizedDescription)")
                    throw PostingError(text: networkErrorMessage(for: error.code))
                }
                AppLog.add("сеть", "\(endpoint): \(error.localizedDescription) — повтор \(attempt + 1)/2")
                try await Task.sleep(nanoseconds: API.retryDelayNanoseconds(attempt: attempt, retryAfter: nil))
            } catch {
                if Task.isCancelled { throw CancellationError() }
                AppLog.add("сеть", "\(endpoint): \(error.localizedDescription)")
                throw error
            }
        }
        throw PostingError(text: "Не удалось получить ответ сервера после нескольких попыток.")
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
        for cookie in storage.cookies(for: API.shared.baseURL) ?? [] {
            storage.deleteCookie(cookie)
        }
    }

    /// Проверяет именно серверную сессию, а не локальный флаг в настройках.
    /// При активном пасскоде сервер выдаёт режим без CAPTCHA.
    static func passSessionIsActive() async throws -> Bool {
        do {
            switch try await begin() {
            case .noCaptcha:
                return true
            case .captcha:
                return false
            }
        } catch {
            if error.localizedDescription.contains("Пасскод истёк") {
                return false
            }
            throw error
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

    static func validateDraft(_ draft: PostDraft) throws {
        guard !draft.board.isEmpty,
              draft.board.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              draft.thread >= 0 else {
            throw PostSubmissionFailure.rejected("Некорректная доска или номер треда.")
        }
        guard draft.comment.count <= PostingLimits.maxCommentCharacters else {
            throw PostSubmissionFailure.rejected("Текст превышает лимит в \(PostingLimits.maxCommentCharacters) символов.")
        }
        guard !draft.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !draft.files.isEmpty else {
            throw PostSubmissionFailure.rejected("Добавьте текст или вложение перед отправкой.")
        }
        guard draft.files.count <= AttachmentLimits.maxFiles else {
            throw PostSubmissionFailure.rejected("Максимум файлов: \(AttachmentLimits.maxFiles).")
        }

        let allowedMIMEs: Set<String> = [
            "image/jpeg", "image/png", "image/gif", "image/webp",
            "video/mp4", "video/webm", "video/x-matroska", "video/quicktime",
            "audio/ogg", "audio/mpeg", "audio/mp4", "audio/wav"
        ]
        let safeNameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        var totalBytes = 0
        for file in draft.files {
            guard !file.name.isEmpty,
                  file.name.unicodeScalars.allSatisfy({ safeNameCharacters.contains($0) }),
                  !file.name.hasPrefix("."),
                  !file.name.contains(".."),
                  allowedMIMEs.contains(file.mime),
                  file.data.count > 0 else {
                throw PostSubmissionFailure.rejected("Одно из вложений имеет недопустимое имя, формат или пустое содержимое.")
            }
            let (sum, overflow) = totalBytes.addingReportingOverflow(file.data.count)
            guard !overflow, sum <= AttachmentLimits.maxBytes else {
                throw PostSubmissionFailure.rejected("Общий размер вложений не должен превышать 40 МБ.")
            }
            totalBytes = sum
        }
    }

    static func post(
        draft d: PostDraft,
        captchaToken: String,
        challenge: Int?
    ) async throws -> PostSubmissionResult {
        try validateDraft(d)
        guard let u = API.shared.url("/user/posting?nc=1") else {
            throw PostSubmissionFailure.rejected("Неверный адрес сайта")
        }

        cleanupAbandonedUploadBodies()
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
        for file in d.files {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"file[]\"; filename=\"\(file.name)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(file.mime)\r\n\r\n".data(using: .utf8)!)
            body.append(file.data)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = jsonRequest(u)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(API.shared.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        let refPath = d.thread == 0 ? "/\(d.board)/" : "/\(d.board)/res/\(d.thread).html"
        request.setValue(API.shared.baseURL.absoluteString + refPath, forHTTPHeaderField: "Referer")
        request.timeoutInterval = d.files.isEmpty ? 60 : 180

        // Multipart-тело временно держим на диске: при отправке больших видео
        // URLSession не должен удерживать вторую полную копию всех вложений в памяти.
        let uploadURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-post-\(UUID().uuidString).body")
        do {
            try body.write(to: uploadURL, options: .atomic)
        } catch {
            throw PostSubmissionFailure.rejected(
                "Не удалось подготовить файлы к отправке: \(error.localizedDescription)"
            )
        }
        body.removeAll(keepingCapacity: false)
        defer { try? FileManager.default.removeItem(at: uploadURL) }

        // В отличие от GET-запросов, POST здесь не имеет автоматических повторов.
        // Любая сетевая ошибка после запуска запроса считается неопределённым
        // результатом: сервер мог принять пост до обрыва соединения.
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: uploadURL)
        } catch is CancellationError {
            throw PostSubmissionFailure.uncertain(
                "Отправка прервалась без подтверждения. Проверьте тред перед повторной публикацией."
            )
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled {
                throw PostSubmissionFailure.uncertain(
                    "Отправка прервалась без подтверждения. Проверьте тред перед повторной публикацией."
                )
            }
            throw PostSubmissionFailure.uncertain(
                networkErrorMessage(for: error.code)
                + " Неизвестно, успел ли сайт принять пост. Проверьте тред перед повтором."
            )
        } catch {
            throw PostSubmissionFailure.uncertain(
                "Не удалось получить подтверждение отправки. Проверьте тред перед повторной публикацией."
            )
        }

        return try parseSubmissionResponse(
            data: data,
            response: response,
            expectedHost: API.shared.baseURL.host ?? ""
        )
    }


    /// Удаляет временные multipart-файлы, оставшиеся после аварийного
    /// завершения приложения. Активные и недавние загрузки не затрагиваются.
    private static func cleanupAbandonedUploadBodies() {
        let directory = FileManager.default.temporaryDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for file in files where file.lastPathComponent.hasPrefix("reader2ch-post-")
            && file.pathExtension == "body" {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Отдельный разбор ответа позволяет тестировать все ветви подтверждения
    /// без реальных публикаций и не смешивать сетевой транспорт с бизнес-логикой.
    static func parseSubmissionResponse(
        data: Data,
        response: URLResponse,
        expectedHost: String
    ) throws -> PostSubmissionResult {
        guard let http = response as? HTTPURLResponse else {
            throw PostSubmissionFailure.uncertain(
                "Сервер не подтвердил результат отправки. Проверьте тред перед повтором."
            )
        }
        guard let actualHost = http.url?.host?.lowercased(),
              !expectedHost.isEmpty,
              actualHost == expectedHost.lowercased() else {
            throw PostSubmissionFailure.uncertain(
                "Сайт перенаправил отправку на неожиданный адрес. Проверьте тред и не повторяйте публикацию вслепую."
            )
        }

        let responseObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let object = responseObject {
            let resultIsSuccess = (object["result"] as? Int) == 1
                || (object["result"] as? String) == "1"
            if resultIsSuccess {
                let rawNumber = object["num"] ?? object["thread"]
                let number = (rawNumber as? Int) ?? (rawNumber as? String).flatMap(Int.init) ?? 0
                return number > 0 ? .posted(number) : .acceptedWithoutNumber
            }
        }

        if !(200..<300).contains(http.statusCode) {
            let message = responseObject.map(errorText)
                ?? "Сервер вернул ошибку HTTP \(http.statusCode)."
            if (400..<500).contains(http.statusCode),
               ![408, 409, 425].contains(http.statusCode) {
                throw PostSubmissionFailure.rejected(message)
            }
            throw PostSubmissionFailure.uncertain(
                message + " Неизвестно, успел ли сайт принять пост. Проверьте тред перед повтором."
            )
        }

        guard let object = responseObject else {
            throw PostSubmissionFailure.uncertain(
                "Сервер ответил, но приложение не смогло разобрать подтверждение. Проверьте тред перед повтором."
            )
        }

        throw PostSubmissionFailure.rejected(errorText(object))
    }

    private static func errorText(_ obj: [String: Any]) -> String {
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String, !m.isEmpty { return m }
        if let m = obj["message"] as? String, !m.isEmpty { return m }
        if let e = obj["error"] as? String, !e.isEmpty { return e }
        return "Сайт отклонил запрос: \(describe(obj))"
    }
}
