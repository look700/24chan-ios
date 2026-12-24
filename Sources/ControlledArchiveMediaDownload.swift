import Foundation

struct ArchiveHTTPError: LocalizedError {
    let statusCode: Int
    let retryAfter: TimeInterval?

    var errorDescription: String? {
        APIError.http(statusCode).localizedDescription
    }
}

struct ArchiveDownloadProgress: Sendable {
    let completedResources: Int
    let totalResources: Int
    let bytesWritten: Int64
    let expectedBytes: Int64
    let totalBytesWritten: Int64
    let totalExpectedBytes: Int64
    let currentFileName: String?
}

/// Управляет последовательной загрузкой архива. suspend() останавливает и текущий файл.
final class ArchiveDownloadControl: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var cancelled = false
    private var activeTask: URLSessionDownloadTask?
    private var taskSuspended = false
    private var pauseContinuation: CheckedContinuation<Void, Error>?

    func pause() {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, !paused else { return }
        paused = true
        if let activeTask, !taskSuspended {
            activeTask.suspend()
            taskSuspended = true
        }
    }

    func resume() {
        lock.lock()
        let shouldResume = paused && !cancelled
        paused = false
        if shouldResume, let activeTask, taskSuspended {
            activeTask.resume()
            taskSuspended = false
        }
        let continuation = pauseContinuation
        pauseContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = activeTask
        let continuation = pauseContinuation
        pauseContinuation = nil
        lock.unlock()
        task?.cancel()
        continuation?.resume(throwing: CancellationError())
    }

    func waitIfPaused() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
            } else if paused {
                pauseContinuation = continuation
                lock.unlock()
            } else {
                lock.unlock()
                continuation.resume()
            }
        }
    }

    fileprivate func attach(_ task: URLSessionDownloadTask) {
        lock.lock()
        activeTask = task
        taskSuspended = false
        task.resume()
        if paused && !cancelled {
            task.suspend()
            taskSuspended = true
        }
        if cancelled { task.cancel() }
        lock.unlock()
    }

    fileprivate func detach(_ task: URLSessionDownloadTask) {
        lock.lock()
        if activeTask === task {
            activeTask = nil
            taskSuspended = false
        }
        lock.unlock()
    }
}

final class ControlledArchiveMediaDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let control: ArchiveDownloadControl
    private let progress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var downloadedURL: URL?
    private var response: HTTPURLResponse?
    private var failure: Error?

    init(control: ArchiveDownloadControl, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.control = control
        self.progress = progress
    }

    func run(request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        try await control.waitIfPaused()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.task = task
                lock.unlock()
                control.attach(task)
            }
        } onCancel: {
            control.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            lock.lock(); failure = APIError.invalidResponse; lock.unlock()
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(API.retryAfterInterval)
            lock.lock()
            failure = ArchiveHTTPError(statusCode: http.statusCode, retryAfter: retryAfter)
            lock.unlock()
            return
        }
        guard API.isNonEmptyDownloadFile(at: location) else {
            lock.lock(); failure = APIError.empty; lock.unlock()
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader2ch-archive-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            lock.lock()
            downloadedURL = destination
            response = http
            lock.unlock()
        } catch {
            lock.lock(); failure = error; lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let resultURL = downloadedURL
        let resultResponse = response
        let failure = self.failure ?? error
        let downloadTask = self.task
        self.task = nil
        lock.unlock()

        if let downloadTask { control.detach(downloadTask) }
        session.finishTasksAndInvalidate()
        if let failure {
            if let resultURL { try? FileManager.default.removeItem(at: resultURL) }
            if (failure as? URLError)?.code == .cancelled || Task.isCancelled {
                continuation?.resume(throwing: CancellationError())
            } else {
                continuation?.resume(throwing: failure)
            }
        } else if let resultURL, let resultResponse {
            continuation?.resume(returning: (resultURL, resultResponse))
        } else {
            continuation?.resume(throwing: APIError.empty)
        }
    }
}
