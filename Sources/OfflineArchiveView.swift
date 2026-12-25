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
    let unavailable: Bool
}

/// Полноценные локальные копии тредов, независимые от доступности сайта.
struct OfflineArchiveView: View {
    @Environment(\.readerAppearance) private var appearance
    @StateObject private var archive = OfflineArchiveStore.shared
    @ObservedObject private var downloads = OfflineDownloadManager.shared
    @State private var archiveMessage: String?
    @State private var integrity: ArchiveIntegritySnapshot?
    @State private var editMode: EditMode = .inactive
    @State private var selectedIDs = Set<String>()
    @State private var confirmDeleteSelected = false
    @State private var pendingDelete: OfflineArchiveEntry?
    @State private var selectedBoard: String?
    @AppStorage("paranoia") private var paranoia = false

    var search: String = ""

    private var availableBoards: [String] {
        Array(Set(archive.entries.map(\.board))).sorted {
            displayBoard($0).localizedStandardCompare(displayBoard($1)) == .orderedAscending
        }
    }

    private var filteredEntries: [OfflineArchiveEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return archive.entries.filter { entry in
            (selectedBoard == nil || entry.board == selectedBoard)
                && (query.isEmpty
                    || entry.title.localizedCaseInsensitiveContains(query)
                    || entry.board.localizedCaseInsensitiveContains(query)
                    || displayBoard(entry.board).localizedCaseInsensitiveContains(query)
                    || String(entry.num).contains(query))
        }
    }

    private var filteredJobs: [OfflineDownloadJob] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return downloads.jobs.values
            .filter { job in
                (selectedBoard == nil || job.ref.board == selectedBoard)
                    && (query.isEmpty
                        || job.ref.title.localizedCaseInsensitiveContains(query)
                        || job.ref.board.localizedCaseInsensitiveContains(query)
                        || String(job.ref.num).contains(query))
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    private var selectedEntries: [OfflineArchiveEntry] {
        archive.entries.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        archiveList
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .readerAutoHidesTabBar()
            .task(id: archive.entries) { await refreshIntegrity() }
            .onChange(of: paranoia) { _ in
                Task { await refreshIntegrity() }
            }
            .toolbar {
                if !availableBoards.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button {
                                selectedBoard = nil
                            } label: {
                                if selectedBoard == nil {
                                    Label("Все доски", systemImage: "checkmark")
                                } else {
                                    Text("Все доски")
                                }
                            }
                            ForEach(availableBoards, id: \.self) { board in
                                Button {
                                    selectedBoard = board
                                } label: {
                                    if selectedBoard == board {
                                        Label("/\(board)/", systemImage: "checkmark")
                                    } else {
                                        Text("/\(board)/")
                                    }
                                }
                            }
                        } label: {
                            Label(
                                selectedBoard.map { "/\($0)/" } ?? "Все доски",
                                systemImage: "line.3.horizontal.decrease.circle"
                            )
                        }
                        .accessibilityLabel("Фильтр по доске")
                    }
                }
                if !archive.entries.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(editMode == .active ? "Готово" : "Выбрать") {
                            editMode = editMode == .active ? .inactive : .active
                            if editMode == .inactive { selectedIDs.removeAll() }
                        }
                    }
                }
                if !selectedIDs.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(role: .destructive) {
                            confirmDeleteSelected = true
                        } label: {
                            Label("Удалить (\(selectedIDs.count))", systemImage: "trash")
                        }
                    }
                }
            }
            .onChange(of: archive.entries) { entries in
                selectedIDs.formIntersection(Set(entries.map(\.id)))
            }
            .onChange(of: search) { _ in
                selectedIDs.removeAll()
                editMode = .inactive
            }
            .onChange(of: editMode) { mode in
                if mode == .inactive { selectedIDs.removeAll() }
            }
            .confirmationDialog(
                "Удалить выбранные скачанные треды?",
                isPresented: $confirmDeleteSelected,
                titleVisibility: .visible
            ) {
                Button("Удалить (\(selectedEntries.count))", role: .destructive) {
                    let entriesToDelete = selectedEntries
                    selectedIDs.removeAll()
                    editMode = .inactive
                    Task {
                        await downloads.removeArchivesAndWait(entriesToDelete)
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Закладки останутся. Будут удалены только локальные копии и неиспользуемые вложения.")
            }
            .confirmationDialog(
                "Удалить скачанный тред?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Удалить", role: .destructive) {
                    if let pendingDelete {
                        let entry = pendingDelete
                        self.pendingDelete = nil
                        Task {
                            await downloads.removeArchivesAndWait([entry])
                        }
                    } else {
                        pendingDelete = nil
                    }
                }
                Button("Отмена", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("Будет удалена локальная копия. Закладка на этот тред, если она есть, останется.")
            }
            .alert("Скачанные треды", isPresented: Binding(
                get: { archiveMessage != nil },
                set: { if !$0 { archiveMessage = nil } }
            )) {
                Button("OK", role: .cancel) { archiveMessage = nil }
            } message: {
                Text(archiveMessage ?? "")
            }
    }

    private var archiveList: some View {
        List {
            if !filteredJobs.isEmpty {
                Section("Загрузка") {
                    ForEach(filteredJobs) { job in
                        OfflineDownloadRow(
                            job: job,
                            pause: { downloads.pause(job.id) },
                            resume: { downloads.resume(job.id) },
                            cancel: { downloads.cancel(job.id) },
                            retry: { downloads.retry(job.ref) }
                        )
                    }
                }
            }
            if filteredEntries.isEmpty {
                if filteredJobs.isEmpty { emptyState }
            } else {
                Section { archiveSummary }
                ForEach(filteredEntries) { entry in
                    archiveEntryRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        EmptyStateView(
            icon: search.isEmpty ? "archivebox" : "magnifyingglass",
            title: search.isEmpty ? "Нет скачанных тредов" : "Ничего не найдено",
            message: search.isEmpty
                ? "Откройте тред и нажмите «Скачать тред». Его посты и вложения будут сохранены на устройстве."
                : "Измените поисковый запрос."
        )
        .listRowBackground(Color.clear)
    }

    private var archiveSummary: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Размер загрузок", systemImage: "externaldrive")
                Spacer()
                Text(integrity.map { DiskCache.sizeText($0.bytes) } ?? "Проверка…")
                    .monospacedDigit()
                    .foregroundStyle(appearance.palette.secondaryText)
            }
            if let free = integrity?.freeBytes {
                HStack {
                    Label("Свободно на устройстве", systemImage: "internaldrive")
                    Spacer()
                    Text(DiskCache.sizeText(free))
                        .monospacedDigit()
                        .foregroundStyle(free < 512 * 1024 * 1024 ? Color.orange : appearance.palette.secondaryText)
                }
                if free < 512 * 1024 * 1024 {
                    Text("На устройстве мало свободного места. Большие треды могут сохраниться не полностью.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            let missingThreads = integrity?.missingThreads.count ?? 0
            let missingFiles = integrity?.missingFiles ?? 0
            HStack {
                Label("Скачано: \(archive.entries.count)", systemImage: "text.bubble")
                Spacer()
                if integrity == nil {
                    ProgressView()
                } else if integrity?.unavailable == true {
                    Label("Проверка отключена", systemImage: "lock.fill")
                        .foregroundStyle(appearance.palette.secondaryText)
                } else if missingThreads + missingFiles == 0 {
                    Label("Всё на месте", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Проблем: \(missingThreads + missingFiles)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            Text("Долгое нажатие по треду позволяет выбрать его для пакетного удаления. Скачанные копии не удаляются очисткой кэша.")
                .font(.caption)
                .foregroundStyle(appearance.palette.secondaryText)
        }
    }

    @ViewBuilder
    private func archiveEntryRow(_ entry: OfflineArchiveEntry) -> some View {
        Group {
            if editMode == .active {
                Button {
                    toggleSelection(entry)
                } label: {
                    archiveRow(entry)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: entry.ref) {
                    archiveRow(entry)
                }
            }
        }
        .contextMenu {
            Button {
                if editMode == .active {
                    toggleSelection(entry)
                } else {
                    selectedIDs.insert(entry.id)
                    editMode = .active
                }
            } label: {
                Label(
                    selectedIDs.contains(entry.id) ? "Снять выбор" : "Выбрать",
                    systemImage: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "checkmark.circle"
                )
            }
            Button(role: .destructive) {
                pendingDelete = entry
            } label: {
                Label("Удалить скачанный тред", systemImage: "trash")
            }
            Button {
                downloads.start(entry.ref)
            } label: {
                Label("Дозагрузить недостающие файлы", systemImage: "arrow.down.circle")
            }
            .disabled(downloads.isActive(entry.ref) || PrivacyMode.isEnabled)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editMode == .inactive {
                Button(role: .destructive) {
                    Task {
                        await downloads.removeArchivesAndWait([entry])
                    }
                } label: {
                    Label("Удалить", systemImage: "trash")
                }
            }
        }
    }

    private func archiveRow(_ entry: OfflineArchiveEntry) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.title.isEmpty ? "Тред №\(entry.num)" : entry.title)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if integrity?.unavailable == true {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(appearance.palette.secondaryText)
                            .accessibilityLabel("Проверка отключена в режиме паранойи")
                    } else if integrity?.missingThreads.contains(entry.id) == true {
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
                        ProgressView().controlSize(.small)
                    }
                }
                HStack(spacing: 6) {
                    Text("/\(entry.board)/")
                        .font(.system(.caption, design: .monospaced))
                    Text("№ \(entry.num)")
                        .font(.caption.monospacedDigit())
                    Text("·")
                    Text("Скачан ")
                        .font(.caption)
                    Text(entry.archivedAt, style: .relative)
                        .font(.caption)
                }
                .foregroundStyle(appearance.palette.secondaryText)
            }
            if editMode == .active {
                Image(systemName: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selectedIDs.contains(entry.id) ? appearance.palette.accent : appearance.palette.secondaryText)
                    .padding(.leading, 4)
            }
        }
        .contentShape(Rectangle())
    }

    private func toggleSelection(_ entry: OfflineArchiveEntry) {
        if selectedIDs.contains(entry.id) {
            selectedIDs.remove(entry.id)
        } else {
            selectedIDs.insert(entry.id)
        }
    }

    private func refreshIntegrity() async {
        integrity = nil
        if PrivacyMode.isEnabled {
            integrity = ArchiveIntegritySnapshot(
                bytes: DiskCache.bucketSize("archiveThreads") + DiskCache.bucketSize("archiveMedia"),
                freeBytes: DiskCache.availableCapacityBytes(),
                missingThreads: [],
                missingByEntry: [:],
                missingFiles: 0,
                unavailable: true
            )
            return
        }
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
                missingFiles: allMissingFiles.count,
                unavailable: false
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
}
