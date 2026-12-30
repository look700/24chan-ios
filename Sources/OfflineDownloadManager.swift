import SwiftUI

/// Ограничивает частоту UI-обновлений прогресса при загрузке больших файлов.
private final class ArchiveProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastEmission = 0.0
    private let interval: TimeInterval = 0.12

    func shouldEmit(force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastEmission >= interval else { return false }
        lastEmission = now
        return true
    }
}

struct OfflineDownloadConfirmation: Identifiable {
    let ref: ThreadRef
    let estimate: API.ArchiveEstimate
    let isUpdate: Bool
    var id: String { "\(ref.board)/\(ref.num)" }

    var message: String {
        let action = isUpdate ? "Обновить сохранённую копию" : "Сохранить тред для просмотра без интернета"
        return "\(action)?\n\(estimate.posts) постов · \(estimate.media) вложений\nПримерный размер: \(DiskCache.sizeText(estimate.bytes)). Миниатюры могут немного увеличить итоговый объём."
    }
}

struct OfflineDownloadJob: Identifiable {
    let ref: ThreadRef
    let startedAt: Date
    var completedResources = 0
    var totalResources = 0
    var bytesWritten: Int64 = 0
    var expectedBytes: Int64 = 0
    var totalBytesWritten: Int64 = 0
    var totalExpectedBytes: Int64 = 0
    var bytesPerSecond: Double = 0
    var currentFileName: String?
    var isPaused = false
    var isCancelling = false
    var error: String?

    var id: String { "\(ref.board)/\(ref.num)" }
    var fractionCompleted: Double {
        guard totalResources > 0 else { return 0 }
        let current = expectedBytes > 0 ? min(1, Double(bytesWritten) / Double(expectedBytes)) : 0
        return min(1, (Double(completedResources) + current) / Double(totalResources))
    }
}

struct OfflineDownloadRecoveryRecord: Codable, Equatable, Sendable {
    let board: String
    let num: Int
    let title: String
    let startedAt: Date

    var id: String { "\(board)/\(num)" }
    var ref: ThreadRef { ThreadRef(board: board, num: num, title: title) }

    init(ref: ThreadRef, startedAt: Date) {
        self.board = ref.board
        self.num = ref.num
        self.title = ref.title
        self.startedAt = startedAt
    }

    var interruptedJob: OfflineDownloadJob {
        OfflineDownloadJob(
            ref: ref,
            startedAt: startedAt,
            error: "Загрузка была прервана закрытием приложения. Нажмите «Повторить»."
        )
    }
}

enum OfflineDownloadCompletion {
    static func retryMessage(missingFiles: Int) -> String? {
        guard missingFiles > 0 else { return nil }
        return "Тред сохранён, но не удалось скачать вложений: \(missingFiles). Нажмите «Повторить», чтобы попробовать ещё раз."
    }
}

enum OfflineDownloadRecoveryPolicy {
    static func shouldRestoreJob(archiveExists: Bool, missingMediaCount: Int?) -> Bool {
        guard archiveExists, let missingMediaCount else { return true }
        return missingMediaCount > 0
    }
}

/// Редко меняющееся состояние загрузок для экранов треда/каталога/панели.
/// Эти экраны не должны наблюдать сам менеджер: он публикует каждый тик
/// прогресса, и перерисовка пересобирала открытое меню (оно «прыгало» вверх).
@MainActor
final class OfflineDownloadUIState: ObservableObject {
    @Published var activeIDs = Set<String>()
    @Published var preparingIDs = Set<String>()
    @Published var pendingConfirmation: OfflineDownloadConfirmation?
    @Published var preparationError: String?
}

@MainActor
final class OfflineDownloadManager: ObservableObject {
    static let shared = OfflineDownloadManager()
    let ui = OfflineDownloadUIState()
    @Published private(set) var jobs: [String: OfflineDownloadJob] = [:] {
        didSet { syncActiveIDs() }
    }
    @Published private(set) var preparingIDs = Set<String>() {
        didSet { if ui.preparingIDs != preparingIDs { ui.preparingIDs = preparingIDs } }
    }
    private var isClearingAll = false
    private var clearingArchiveIDs = Set<String>()
    @Published var pendingConfirmation: OfflineDownloadConfirmation? {
        didSet { ui.pendingConfirmation = pendingConfirmation }
    }
    @Published var preparationError: String? {
        didSet { ui.preparationError = preparationError }
    }
    private var controls: [String: ArchiveDownloadControl] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var preparationTasks: [String: Task<Void, Never>] = [:]
    private var preparationGenerations: [String: UUID] = [:]
    // Не позволяет запоздавшим callback старой загрузки менять прогресс повторной загрузки того же треда.
    private var jobGenerations: [String: UUID] = [:]
    private var speedSamples: [String: (date: Date, bytes: Int64)] = [:]
    private static let recoveryStorageKey = "offlineDownloadRecovery"

    private func syncActiveIDs() {
        let ids = Set(jobs.filter { $0.value.error == nil }.map(\.key))
        if ui.activeIDs != ids { ui.activeIDs = ids }
    }

    private init() {
        defer { syncActiveIDs() }
        guard let data = UserDefaults.standard.data(forKey: Self.recoveryStorageKey),
              let saved = try? JSONDecoder().decode([OfflineDownloadRecoveryRecord].self, from: data) else { return }
        // После перезапуска сетевые задачи уже не существуют. Показываем их как
        // прерванные, чтобы пользователь мог безопасно запустить загрузку повторно.
        for record in saved where jobs[record.id] == nil {
            let archive = OfflineArchiveStore.shared.entries.first { $0.id == record.id }
            let missingMediaCount = archive.flatMap { OfflineArchiveStore.shared.missingMediaCount($0) }
            guard OfflineDownloadRecoveryPolicy.shouldRestoreJob(
                archiveExists: archive != nil,
                missingMediaCount: missingMediaCount
            ) else { continue }
            jobs[record.id] = record.interruptedJob
        }
    }

    private func persistRecoverableJobs() {
        let records = jobs.values
            .map { OfflineDownloadRecoveryRecord(ref: $0.ref, startedAt: $0.startedAt) }
            .sorted { $0.startedAt < $1.startedAt }
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: Self.recoveryStorageKey)
    }

    private func cleanupArchiveMediaIfIdle() {
        guard jobs.isEmpty, preparingIDs.isEmpty, clearingArchiveIDs.isEmpty, !isClearingAll else { return }
        OfflineArchiveStore.shared.cleanupOrphanedArchiveMedia()
    }

    var activeCount: Int { jobs.values.filter { $0.error == nil }.count }

    func isActive(_ ref: ThreadRef) -> Bool {
        guard let job = jobs[key(ref)] else { return false }
        return job.error == nil
    }

    func isPreparing(_ ref: ThreadRef) -> Bool {
        preparingIDs.contains(key(ref))
    }

    func isDownloaded(_ ref: ThreadRef) -> Bool {
        OfflineArchiveStore.shared.entries.contains { $0.id == key(ref) }
    }

    func request(_ ref: ThreadRef) {
        let id = key(ref)
        guard !isClearingAll, !clearingArchiveIDs.contains(id),
              !PrivacyMode.isEnabled, !isActive(ref), !isPreparing(ref) else { return }
        let isUpdate = isDownloaded(ref)
        let generation = UUID()
        preparationGenerations[id] = generation
        preparingIDs.insert(id)
        preparationError = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.preparationGenerations[id] == generation {
                    self.preparationGenerations.removeValue(forKey: id)
                    self.preparationTasks.removeValue(forKey: id)
                    self.preparingIDs.remove(id)
                }
            }
            guard !Task.isCancelled else { return }
            do {
                let estimate = try await API.shared.estimateArchiveThread(
                    board: ref.board,
                    num: ref.num,
                    refresh: isUpdate
                )
                guard !Task.isCancelled,
                      self.preparationGenerations[id] == generation,
                      !self.isClearingAll else { return }
                self.pendingConfirmation = OfflineDownloadConfirmation(
                    ref: ref,
                    estimate: estimate,
                    isUpdate: isUpdate
                )
            } catch {
                guard !Task.isCancelled,
                      self.preparationGenerations[id] == generation,
                      !self.isClearingAll else { return }
                self.preparationError = "Не удалось получить тред для оценки размера: \(error.localizedDescription)"
            }
        }
        preparationTasks[id] = task
    }

    func confirmPendingDownload() {
        guard let confirmation = pendingConfirmation else { return }
        pendingConfirmation = nil
        start(confirmation.ref)
    }

    func dismissPendingConfirmation() { pendingConfirmation = nil }
    func dismissPreparationError() { preparationError = nil }

    func start(_ ref: ThreadRef) {
        let id = key(ref)
        guard !isClearingAll, !clearingArchiveIDs.contains(id), !PrivacyMode.isEnabled else { return }
        if let existing = jobs[id] {
            guard existing.error != nil else { return }
            jobs.removeValue(forKey: id)
        }
        let control = ArchiveDownloadControl()
        let generation = UUID()
        controls[id] = control
        jobGenerations[id] = generation
        jobs[id] = OfflineDownloadJob(ref: ref, startedAt: Date())
        speedSamples.removeValue(forKey: id)
        persistRecoverableJobs()
        let progressThrottle = ArchiveProgressThrottle()
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                // Удаление офлайн-копии и запись новой версии не должны пересекаться.
                await OfflineArchiveStore.shared.waitForPendingCleanup()
                try Task.checkCancellation()
                let result = try await API.shared.archiveThread(
                    board: ref.board,
                    num: ref.num,
                    control: control,
                    progress: { value in
                        // URLSession сообщает о каждом сетевом фрагменте. Не создаём
                        // отдельную MainActor-задачу для каждого callback: обновляем
                        // интерфейс не чаще ~8 раз в секунду, но всегда публикуем границы файлов.
                        guard progressThrottle.shouldEmit(force: value.currentFileName == nil) else { return }
                        Task { @MainActor [weak self] in
                            self?.update(id: id, generation: generation, progress: value)
                        }
                    }
                )
                guard self.jobGenerations[id] == generation else { return }
                OfflineArchiveStore.shared.add(ref)
                if let message = OfflineDownloadCompletion.retryMessage(missingFiles: result.missingFiles) {
                    // Тред и доступные вложения уже сохранены. Оставляем задание
                    // восстанавливаемым, чтобы пользователь мог повторить только недостающие файлы.
                    self.jobs[id]?.error = message
                    self.jobs[id]?.isPaused = false
                } else {
                    self.jobs.removeValue(forKey: id)
                }
                self.controls.removeValue(forKey: id)
                self.tasks.removeValue(forKey: id)
                self.jobGenerations.removeValue(forKey: id)
                self.persistRecoverableJobs()
                self.cleanupArchiveMediaIfIdle()
            } catch is CancellationError {
                guard self.jobGenerations[id] == generation else { return }
                self.jobs.removeValue(forKey: id)
                self.controls.removeValue(forKey: id)
                self.tasks.removeValue(forKey: id)
                self.jobGenerations.removeValue(forKey: id)
                self.persistRecoverableJobs()
                self.cleanupArchiveMediaIfIdle()
            } catch {
                guard self.jobGenerations[id] == generation else { return }
                self.jobs[id]?.error = error.localizedDescription
                self.jobs[id]?.isPaused = false
                self.controls.removeValue(forKey: id)
                self.tasks.removeValue(forKey: id)
                self.jobGenerations.removeValue(forKey: id)
                self.persistRecoverableJobs()
            }
        }
    }

    func pause(_ id: String) {
        guard jobs[id]?.error == nil, jobs[id]?.isCancelling == false else { return }
        controls[id]?.pause()
        jobs[id]?.isPaused = true
    }

    func resume(_ id: String) {
        guard jobs[id]?.error == nil, jobs[id]?.isCancelling == false else { return }
        controls[id]?.resume()
        jobs[id]?.isPaused = false
    }

    func cancel(_ id: String) {
        if let preparationTask = preparationTasks.removeValue(forKey: id) {
            preparationGenerations.removeValue(forKey: id)
            preparingIDs.remove(id)
            if pendingConfirmation?.id == id { pendingConfirmation = nil }
            preparationTask.cancel()
            return
        }
        guard jobs[id] != nil else { return }
        guard jobs[id]?.error == nil else {
            jobs.removeValue(forKey: id)
            persistRecoverableJobs()
            cleanupArchiveMediaIfIdle()
            return
        }
        jobs[id]?.isCancelling = true
        controls[id]?.cancel()
        tasks[id]?.cancel()
    }

    func cancel(_ ref: ThreadRef) {
        cancel(key(ref))
    }

    /// Ждёт остановки записи в архив перед физическим удалением файлов.
    func cancelAndWait(_ ref: ThreadRef) async {
        let id = key(ref)
        guard let task = tasks[id] else {
            cancel(id)
            return
        }
        cancel(id)
        await task.value
    }

    func cancelAll() {
        for id in Array(jobs.keys) { cancel(id) }
    }

    /// Останавливает все загрузки и удаляет архив, не открывая окно для новой записи.
    func clearAllAndWait() async {
        guard !isClearingAll else { return }
        isClearingAll = true
        defer { isClearingAll = false }

        let ids = Array(jobs.keys)
        let runningTasks = ids.compactMap { tasks[$0] }
        let pendingPreparations = Array(preparationTasks.values)

        // Оценки размера тоже отменяем и дожидаемся: они не должны показывать
        // запоздавшее подтверждение уже после завершения массовой очистки.
        for id in Array(preparationGenerations.keys) {
            preparationGenerations.removeValue(forKey: id)
        }
        preparingIDs.removeAll()
        pendingConfirmation = nil
        preparationError = nil
        for task in pendingPreparations { task.cancel() }

        for id in ids { cancel(id) }
        for task in runningTasks { await task.value }
        for task in pendingPreparations { await task.value }
        preparationTasks.removeAll()

        // Подчищаем возможные задания без активной сетевой задачи.
        for id in ids where jobs[id] != nil {
            jobs.removeValue(forKey: id)
        }
        persistRecoverableJobs()
        await OfflineArchiveStore.shared.removeAllAndWait()
        isClearingAll = false
        cleanupArchiveMediaIfIdle()
    }

    func removeArchivesAndWait(_ entries: [OfflineArchiveEntry]) async {
        guard !isClearingAll, !entries.isEmpty else { return }
        let ids = Set(entries.map(\.id))
        guard clearingArchiveIDs.isDisjoint(with: ids) else { return }
        clearingArchiveIDs.formUnion(ids)
        defer { clearingArchiveIDs.subtract(ids) }

        for entry in entries {
            let id = key(entry.ref)
            if preparationGenerations.removeValue(forKey: id) != nil {
                preparingIDs.remove(id)
                if let task = preparationTasks.removeValue(forKey: id) {
                    task.cancel()
                    await task.value
                }
            }
            if pendingConfirmation?.id == id { pendingConfirmation = nil }
            preparationError = nil
            await cancelAndWait(entry.ref)
        }
        OfflineArchiveStore.shared.remove(entries)
        await OfflineArchiveStore.shared.waitForPendingCleanup()
        clearingArchiveIDs.subtract(ids)
        cleanupArchiveMediaIfIdle()
    }

    func retry(_ ref: ThreadRef) {
        let id = key(ref)
        guard !isClearingAll, !clearingArchiveIDs.contains(id) else { return }
        guard jobs[id]?.error != nil else { return }
        jobs.removeValue(forKey: id)
        start(ref)
    }

    private func update(id: String, generation: UUID, progress: ArchiveDownloadProgress) {
        guard jobGenerations[id] == generation, jobs[id] != nil else { return }
        jobs[id]?.completedResources = progress.completedResources
        jobs[id]?.totalResources = progress.totalResources
        let now = Date()
        if let previous = speedSamples[id] {
            let elapsed = now.timeIntervalSince(previous.date)
            if elapsed >= 0.15 {
                let delta = max(0, progress.totalBytesWritten - previous.bytes)
                let instantSpeed = Double(delta) / elapsed
                let oldSpeed = jobs[id]?.bytesPerSecond ?? 0
                jobs[id]?.bytesPerSecond = oldSpeed > 0 ? oldSpeed * 0.65 + instantSpeed * 0.35 : instantSpeed
                speedSamples[id] = (now, progress.totalBytesWritten)
            }
        } else {
            speedSamples[id] = (now, progress.totalBytesWritten)
        }
        jobs[id]?.bytesWritten = progress.bytesWritten
        jobs[id]?.expectedBytes = progress.expectedBytes
        jobs[id]?.totalBytesWritten = progress.totalBytesWritten
        jobs[id]?.totalExpectedBytes = progress.totalExpectedBytes
        jobs[id]?.currentFileName = progress.currentFileName
    }

    private func key(_ ref: ThreadRef) -> String { "\(ref.board)/\(ref.num)" }
}

struct OfflineDownloadRow: View {
    @Environment(\.readerAppearance) private var appearance
    let job: OfflineDownloadJob
    let pause: () -> Void
    let resume: () -> Void
    let cancel: () -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: job.error == nil ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(job.error == nil ? appearance.palette.accent : Color.orange)
                Text(job.ref.title.isEmpty ? "Тред №\(job.ref.num)" : job.ref.title)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if job.isCancelling {
                    Text("Отмена…").font(.caption).foregroundStyle(appearance.palette.secondaryText)
                } else if job.isPaused {
                    Text("Пауза").font(.caption).foregroundStyle(appearance.palette.secondaryText)
                } else if job.error != nil {
                    Text("Ошибка").font(.caption).foregroundStyle(.orange)
                } else if job.totalResources == 0 {
                    Text("Подготовка…").font(.caption).foregroundStyle(appearance.palette.secondaryText)
                } else {
                    Text("\(Int(job.fractionCompleted * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(appearance.palette.secondaryText)
                }
            }
            if let error = job.error {
                Text(error).font(.caption).foregroundStyle(.orange)
            } else if job.totalResources == 0 {
                ProgressView()
                Text("Подготовка треда и списка вложений…")
                    .font(.caption2).foregroundStyle(appearance.palette.secondaryText)
            } else {
                ProgressView(value: job.fractionCompleted)
                HStack(spacing: 6) {
                    Text("\(job.completedResources) из \(job.totalResources) файлов")
                    if let name = job.currentFileName, !name.isEmpty, !job.isPaused {
                        Text("·")
                        Text(name).lineLimit(1)
                    }
                }
                .font(.caption2).foregroundStyle(appearance.palette.secondaryText)
                HStack(spacing: 6) {
                    Text(job.totalExpectedBytes > 0
                         ? "\(DiskCache.sizeText(Int(max(0, job.totalBytesWritten)))) из \(DiskCache.sizeText(Int(max(0, job.totalExpectedBytes))))"
                         : "Скачано \(DiskCache.sizeText(Int(max(0, job.totalBytesWritten))))")
                    Spacer(minLength: 4)
                    if !job.isPaused && job.bytesPerSecond > 0 {
                        Text("\(DiskCache.sizeText(Int(job.bytesPerSecond)))/с")
                            .monospacedDigit()
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.palette.secondaryText)
            }
            HStack {
                if job.error != nil {
                    Button("Повторить", action: retry).font(.caption).buttonStyle(.borderless)
                } else if job.isPaused {
                    Button("Продолжить", action: resume).font(.caption).disabled(job.isCancelling).buttonStyle(.borderless)
                } else {
                    Button("Пауза", action: pause).font(.caption).disabled(job.isCancelling).buttonStyle(.borderless)
                }
                Spacer()
                Button("Отмена", role: .destructive, action: cancel)
                    .font(.caption).disabled(job.isCancelling)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .tint(appearance.palette.accent)
    }
}
