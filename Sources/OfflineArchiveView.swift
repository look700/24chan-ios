import SwiftUI

private struct ArchiveEntryLookup: Sendable {
    let id: String
    let board: String
    let num: Int
}

private struct ArchiveIntegritySnapshot: Sendable {
    let bytes: Int
    let freeBytes: Int?
    let missingThreads: Set<String>
    let missingByEntry: [String: Int]
    let missingFiles: Int
}

/// Быстрый список открытых тредов — восстанавливается после перезапуска.
struct OfflineArchiveView: View {
    @StateObject private var archive = OfflineArchiveStore.shared
    @State private var retryingID: String?
    @State private var archiveMessage: String?
    @State private var integrity: ArchiveIntegritySnapshot?

    var body: some View {
        List {
            if archive.entries.isEmpty {
                EmptyStateView(
                    icon: "archivebox",
                    title: "Архив пуст",
                    message: "Откройте тред и выберите «Сохранить тред офлайн». Его копия останется доступна без интернета."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    HStack {
                        Label("Размер архива", systemImage: "externaldrive")
                        Spacer()
                        Text(integrity.map { DiskCache.sizeText($0.bytes) } ?? "Проверка…")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let free = integrity?.freeBytes {
                        HStack {
                            Label("Свободно на устройстве", systemImage: "internaldrive")
                            Spacer()
                            Text(DiskCache.sizeText(free))
                                .monospacedDigit()
                                .foregroundStyle(free < 512 * 1024 * 1024 ? Color.orange : Color.secondary)
                        }
                        if free < 512 * 1024 * 1024 {
                            Text("На устройстве мало свободного места. Перед сохранением больших тредов освободите место, чтобы архив не оказался неполным.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    let missingThreads = integrity?.missingThreads.count ?? 0
                    let missingFiles = integrity?.missingFiles ?? 0
                    HStack {
                        Label("Тредов: \(archive.entries.count)", systemImage: "text.bubble")
                        Spacer()
                        if integrity == nil {
                            ProgressView()
                        } else if missingThreads + missingFiles == 0 {
                            Label("Проверка пройдена", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("Проблем: \(missingThreads + missingFiles)", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                    Text("Архив не удаляется автоматической очисткой кэша. Удаляйте ненужные треды вручную; недостающие вложения можно дозагрузить через контекстное меню.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(archive.entries) { entry in
                    NavigationLink(value: entry.ref) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.title.isEmpty ? "Тред №\(entry.num)" : entry.title)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                if integrity?.missingThreads.contains(entry.id) == true {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel("Нет сохранённой копии треда")
                                } else if let missing = integrity?.missingByEntry[entry.id] {
                                    if missing == 0 {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                            .accessibilityLabel("Все вложения сохранены")
                                    } else {
                                        Text("Нет файлов: \(missing)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.orange)
                                    }
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            HStack(spacing: 6) {
                                Text("/\(entry.board)/")
                                    .font(.system(.caption, design: .monospaced))
                                Text("№ \(entry.num)")
                                    .font(.caption.monospacedDigit())
                                Text("·")
                                Text("Сохранён ")
                                    .font(.caption)
                                Text(entry.archivedAt, style: .relative)
                                    .font(.caption)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button {
                            guard retryingID == nil else { return }
                            retryingID = entry.id
                            Task {
                                defer { retryingID = nil }
                                do {
                                    let result = try await API.shared.archiveThread(board: entry.board, num: entry.num)
                                    archive.add(entry.ref)
                                    archiveMessage = result.missingFiles == 0
                                        ? "Архив обновлён. Все вложения сохранены."
                                        : "Тред сохранён, но не удалось загрузить файлов: \(result.missingFiles). Можно повторить попытку."
                                } catch {
                                    archiveMessage = "Не удалось обновить архив: \(error.localizedDescription)"
                                }
                            }
                        } label: {
                            Label("Дозагрузить недостающие файлы", systemImage: "arrow.down.circle")
                        }
                        .disabled(retryingID != nil)
                    }
                }
                .onDelete { offsets in
                    let entries = offsets.compactMap { archive.entries.indices.contains($0) ? archive.entries[$0] : nil }
                    archive.remove(entries)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Офлайн-архив")
        .task(id: archive.entries) {
            integrity = nil
            let entries = archive.entries.map {
                ArchiveEntryLookup(id: $0.id, board: $0.board, num: $0.num)
            }
            let worker = Task.detached(priority: .utility) { () -> ArchiveIntegritySnapshot in
                let bytes = DiskCache.bucketSize("archiveThreads") + DiskCache.bucketSize("archiveMedia")
                let freeBytes = DiskCache.availableCapacityBytes()
                var missingThreads = Set<String>()
                var missingByEntry: [String: Int] = [:]
                var allMissingFiles = Set<String>()

                for entry in entries {
                    guard !Task.isCancelled else { break }
                    guard let posts = API.shared.cachedArchivedThread(board: entry.board, num: entry.num) else {
                        missingThreads.insert(entry.id)
                        continue
                    }
                    var entryMissing = Set<String>()
                    for post in posts {
                        for file in post.files {
                            guard !Task.isCancelled else { break }
                            let key = API.shared.url(file.path)?.absoluteString
                                ?? "invalid:\(entry.id):\(file.path)"
                            if key.hasPrefix("invalid:") || DiskCache.localURL("archiveMedia", key: key) == nil {
                                entryMissing.insert(key)
                                allMissingFiles.insert(key)
                            }
                        }
                        if Task.isCancelled { break }
                    }
                    missingByEntry[entry.id] = entryMissing.count
                }

                return ArchiveIntegritySnapshot(
                    bytes: bytes,
                    freeBytes: freeBytes,
                    missingThreads: missingThreads,
                    missingByEntry: missingByEntry,
                    missingFiles: allMissingFiles.count
                )
            }
            let snapshot = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            integrity = snapshot
        }
        .appDestinations()
        .alert("Офлайн-архив", isPresented: Binding(
            get: { archiveMessage != nil },
            set: { if !$0 { archiveMessage = nil } }
        )) {
            Button("OK", role: .cancel) { archiveMessage = nil }
        } message: {
            Text(archiveMessage ?? "")
        }
    }
}
