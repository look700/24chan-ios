import SwiftUI

/// Пакетная загрузка файлов в «Файлы» (Documents/2ch/<папка>): «сохранить всё
/// из треда» и «сохранить выбранные». Живёт вне экранов, поэтому прогресс не
/// пропадает при переходе на другие вкладки; поддерживает паузу и отмену.
struct MediaDownloadJob: Identifiable, Equatable {
    enum State { case running, paused, finished, cancelled }

    let id = UUID()
    let key: String
    var title: String
    var folder: String
    var total: Int
    var done = 0
    var failed = 0
    var bytes: Int64 = 0
    var expectedBytes: Int64 = 0
    var state: State = .running
    var currentName: String?
    let startedAt = Date()

    var processed: Int { done + failed }
    var fraction: Double { total > 0 ? min(1, Double(processed) / Double(total)) : 0 }
    var isActive: Bool { state == .running || state == .paused }
}

struct MediaDownloadItem: Sendable {
    let url: URL
    let name: String
    /// Ожидаемый размер в байтах (0 — неизвестен).
    let size: Int64
}

/// Редко меняющееся состояние: какие загрузки идут. На него подписываются
/// экраны с меню, чтобы не перерисовываться на каждый файл.
@MainActor
final class MediaDownloadUIState: ObservableObject {
    @Published var activeKeys = Set<String>()
}

@MainActor
final class MediaDownloadCenter: ObservableObject {
    static let shared = MediaDownloadCenter()
    let ui = MediaDownloadUIState()
    @Published private(set) var jobs: [MediaDownloadJob] = []
    private var runners: [UUID: Task<Void, Never>] = [:]
    private let maxFinishedKept = 20

    private init() {}

    var activeJobs: [MediaDownloadJob] { jobs.filter(\.isActive) }

    static func threadKey(board: String, num: Int) -> String { "thread:\(board)-\(num)" }

    func isActive(key: String) -> Bool { ui.activeKeys.contains(key) }

    private func syncActiveKeys() {
        let keys = Set(jobs.filter(\.isActive).map(\.key))
        if ui.activeKeys != keys { ui.activeKeys = keys }
    }

    private func index(of id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    /// Ставит загрузку в работу. Если с таким ключом уже идёт загрузка — ничего не делает.
    @discardableResult
    func enqueue(key: String, title: String, folder: String, items: [MediaDownloadItem]) -> UUID? {
        guard !isActive(key: key) else { return nil }
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.url.absoluteString).inserted }
        guard !unique.isEmpty else { return nil }

        var job = MediaDownloadJob(key: key, title: title, folder: folder, total: unique.count)
        job.expectedBytes = unique.reduce(0) { $0 + $1.size }
        jobs.insert(job, at: 0)
        trimFinished()
        syncActiveKeys()
        let id = job.id
        runners[id] = Task { [weak self] in
            await self?.run(id: id, items: unique, folder: folder)
        }
        return id
    }

    func pause(_ id: UUID) {
        guard let i = index(of: id), jobs[i].state == .running else { return }
        jobs[i].state = .paused
        syncActiveKeys()
    }

    func resume(_ id: UUID) {
        guard let i = index(of: id), jobs[i].state == .paused else { return }
        jobs[i].state = .running
        syncActiveKeys()
    }

    func cancel(_ id: UUID) {
        guard let i = index(of: id), jobs[i].isActive else { return }
        jobs[i].state = .cancelled
        jobs[i].currentName = nil
        runners[id]?.cancel()
        runners[id] = nil
        syncActiveKeys()
    }

    func cancel(key: String) {
        for job in jobs where job.key == key && job.isActive { cancel(job.id) }
    }

    func remove(_ id: UUID) {
        guard let i = index(of: id), !jobs[i].isActive else { return }
        jobs.remove(at: i)
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
    }

    private func trimFinished() {
        let finished = jobs.filter { !$0.isActive }
        guard finished.count > maxFinishedKept else { return }
        let drop = Set(finished.suffix(finished.count - maxFinishedKept).map(\.id))
        jobs.removeAll { drop.contains($0.id) }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        guard let i = index(of: id) else { return true }
        return jobs[i].state == .cancelled
    }

    private func waitWhilePaused(_ id: UUID) async {
        while let i = index(of: id), jobs[i].state == .paused, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private func record(id: UUID, name: String, ok: Bool, bytes: Int64) {
        guard let i = index(of: id) else { return }
        if ok {
            jobs[i].done += 1
            jobs[i].bytes += bytes
        } else {
            jobs[i].failed += 1
        }
        jobs[i].currentName = name
    }

    private func run(id: UUID, items: [MediaDownloadItem], folder: String) async {
        var iterator = items.makeIterator()
        let limit = min(3, items.count)

        await withTaskGroup(of: (String, Bool, Int64).self) { group in
            var inFlight = 0
            while true {
                while inFlight < limit {
                    await waitWhilePaused(id)
                    if Task.isCancelled || isCancelled(id) { break }
                    guard let item = iterator.next() else { break }
                    if let i = index(of: id) { jobs[i].currentName = item.name }
                    group.addTask {
                        do {
                            try await Downloader.saveToDocuments(item.url, folder: folder, fileName: item.name)
                            let dest = Downloader.documentsDestination(for: item.url, folder: folder, fileName: item.name)
                            let attributes = try? FileManager.default.attributesOfItem(atPath: dest.path)
                            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                            return (item.name, true, size)
                        } catch {
                            return (item.name, false, 0)
                        }
                    }
                    inFlight += 1
                }
                guard inFlight > 0, let result = await group.next() else { break }
                inFlight -= 1
                // Файл, отменённый вместе с загрузкой, не считаем ошибкой.
                if Task.isCancelled || isCancelled(id) {
                    group.cancelAll()
                    continue
                }
                record(id: id, name: result.0, ok: result.1, bytes: result.2)
            }
        }

        runners[id] = nil
        guard let i = index(of: id) else { return }
        if jobs[i].state != .cancelled {
            jobs[i].state = .finished
            jobs[i].currentName = nil
            Haptics.success()
        }
        syncActiveKeys()
    }
}

// MARK: - UI

private func mediaJobSizeText(_ job: MediaDownloadJob) -> String {
    if job.expectedBytes > 0 {
        return "\(DiskCache.sizeText(Int(job.bytes))) из ~\(DiskCache.sizeText(Int(job.expectedBytes)))"
    }
    return "Скачано \(DiskCache.sizeText(Int(job.bytes)))"
}

/// Строка загрузки файлов в списке «Загрузки».
struct MediaDownloadRow: View {
    @Environment(\.readerAppearance) private var appearance
    let job: MediaDownloadJob
    let pause: () -> Void
    let resume: () -> Void
    let cancel: () -> Void
    let remove: () -> Void

    private var statusText: String {
        switch job.state {
        case .running: return "\(Int(job.fraction * 100))%"
        case .paused: return "Пауза"
        case .finished: return job.failed > 0 ? "Готово, есть ошибки" : "Готово"
        case .cancelled: return "Отменено"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: job.state == .finished ? "checkmark.circle.fill" : "folder.fill")
                    .foregroundStyle(job.state == .cancelled ? Color.orange : appearance.palette.accent)
                Text(job.title).lineLimit(2)
                Spacer(minLength: 4)
                Text(statusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.palette.secondaryText)
            }
            if job.isActive {
                ProgressView(value: job.fraction)
            }
            HStack(spacing: 6) {
                Text("\(job.processed) из \(job.total) файлов")
                if job.failed > 0 { Text("· ошибок: \(job.failed)") }
                if let name = job.currentName, job.state == .running {
                    Text("·")
                    Text(name).lineLimit(1)
                }
            }
            .font(.caption2)
            .foregroundStyle(appearance.palette.secondaryText)
            Text("\(mediaJobSizeText(job)) · Файлы → На iPhone → \(AppInfo.name) → 2ch → \(job.folder)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.palette.secondaryText)
                .lineLimit(2)
            HStack {
                if job.isActive {
                    if job.state == .paused {
                        Button("Продолжить", action: resume).font(.caption).buttonStyle(.borderless)
                    } else {
                        Button("Пауза", action: pause).font(.caption).buttonStyle(.borderless)
                    }
                    Spacer()
                    Button("Отмена", role: .destructive, action: cancel).font(.caption).buttonStyle(.borderless)
                } else {
                    Spacer()
                    Button("Убрать из списка", action: remove).font(.caption).buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 4)
        .tint(appearance.palette.accent)
    }
}

/// Экран «Загрузки»: все текущие и недавние загрузки.
struct DownloadsView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var media = MediaDownloadCenter.shared
    @ObservedObject private var archives = OfflineDownloadManager.shared

    private var archiveJobs: [OfflineDownloadJob] {
        archives.jobs.values.sorted { $0.startedAt > $1.startedAt }
    }

    var body: some View {
        List {
            if media.jobs.isEmpty && archiveJobs.isEmpty {
                Section {
                    Text("Сейчас ничего не скачивается. Здесь появятся загрузки тредов для офлайна и сохранение файлов в «Файлы».")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                }
            }
            if !archiveJobs.isEmpty {
                Section("Треды для офлайна") {
                    ForEach(archiveJobs) { job in
                        OfflineDownloadRow(
                            job: job,
                            pause: { archives.pause(job.id) },
                            resume: { archives.resume(job.id) },
                            cancel: { archives.cancel(job.id) },
                            retry: { archives.retry(job.ref) }
                        )
                    }
                }
            }
            if !media.jobs.isEmpty {
                Section("Файлы в «Файлы»") {
                    ForEach(media.jobs) { job in
                        MediaDownloadRow(
                            job: job,
                            pause: { media.pause(job.id) },
                            resume: { media.resume(job.id) },
                            cancel: { media.cancel(job.id) },
                            remove: { media.remove(job.id) }
                        )
                    }
                    if media.jobs.contains(where: { !$0.isActive }) {
                        Button("Очистить завершённые") { media.clearFinished() }
                    }
                }
            }
        }
        .navigationTitle("Загрузки")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Компактный индикатор над нижней панелью: виден на любой вкладке, пока идёт
/// хотя бы одна загрузка. Нажатие открывает экран «Загрузки».
struct DownloadIndicator: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var media = MediaDownloadCenter.shared
    @ObservedObject private var archives = OfflineDownloadManager.shared
    let open: () -> Void

    private struct Summary {
        var title: String
        var fraction: Double
        var detail: String
        var isPaused: Bool
        var pause: () -> Void
        var resume: () -> Void
        var cancel: () -> Void
    }

    private var activeArchive: [OfflineDownloadJob] {
        archives.jobs.values.filter { $0.error == nil }.sorted { $0.startedAt < $1.startedAt }
    }

    private var count: Int { media.activeJobs.count + activeArchive.count }

    private var summary: Summary? {
        if let job = media.activeJobs.last {
            return Summary(
                title: job.title,
                fraction: job.fraction,
                detail: "\(job.processed) из \(job.total) · \(mediaJobSizeText(job))",
                isPaused: job.state == .paused,
                pause: { media.pause(job.id) },
                resume: { media.resume(job.id) },
                cancel: { media.cancel(job.id) }
            )
        }
        if let job = activeArchive.first {
            let bytes = job.totalExpectedBytes > 0
                ? "\(DiskCache.sizeText(Int(max(0, job.totalBytesWritten)))) из \(DiskCache.sizeText(Int(job.totalExpectedBytes)))"
                : DiskCache.sizeText(Int(max(0, job.totalBytesWritten)))
            return Summary(
                title: job.ref.title.isEmpty ? "Тред №\(job.ref.num)" : job.ref.title,
                fraction: job.fractionCompleted,
                detail: job.totalResources == 0
                    ? "Подготовка…"
                    : "\(job.completedResources) из \(job.totalResources) · \(bytes)",
                isPaused: job.isPaused,
                pause: { archives.pause(job.id) },
                resume: { archives.resume(job.id) },
                cancel: { archives.cancel(job.id) }
            )
        }
        return nil
    }

    var body: some View {
        if let s = summary {
            HStack(spacing: 10) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(s.isPaused ? "Пауза · \(s.title)" : "Скачивание · \(s.title)")
                                .font(.caption.bold())
                                .lineLimit(1)
                            if count > 1 {
                                Text("+\(count - 1)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(appearance.palette.accent)
                            }
                        }
                        ProgressView(value: s.fraction)
                        Text(s.detail)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.palette.secondaryText)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    s.isPaused ? s.resume() : s.pause()
                } label: {
                    Image(systemName: s.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel(s.isPaused ? "Продолжить загрузку" : "Приостановить загрузку")
                Button(role: .destructive) {
                    s.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Отменить загрузку")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .tint(appearance.palette.accent)
            .background(appearance.palette.barSurface)
            .overlay(alignment: .top) { appearance.palette.separator.frame(height: 0.5) }
        }
    }
}
