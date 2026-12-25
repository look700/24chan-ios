import Foundation

enum ReactionVoteError: LocalizedError {
    case alreadyVoted
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .alreadyVoted: return "Вы уже голосовали за этот пост."
        case .rejected(let message): return message
        }
    }
}

enum ArchiveThreadRefreshPolicy {
    static func shouldFetchFreshThread(isUpdate: Bool, hasCachedThread: Bool, hasArchivedThread: Bool) -> Bool {
        isUpdate || (!hasCachedThread && !hasArchivedThread)
    }
}

enum ArchiveDownloadAccounting {
    static func expectedTotalBytes(
        threadBytes: Int,
        resources: [(path: String, expectedSizeKB: Int)],
        resolveURL: (String) -> URL?
    ) -> Int64 {
        var seen = Set<String>()
        return resources.reduce(Int64(threadBytes)) { total, resource in
            guard !resource.path.isEmpty,
                  let url = resolveURL(resource.path),
                  seen.insert(url.absoluteString).inserted else { return total }
            return total + Int64(max(0, resource.expectedSizeKB)) * 1024
        }
    }
}

enum APIError: LocalizedError {
    case http(Int)
    case badURL
    case empty
    case invalidResponse
    case storageWriteFailed

    var errorDescription: String? {
        switch self {
        case .http(let code): return code == 404 ? "Не найдено (404). Тред мог утонуть." : "Ошибка сервера: \(code)"
        case .badURL: return "Неверный адрес"
        case .empty: return "Пустой ответ сервера"
        case .invalidResponse: return "Сервер вернул некорректный сетевой ответ"
        case .storageWriteFailed: return "Не удалось сохранить офлайн-копию. Проверьте свободное место на устройстве."
        }
    }
}

extension Error {
    /// Сервер ответил 404 (тред удалён или утонул).
    var isNotFound: Bool {
        if let e = self as? APIError, case .http(let code) = e { return code == 404 }
        return false
    }

    /// Понятное сообщение без подмены серверных ошибок отсутствием интернета.
    var readerUserMessage: String {
        if let error = self as? APIError {
            switch error {
            case .http(404): return "Тред не найден (404). Возможно, он удалён или утонул."
            case .http(429): return "Сервер ограничил частоту запросов (429). Попробуйте позже."
            case .http(503): return "Сервер временно недоступен (503)."
            case .http(let code) where code >= 500: return "Ошибка сервера (\(code)). Попробуйте позже."
            case .http(let code): return "Сервер вернул ошибку (\(code))."
            case .badURL: return "Не удалось сформировать адрес запроса."
            case .empty: return "Сервер вернул пустой ответ."
            case .invalidResponse: return "Сервер вернул данные в неожиданном формате."
            case .storageWriteFailed: return "Не удалось сохранить данные на устройстве."
            }
        }
        if let error = self as? URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                 .networkConnectionLost, .dnsLookupFailed, .cannotLoadFromNetwork:
                return "Нет подключения к серверу. Проверьте интернет-соединение."
            case .timedOut:
                return "Время ожидания ответа сервера истекло."
            default:
                return "Сетевая ошибка: \(error.localizedDescription)"
            }
        }
        return "Не удалось обновить тред: \(localizedDescription)"
    }
}

private actor FourChanRequestLimiter {
    static let shared = FourChanRequestLimiter()
    private var nextRequestAt = Date.distantPast
    private var nextThreadRequestAt: [String: Date] = [:]

    func wait(for url: URL) async throws {
        guard url.host?.lowercased() == "a.4cdn.org" else { return }
        try Task.checkCancellation()

        let now = Date()
        nextThreadRequestAt = nextThreadRequestAt.filter { $0.value > now }
        let threadKey = url.path.contains("/thread/") ? url.path : nil
        var scheduledAt = max(now, nextRequestAt)
        if let threadKey, let threadDate = nextThreadRequestAt[threadKey] {
            scheduledAt = max(scheduledAt, threadDate)
        }

        // 4chan: не чаще одного API-запроса в секунду и не чаще одного
        // обновления одного треда в десять секунд.
        nextRequestAt = scheduledAt.addingTimeInterval(1)
        if let threadKey {
            nextThreadRequestAt[threadKey] = scheduledAt.addingTimeInterval(10)
        }

        let delay = scheduledAt.timeIntervalSince(now)
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        try Task.checkCancellation()
    }
}

final class API {
    static let shared = API()

    // Более поздний запрос к тому же ресурсу имеет право обновлять дисковый кэш;
    // завершившийся позже старый запрос не должен перезаписать его устаревшим ответом.
    private let cacheRequestLock = NSLock()
    private var cacheRequestIDs: [String: UUID] = [:]

    private func beginCacheRequest(_ key: String) -> UUID {
        cacheRequestLock.lock()
        defer { cacheRequestLock.unlock() }
        let id = UUID()
        cacheRequestIDs[key] = id
        return id
    }

    @discardableResult
    private func writeCacheIfLatest(
        _ id: UUID,
        for requestKey: String,
        category: String,
        key: String,
        data: Data
    ) -> Bool {
        // Проверка и запись атомарны относительно запуска следующего запроса.
        cacheRequestLock.lock()
        defer { cacheRequestLock.unlock() }
        guard cacheRequestIDs[requestKey] == id else { return false }
        return DiskCache.write(category, key: key, data: data)
    }

    private func finishCacheRequest(_ id: UUID, for key: String) {
        cacheRequestLock.lock()
        defer { cacheRequestLock.unlock() }
        if cacheRequestIDs[key] == id { cacheRequestIDs.removeValue(forKey: key) }
    }

    private let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    var mediaUserAgent: String { userAgent }

    /// Единственный поддерживаемый адрес 2ch.
    /// Старый пользовательский ключ "host" намеренно игнорируется.
    var host: String { "2ch.su" }

    var baseURL: URL { URL(string: "https://\(host)") ?? URL(string: "https://2ch.su")! }

    /// Разделяем локальный кэш разных хостов; 4chan использует собственный API независимо от выбранного 2ch-хоста.
    func cacheNamespace(for board: String) -> String {
        FourChan.isFour(board) ? FourChan.apiHost : host
    }

    func cacheStorageKey(board: String, resource: String) -> String {
        "\(cacheNamespace(for: board))/\(board)/\(resource)"
    }

    func url(_ path: String) -> URL? {
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") {
            return URL(string: "https:\(value)")
        }
        if let parts = URLComponents(string: value), parts.scheme != nil {
            guard parts.scheme?.lowercased() == "https",
                  parts.user == nil, parts.password == nil,
                  let host = parts.host, !host.isEmpty else { return nil }
            return parts.url
        }
        guard let resolved = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              resolved.scheme == "https",
              resolved.host?.lowercased() == baseURL.host?.lowercased() else { return nil }
        return resolved
    }

    /// Разрешённая внешняя ссылка из текста поста. Не допускает javascript/file и URL с учётными данными.
    /// Старый домен 2ch.hk перенаправляем на актуальный 2ch.su.
    func externalURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil else { return nil }

        if host == "2ch.hk" || host.hasSuffix(".2ch.hk") {
            components.host = host == "2ch.hk" ? "2ch.su" : host.replacingOccurrences(of: ".2ch.hk", with: ".2ch.su")
            components.scheme = "https"
        } else if host == "4chan.org" || host.hasSuffix(".4chan.org") {
            components.scheme = "https"
        }
        return components.url
    }

    func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.timeoutInterval = UserDefaults.standard.bool(forKey: "slowConnection") ? 60 : 30
        if PrivacyMode.isEnabled {
            // URLSession.shared использует общий HTTP-кэш. Не читаем и не сохраняем
            // сетевые ответы, пока включён режим приватности.
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        }
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let value = referer(for: url) {
            req.setValue(value, forHTTPHeaderField: "Referer")
        }
        return req
    }

    /// Не передаём адрес 2ch сторонним хостам: Referer может раскрывать
    /// посещаемую доску/тред внешнему CDN или произвольному URL из ответа API.
    func referer(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host == "4cdn.org" || host.hasSuffix(".4cdn.org") || host == "4chan.org" || host.hasSuffix(".4chan.org") {
            return FourChan.webHost + "/"
        }
        guard host == self.host || host.hasSuffix(".\(self.host)") else { return nil }
        return baseURL.absoluteString + "/"
    }

    /// Адрес треда на сайте (для «Открыть» и «Поделиться»).
    func webURL(board: String, num: Int) -> URL? {
        if FourChan.isFour(board) { return FourChan.webURL(board: board, num: num) }
        return url("/\(board)/res/\(num).html")
    }

    /// Прямая ссылка на пост внутри треда: 2ch использует #номер,
    /// а 4chan — #pномер.
    func webURL(board: String, threadNum: Int, postNum: Int) -> URL? {
        guard postNum > 0,
              let threadURL = webURL(board: board, num: threadNum),
              var components = URLComponents(url: threadURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.fragment = FourChan.isFour(board) ? "p\(postNum)" : String(postNum)
        return components.url
    }

    // MARK: 4chan

    func fourBoards() async -> [Board]? {
        let requestID = beginCacheRequest("boards:4chan")
        defer { finishCacheRequest(requestID, for: "boards:4chan") }
        guard !Task.isCancelled,
              let url = URL(string: FourChan.apiHost + "/boards.json"),
              let data = try? await data(url),
              !Task.isCancelled,
              let list = FourChan.parseBoards(data) else { return nil }
        cacheBoards(list, source: "4chan", requestID: requestID)
        return list
    }

    private func cacheBoards(_ boards: [Board], source: String, requestID: UUID) {
        guard let data = try? JSONEncoder().encode(boards) else { return }
        writeCacheIfLatest(requestID, for: "boards:\(source)", category: "boards", key: source, data: data)
    }

    /// Офлайн-список досок может содержать много записей: не читаем файл
    /// и не декодируем JSON на главном потоке при сетевой ошибке.
    func cachedBoardsAsync(isFourChan: Bool) async -> [Board]? {
        let source = isFourChan ? "4chan" : "2ch"
        let worker = Task.detached(priority: .utility) { () -> [Board]? in
            guard !Task.isCancelled,
                  let data = DiskCache.read("boards", key: source),
                  !Task.isCancelled,
                  let boards = try? JSONDecoder().decode([Board].self, from: data),
                  !boards.isEmpty else { return nil }
            return boards
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Повторяет только безопасные GET-запросы при временных сетевых и серверных сбоях.
    static func shouldRetry(_ error: Error) -> Bool {
        if let apiError = error as? APIError {
            switch apiError {
            case .http(let code):
                return [408, 425, 429, 500, 502, 503, 504].contains(code)
            case .empty:
                return true
            default:
                return false
            }
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost,
             .networkConnectionLost, .notConnectedToInternet,
             .dnsLookupFailed, .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }

    static func retryAfterInterval(_ value: String) -> TimeInterval? {
        if let seconds = TimeInterval(value), seconds >= 0 { return seconds }
        // Retry-After также может содержать HTTP-date, а не только число секунд.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        guard let date = formatter.date(from: value) else { return nil }
        return date.timeIntervalSinceNow
    }

    /// Не считаем HTTP 2xx успешной загрузкой, если сервер фактически не передал файл.
    static func isNonEmptyDownloadFile(at url: URL) -> Bool {
        DiskCache.isNonEmptyRegularFile(at: url)
    }

    static func retryDelayNanoseconds(attempt: Int, retryAfter: TimeInterval?) -> UInt64 {
        if let retryAfter, retryAfter > 0 {
            return UInt64(min(retryAfter, 30) * 1_000_000_000)
        }
        return UInt64(400_000_000 * (1 << attempt))
    }

    func data(_ url: URL) async throws -> Data {
        // Этот метод используется для GET. Не повторяем POST: после таймаута
        // сервер мог уже принять сообщение, и повтор создаст дубликат.
        for attempt in 0..<3 {
            var retryAfter: TimeInterval?
            do {
                try await FourChanRequestLimiter.shared.wait(for: url)
                let (data, response) = try await URLSession.shared.data(for: request(url))
                guard let http = response as? HTTPURLResponse else {
                    throw APIError.invalidResponse
                }
                if !(200..<300).contains(http.statusCode) {
                    if http.statusCode == 429,
                       let value = http.value(forHTTPHeaderField: "Retry-After") {
                        retryAfter = Self.retryAfterInterval(value)
                    }
                    throw APIError.http(http.statusCode)
                }
                guard !data.isEmpty else { throw APIError.empty }
                return data
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                guard attempt < 2, Self.shouldRetry(error) else {
                    logNet(error.localizedDescription, url)
                    throw error
                }
                logNet("\(error.localizedDescription) — повтор \(attempt + 1)/2", url)
                try await Task.sleep(
                    nanoseconds: Self.retryDelayNanoseconds(attempt: attempt, retryAfter: retryAfter)
                )
            }
        }
        throw APIError.empty
    }

    /// Условный GET для API, поддерживающего Last-Modified. При 304 тело не передаётся.
    private func conditionalData(_ url: URL, ifModifiedSince: String?) async throws -> (data: Data?, lastModified: String?) {
        var req = request(url)
        if let ifModifiedSince, !PrivacyMode.isEnabled {
            req.setValue(ifModifiedSince, forHTTPHeaderField: "If-Modified-Since")
        }
        for attempt in 0..<3 {
            var retryAfter: TimeInterval?
            do {
                try await FourChanRequestLimiter.shared.wait(for: url)
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
                if http.statusCode == 304 {
                    return (nil, http.value(forHTTPHeaderField: "Last-Modified") ?? ifModifiedSince)
                }
                if !(200..<300).contains(http.statusCode) {
                    if http.statusCode == 429, let value = http.value(forHTTPHeaderField: "Retry-After") {
                        retryAfter = Self.retryAfterInterval(value)
                    }
                    throw APIError.http(http.statusCode)
                }
                guard !data.isEmpty else { throw APIError.empty }
                return (data, http.value(forHTTPHeaderField: "Last-Modified"))
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < 2, Self.shouldRetry(error) else {
                    logNet(error.localizedDescription, url)
                    throw error
                }
                try await Task.sleep(nanoseconds: Self.retryDelayNanoseconds(attempt: attempt, retryAfter: retryAfter))
            }
        }
        throw APIError.empty
    }

    /// Загружает GET-файл с той же политикой повторов, что и JSON/API-запросы.
    /// Временный файл удаляется при HTTP-ошибке, отмене и перед каждой повторной попыткой.
    func download(_ url: URL) async throws -> (URL, HTTPURLResponse) {
        for attempt in 0..<3 {
            var retryAfter: TimeInterval?
            var temporaryURL: URL?
            do {
                let (fileURL, response) = try await URLSession.shared.download(for: request(url))
                temporaryURL = fileURL
                guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
                guard (200..<300).contains(http.statusCode) else {
                    if http.statusCode == 429, let value = http.value(forHTTPHeaderField: "Retry-After") {
                        retryAfter = Self.retryAfterInterval(value)
                    }
                    throw APIError.http(http.statusCode)
                }
                guard Self.isNonEmptyDownloadFile(at: fileURL) else { throw APIError.empty }
                try Task.checkCancellation()
                return (fileURL, http)
            } catch {
                if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < 2, Self.shouldRetry(error) else {
                    logNet(error.localizedDescription, url)
                    throw error
                }
                logNet("\(error.localizedDescription) — повтор \(attempt + 1)/2", url)
                try await Task.sleep(nanoseconds: Self.retryDelayNanoseconds(attempt: attempt, retryAfter: retryAfter))
            }
        }
        throw APIError.empty
    }
    /// Пишет в журнал сетевую ошибку (для картинок и видео 404 не считается ошибкой).
    private func logNet(_ text: String, _ url: URL) {
        let ext = url.pathExtension.lowercased()
        let media = ["jpg", "jpeg", "png", "gif", "webp", "mp4", "webm", "mkv", "mov"].contains(ext)
        if media && text == "HTTP 404" { return }
        AppLog.add("сеть", "\(url.host ?? "") \(url.path): \(text)")
    }

    private func decode<T: Decodable>(_ type: T.Type, from d: Data, what: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: d)
        } catch {
            AppLog.add("разбор", "\(what): \(error)")
            throw error
        }
    }

    // MARK: Доски

    func boards() async -> [Board]? {
        let requestID = beginCacheRequest("boards:2ch")
        defer { finishCacheRequest(requestID, for: "boards:2ch") }
        for path in ["/api/mobile/v2/boards", "/makaba/mobile.fcgi?task=get_boards"] {
            guard !Task.isCancelled else { return nil }
            guard let url = url(path) else { continue }
            guard let d = try? await data(url) else {
                if Task.isCancelled { return nil }
                continue
            }
            guard !Task.isCancelled else { return nil }

            if let arr = try? JSONDecoder().decode([Board].self, from: d) {
                let list = arr.filter { !$0.id.isEmpty }
                if !list.isEmpty {
                    cacheBoards(list, source: "2ch", requestID: requestID)
                    return list
                }
            }
            if let dict = try? JSONDecoder().decode([String: [Board]].self, from: d) {
                let list = dict.values.flatMap { $0 }.filter { !$0.id.isEmpty }
                    .sorted { ($0.category, $0.id) < ($1.category, $1.id) }
                if !list.isEmpty {
                    cacheBoards(list, source: "2ch", requestID: requestID)
                    return list
                }
            }
        }
        return nil
    }

    /// Отправляет голос напрямую, без общей retry-логики: endpoint является GET,
    /// но меняет состояние на сервере, поэтому повтор после таймаута небезопасен.
    func vote(board: String, post: Int, dislike: Bool) async throws {
        guard !FourChan.isFour(board),
              var components = URLComponents(url: baseURL.appendingPathComponent("api").appendingPathComponent(dislike ? "dislike" : "like"), resolvingAgainstBaseURL: false) else {
            throw APIError.badURL
        }
        components.queryItems = [
            URLQueryItem(name: "board", value: board),
            URLQueryItem(name: "num", value: String(post))
        ]
        guard let url = components.url else { throw APIError.badURL }
        var req = request(url)
        req.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw APIError.http(http.statusCode) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] as? Int else { throw APIError.invalidResponse }
        if result == 1 { return }
        let error = object["error"] as? [String: Any]
        if (error?["code"] as? Int) == -4 { throw ReactionVoteError.alreadyVoted }
        throw ReactionVoteError.rejected(error?["message"] as? String ?? "Сервер отклонил голос.")
    }

    // MARK: Каталог

    private struct CatalogResponse: Decodable, Sendable {
        let threads: [CatalogThread]
    }

    func catalog(board: String, byNum: Bool) async throws -> [CatalogThread] {
        let file = byNum ? "catalog_num.json" : "catalog.json"
        let cacheKey = cacheStorageKey(board: board, resource: file)
        let requestID = beginCacheRequest("catalog:\(cacheKey)")
        defer { finishCacheRequest(requestID, for: "catalog:\(cacheKey)") }

        if FourChan.isFour(board) {
            guard let u = URL(string: "\(FourChan.apiHost)/\(FourChan.raw(board))/catalog.json") else { throw APIError.badURL }
            let raw = try await data(u)
            try Task.checkCancellation()
            let converted = try FourChan.catalogJSON(raw, board: board, byNum: byNum)
            let list = try decode(CatalogResponse.self, from: converted, what: "каталог \(board)").threads
            writeCacheIfLatest(requestID, for: "catalog:\(cacheKey)", category: "catalog", key: cacheKey, data: converted)
            return list
        }
        guard let url = url("/\(board)/\(file)") else { throw APIError.badURL }
        let d = try await data(url)
        try Task.checkCancellation()
        let threads = try decode(CatalogResponse.self, from: d, what: "каталог \(board)").threads
        writeCacheIfLatest(requestID, for: "catalog:\(cacheKey)", category: "catalog", key: cacheKey, data: d)
        return threads
    }

    /// Чтение и JSON-декодирование кэшированного каталога вне главного потока.
    func cachedCatalogAsync(board: String, byNum: Bool) async -> [CatalogThread]? {
        let file = byNum ? "catalog_num.json" : "catalog.json"
        let cacheKey = cacheStorageKey(board: board, resource: file)
        let worker = Task.detached(priority: .utility) { () -> [CatalogThread]? in
            guard !Task.isCancelled,
                  let data = DiskCache.read("catalog", key: cacheKey),
                  !Task.isCancelled else { return nil }
            return try? JSONDecoder().decode(CatalogResponse.self, from: data).threads
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    // MARK: Тред

    private struct ThreadResponse: Decodable, Sendable {
        struct Inner: Decodable, Sendable { let posts: [Post] }
        let threads: [Inner]
    }

    /// Makaba mobile API returns posts starting at the requested post number.
    /// Merge by post number so the boundary post can be refreshed without duplication.
    static func mergeThreadJSON(existing: Data, delta: Data) throws -> Data {
        guard let existingRoot = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              let oldThreads = existingRoot["threads"] as? [[String: Any]],
              let oldPosts = oldThreads.first?["posts"] as? [[String: Any]],
              let deltaRoot = try JSONSerialization.jsonObject(with: delta) as? [String: Any],
              let result = deltaRoot["result"] as? NSNumber, result.intValue == 1,
              let deltaPosts = deltaRoot["posts"] as? [[String: Any]] else {
            throw APIError.invalidResponse
        }
        func postNumber(_ post: [String: Any]) -> Int? {
            if let value = post["num"] as? Int { return value }
            if let value = post["num"] as? String { return Int(value) }
            if let value = post["num"] as? NSNumber { return value.intValue }
            return nil
        }
        var byNumber: [Int: [String: Any]] = [:]
        for post in oldPosts + deltaPosts {
            if let number = postNumber(post) { byNumber[number] = post }
        }
        guard !byNumber.isEmpty else { throw APIError.empty }
        let merged = byNumber.keys.sorted().compactMap { byNumber[$0] }
        return try JSONSerialization.data(withJSONObject: ["threads": [["posts": merged]]])
    }

    func pruneThreadMetadata(now: Date = Date(), retention: TimeInterval = 30 * 24 * 60 * 60) {
        let defaults = UserDefaults.standard
        let values = defaults.dictionaryRepresentation()
        let lastUsedPrefix = "threadMetadataLastUsed."
        let fullRefreshPrefix = "threadFullRefreshAt."
        let validatorPrefix = "threadLastModified."
        let lastUsedKeys = values.keys.filter { $0.hasPrefix(lastUsedPrefix) }
        var keysToRemove = Set<String>()
        var trackedSuffixes = Set<String>()

        for key in lastUsedKeys {
            let suffix = String(key.dropFirst(lastUsedPrefix.count))
            trackedSuffixes.insert(suffix)
            let timestamp = values[key] as? Double ?? 0
            if timestamp <= 0 || now.timeIntervalSince1970 - timestamp > retention {
                keysToRemove.insert(key)
                keysToRemove.insert(fullRefreshPrefix + suffix)
                keysToRemove.insert(validatorPrefix + suffix)
            }
        }

        // Старые версии не записывали время последнего использования. Их валидаторы
        // безопасно удалить: следующий запрос просто получит полный свежий ответ.
        for prefix in [fullRefreshPrefix, validatorPrefix] {
            for key in values.keys where key.hasPrefix(prefix) {
                let suffix = String(key.dropFirst(prefix.count))
                if !trackedSuffixes.contains(suffix) { keysToRemove.insert(key) }
            }
        }
        for key in keysToRemove { defaults.removeObject(forKey: key) }
    }

    func thread(board: String, num: Int, forceFullRefresh: Bool = false) async throws -> [Post] {
        let cacheKey = cacheStorageKey(board: board, resource: String(num))
        if !PrivacyMode.isEnabled {
            // Не записываем UserDefaults на каждый автоопрос треда: одного обновления
            // отметки в час достаточно для 30-дневной очистки неиспользуемых ключей.
            let defaults = UserDefaults.standard
            let lastUsedKey = "threadMetadataLastUsed.\(cacheKey)"
            let now = Date().timeIntervalSince1970
            if now - defaults.double(forKey: lastUsedKey) >= 60 * 60 {
                defaults.set(now, forKey: lastUsedKey)
            }
        }
        let requestID = beginCacheRequest("thread:\(cacheKey)")
        defer { finishCacheRequest(requestID, for: "thread:\(cacheKey)") }

        if FourChan.isFour(board) {
            guard let u = URL(string: "\(FourChan.apiHost)/\(FourChan.raw(board))/thread/\(num).json") else { throw APIError.badURL }
            let cachedData = DiskCache.read("threads", key: cacheKey)
            let validatorKey = "threadLastModified.\(cacheKey)"
            let validator = cachedData == nil || PrivacyMode.isEnabled
                ? nil
                : UserDefaults.standard.string(forKey: validatorKey)
            let response = try await conditionalData(u, ifModifiedSince: validator)
            try Task.checkCancellation()
            if let raw = response.data {
                let converted = try FourChan.threadJSON(raw, board: board)
                let posts = try decode(ThreadResponse.self, from: converted, what: "тред \(board)/\(num)").threads.first?.posts ?? []
                if posts.isEmpty { throw APIError.empty }
                let didCache = writeCacheIfLatest(requestID, for: "thread:\(cacheKey)", category: "threads", key: cacheKey, data: converted)
                if !PrivacyMode.isEnabled, didCache, let lastModified = response.lastModified {
                    UserDefaults.standard.set(lastModified, forKey: validatorKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: validatorKey)
                }
                return posts
            }
            if let cachedData,
               let cachedResponse = try? decode(ThreadResponse.self, from: cachedData, what: "кэш треда"),
               let posts = cachedResponse.threads.first?.posts, !posts.isEmpty {
                if !PrivacyMode.isEnabled, let lastModified = response.lastModified {
                    UserDefaults.standard.set(lastModified, forKey: validatorKey)
                }
                return posts
            }
            // A 304 is useful only while the matching local snapshot is readable.
            // If the cache is damaged, retry once without a validator to recover it.
            UserDefaults.standard.removeObject(forKey: validatorKey)
            let recovery = try await conditionalData(u, ifModifiedSince: nil)
            guard let recoveredData = recovery.data else { throw APIError.empty }
            let converted = try FourChan.threadJSON(recoveredData, board: board)
            let recoveredPosts = try decode(ThreadResponse.self, from: converted, what: "восстановление кэша треда").threads.first?.posts ?? []
            guard !recoveredPosts.isEmpty else { throw APIError.empty }
            let didCache = writeCacheIfLatest(requestID, for: "thread:\(cacheKey)", category: "threads", key: cacheKey, data: converted)
            if !PrivacyMode.isEnabled, didCache, let lastModified = recovery.lastModified {
                UserDefaults.standard.set(lastModified, forKey: validatorKey)
            }
            return recoveredPosts
        }

        let cachedData = DiskCache.read("threads", key: cacheKey)
        let fullRefreshKey = "threadFullRefreshAt.\(cacheKey)"
        let lastFullRefresh = UserDefaults.standard.double(forKey: fullRefreshKey)
        let shouldRefreshFully = forceFullRefresh || cachedData == nil || lastFullRefresh <= 0
            || Date().timeIntervalSince1970 - lastFullRefresh >= 900

        if let cachedData, !shouldRefreshFully,
           let cachedResponse = try? decode(ThreadResponse.self, from: cachedData, what: "кэш треда"),
           let cachedPosts = cachedResponse.threads.first?.posts,
           let lastPost = cachedPosts.last, lastPost.num > 0,
           let deltaURL = url("/api/mobile/v2/after/\(board)/\(num)/\(lastPost.num)") {
            do {
                let delta = try await data(deltaURL)
                try Task.checkCancellation()
                let mergedData = try Self.mergeThreadJSON(existing: cachedData, delta: delta)
                let posts = try decode(ThreadResponse.self, from: mergedData, what: "обновление треда \(board)/\(num)").threads.first?.posts ?? []
                guard !posts.isEmpty else { throw APIError.empty }
                writeCacheIfLatest(requestID, for: "thread:\(cacheKey)", category: "threads", key: cacheKey, data: mergedData)
                return posts
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                if let apiError = error as? APIError {
                    switch apiError {
                    case .http(404), .http(405), .invalidResponse, .empty:
                        AppLog.add("сеть", "Инкрементальное обновление \(board)/\(num) недоступно; запрашиваем полный тред.")
                    default:
                        throw error
                    }
                } else {
                    throw error
                }
            }
        }

        guard let threadURL = url("/\(board)/res/\(num).json") else { throw APIError.badURL }
        let freshData = try await data(threadURL)
        try Task.checkCancellation()
        let posts = try decode(ThreadResponse.self, from: freshData, what: "тред \(board)/\(num)").threads.first?.posts ?? []
        if posts.isEmpty { throw APIError.empty }
        let didCache = writeCacheIfLatest(requestID, for: "thread:\(cacheKey)", category: "threads", key: cacheKey, data: freshData)
        if !PrivacyMode.isEnabled, didCache {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: fullRefreshKey)
        }
        return posts
    }

    /// Явно сохраняет тред в постоянный офлайн-архив, не зависящий от обычной очистки кэша.
    struct ArchiveResult {
        let bytes: Int
        let missingFiles: Int
    }

    struct ArchiveEstimate: Sendable {
        let posts: Int
        let media: Int
        let bytes: Int
    }

    /// Получает структуру треда заранее и оценивает объём до начала скачивания.
    /// Учитываются JSON и известные размеры оригиналов; миниатюры могут немного увеличить итог.
    func estimateArchiveThread(board: String, num: Int, refresh: Bool = false) async throws -> ArchiveEstimate {
        let key = cacheStorageKey(board: board, resource: String(num))
        let hasCachedThread = DiskCache.read("threads", key: key) != nil
        let hasArchivedThread = DiskCache.read("archiveThreads", key: key) != nil
        if ArchiveThreadRefreshPolicy.shouldFetchFreshThread(
            isUpdate: refresh,
            hasCachedThread: hasCachedThread,
            hasArchivedThread: hasArchivedThread
        ) {
            _ = try await thread(board: board, num: num, forceFullRefresh: refresh)
        }
        guard let data = DiskCache.read("threads", key: key)
            ?? DiskCache.read("archiveThreads", key: key) else { throw APIError.empty }
        let posts = try decode(ThreadResponse.self, from: data, what: "тред \(board)/\(num)").threads.first?.posts ?? []
        guard !posts.isEmpty else { throw APIError.empty }

        var seen = Set<String>()
        var mediaCount = 0
        var mediaBytes = 0
        for file in posts.flatMap(\.files) {
            guard let mediaURL = url(file.path) else { continue }
            let mediaKey = mediaURL.absoluteString
            guard seen.insert(mediaKey).inserted else { continue }
            mediaCount += 1
            if DiskCache.localURL("archiveMedia", key: mediaKey) == nil {
                mediaBytes += max(0, file.size) * 1024
            }
        }
        return ArchiveEstimate(posts: posts.count, media: mediaCount, bytes: data.count + mediaBytes)
    }

    func archiveThread(
        board: String,
        num: Int,
        control: ArchiveDownloadControl? = nil,
        progress: (@Sendable (ArchiveDownloadProgress) -> Void)? = nil
    ) async throws -> ArchiveResult {
        try await control?.waitIfPaused()
        let key = cacheStorageKey(board: board, resource: String(num))
        if DiskCache.read("threads", key: key) == nil,
           DiskCache.read("archiveThreads", key: key) == nil {
            _ = try await thread(board: board, num: num)
        }
        guard let data = DiskCache.read("threads", key: key)
            ?? DiskCache.read("archiveThreads", key: key) else { throw APIError.empty }

        let posts = (try? JSONDecoder().decode(ThreadResponse.self, from: data).threads.first?.posts) ?? []
        let files = posts.flatMap { $0.files }
        let resources: [(path: String, expectedSizeKB: Int, required: Bool, fileID: String)] = files.flatMap { file in
            [
                (path: file.path, expectedSizeKB: file.size, required: true, fileID: file.id),
                (path: file.thumbnail, expectedSizeKB: 0, required: false, fileID: file.id)
            ]
        }
        var seen = Set<String>()
        var failedMediaKeys = Set<String>()
        var requiredMediaKeys = Set<String>()
        var missingRequiredFiles = Set<String>()
        var pendingMedia: [(key: String, url: URL)] = []
        defer { pendingMedia.forEach { try? FileManager.default.removeItem(at: $0.url) } }
        var totalBytes = data.count
        var completedResources = 0
        let totalResources = resources.count
        let expectedTotalBytes = ArchiveDownloadAccounting.expectedTotalBytes(
            threadBytes: data.count,
            resources: resources.map { (path: $0.path, expectedSizeKB: $0.expectedSizeKB) },
            resolveURL: { self.url($0) }
        )
        var completedMediaBytes: Int64 = 0

        func report(bytesWritten: Int64 = 0, expectedBytes: Int64 = 0, fileName: String? = nil) {
            progress?(ArchiveDownloadProgress(
                completedResources: completedResources,
                totalResources: totalResources,
                bytesWritten: bytesWritten,
                expectedBytes: expectedBytes,
                totalBytesWritten: Int64(data.count) + completedMediaBytes + bytesWritten,
                totalExpectedBytes: expectedTotalBytes,
                currentFileName: fileName
            ))
        }
        report()

        for resource in resources {
            try Task.checkCancellation()
            try await control?.waitIfPaused()
            guard !resource.path.isEmpty else {
                if resource.required { missingRequiredFiles.insert(resource.fileID) }
                completedResources += 1
                report()
                continue
            }
            guard let mediaURL = url(resource.path) else {
                if resource.required { missingRequiredFiles.insert(resource.fileID) }
                completedResources += 1
                report()
                continue
            }
            let mediaKey = mediaURL.absoluteString
            if resource.required { requiredMediaKeys.insert(mediaKey) }
            guard seen.insert(mediaKey).inserted else {
                completedResources += 1
                report()
                continue
            }
            if let existingURL = DiskCache.localURL("archiveMedia", key: mediaKey) {
                let existingBytes = (try? existingURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                totalBytes += existingBytes
                completedMediaBytes += Int64(max(0, existingBytes))
                completedResources += 1
                report()
                continue
            }
            if let available = DiskCache.availableCapacityBytes(), resource.expectedSizeKB > 0 {
                let expected = Double(resource.expectedSizeKB) * 1024
                let reserve = 16.0 * 1024 * 1024
                if Double(available) < expected * 1.15 + reserve {
                    failedMediaKeys.insert(mediaKey)
                    completedResources += 1
                    report()
                    continue
                }
            }
            do {
                let completedBeforeDownload = completedResources
                let completedBytesBeforeDownload = completedMediaBytes
                let (temporaryURL, _) = try await self.download(
                    mediaURL,
                    controlledBy: control,
                    progress: { written, expected in
                        progress?(ArchiveDownloadProgress(
                            completedResources: completedBeforeDownload,
                            totalResources: totalResources,
                            bytesWritten: written,
                            expectedBytes: expected > 0 ? expected : Int64(max(0, resource.expectedSizeKB)) * 1024,
                            totalBytesWritten: Int64(data.count) + completedBytesBeforeDownload + written,
                            totalExpectedBytes: expectedTotalBytes,
                            currentFileName: mediaURL.lastPathComponent
                        ))
                    }
                )
                pendingMedia.append((key: mediaKey, url: temporaryURL))
                let downloadedBytes = (try? temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                completedMediaBytes += Int64(max(0, downloadedBytes))
                completedResources += 1
                report()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedMediaKeys.insert(mediaKey)
                completedResources += 1
                report()
            }
        }

        try Task.checkCancellation()
        // До завершения загрузки файлы остаются во временной папке. Отмена не создаёт
        // частичную запись архива и не оставляет недокачанный новый тред в списке.
        for item in pendingMedia {
            if DiskCache.writeFile("archiveMedia", key: item.key, from: item.url, moveSource: true),
               let savedURL = DiskCache.localURL("archiveMedia", key: item.key) {
                totalBytes += (try? savedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            } else {
                failedMediaKeys.insert(item.key)
            }
        }
        guard DiskCache.write("archiveThreads", key: key, data: data) else {
            throw APIError.storageWriteFailed
        }
        let missingFiles = missingRequiredFiles.count + requiredMediaKeys.intersection(failedMediaKeys).count
        return ArchiveResult(bytes: totalBytes, missingFiles: missingFiles)
    }

    func download(
        _ url: URL,
        controlledBy control: ArchiveDownloadControl?,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        guard let control else { return try await download(url) }
        for attempt in 0..<3 {
            do {
                let downloader = ControlledArchiveMediaDownload(control: control, progress: progress)
                let result = try await downloader.run(request: request(url))
                try Task.checkCancellation()
                return result
            } catch let failure as ArchiveHTTPError {
                let apiError = APIError.http(failure.statusCode)
                guard attempt < 2, Self.shouldRetry(apiError) else { throw apiError }
                logNet("\(apiError.localizedDescription) — повтор \(attempt + 1)/2", url)
                try await Task.sleep(
                    nanoseconds: Self.retryDelayNanoseconds(attempt: attempt, retryAfter: failure.retryAfter)
                )
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                guard attempt < 2, Self.shouldRetry(error) else {
                    logNet(error.localizedDescription, url)
                    throw error
                }
                logNet("\(error.localizedDescription) — повтор \(attempt + 1)/2", url)
                try await Task.sleep(nanoseconds: Self.retryDelayNanoseconds(attempt: attempt, retryAfter: nil))
            }
        }
        throw APIError.empty
    }

    /// Чтение и декодирование постоянной копии на utility-потоке.
    func cachedArchivedThreadAsync(board: String, num: Int) async -> [Post]? {
        let cacheKey = cacheStorageKey(board: board, resource: String(num))
        let worker = Task.detached(priority: .utility) { () -> [Post]? in
            guard !Task.isCancelled,
                  let data = DiskCache.read("archiveThreads", key: cacheKey, allowPrivacyRead: true),
                  !Task.isCancelled,
                  let decoded = try? JSONDecoder().decode(ThreadResponse.self, from: data),
                  let posts = decoded.threads.first?.posts,
                  !posts.isEmpty else { return nil }
            return posts
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Только постоянная копия треда из архива — без подмены обычным кэшем.
    func cachedArchivedThread(board: String, num: Int, allowPrivacyRead: Bool = true) -> [Post]? {
        let cacheKey = cacheStorageKey(board: board, resource: String(num))
        guard let d = DiskCache.read("archiveThreads", key: cacheKey, allowPrivacyRead: allowPrivacyRead),
              let decoded = try? JSONDecoder().decode(ThreadResponse.self, from: d),
              let posts = decoded.threads.first?.posts, !posts.isEmpty else { return nil }
        return posts
    }

    /// Офлайн-снимок треда может быть большим: читаем и декодируем его на utility-потоке.
    func cachedThreadAsync(board: String, num: Int) async -> [Post]? {
        let cacheKey = cacheStorageKey(board: board, resource: String(num))
        let worker = Task.detached(priority: .utility) { () -> [Post]? in
            if Task.isCancelled { return nil }
            if let data = DiskCache.read("archiveThreads", key: cacheKey),
               !Task.isCancelled,
               let decoded = try? JSONDecoder().decode(ThreadResponse.self, from: data),
               let posts = decoded.threads.first?.posts, !posts.isEmpty {
                return posts
            }
            guard !Task.isCancelled,
                  let data = DiskCache.read("threads", key: cacheKey),
                  !Task.isCancelled,
                  let decoded = try? JSONDecoder().decode(ThreadResponse.self, from: data),
                  let posts = decoded.threads.first?.posts, !posts.isEmpty else { return nil }
            return posts
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
