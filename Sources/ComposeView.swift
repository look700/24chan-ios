import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Экран ответа / нового треда

private enum ComposeSheet: String, Identifiable {
    case preview
    case drafts
    var id: String { rawValue }
}

struct ComposeView: View {
    @Environment(\.readerAppearance) private var appearance
    let board: String
    let thread: Int          // 0 — новый тред
    let onPosted: (Int) -> Void
    private let initialText: String

    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm = ComposeVM()
    @StateObject private var controller = TextController()
    @AppStorage("postName") private var name = ""
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("lightFont") private var lightFont = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @AppStorage("emojiBase") private var emojiBase = 0
    @AppStorage("paranoia") private var paranoia = false
    @State private var text: String
    @State private var subject = ""
    @State private var activeDraftID: String?
    @State private var activeDraftName = "Черновик"
    @State private var draftRecords: [ComposeSavedDraft] = []
    @State private var draftRestoreInProgress = true
    @State private var draftSaveTask: Task<Void, Never>?
    @State private var preparingSubmission = false
    @State private var sage = false
    @State private var opMark = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var showAppPicker = false
    @State private var importTask: Task<Void, Never>?
    @State private var activeSheet: ComposeSheet?
    @State private var postNoticePresented = false
    @AppStorage("stripMetadata") private var stripMetadata = true

    private var draftKey: String { "draft.\(board).\(thread)" }
    private var isNew: Bool { thread == 0 }

    init(board: String, thread: Int, initialText: String, onPosted: @escaping (Int) -> Void) {
        self.board = board
        self.thread = thread
        self.onPosted = onPosted
        self.initialText = initialText
        let key = "draft.\(board).\(thread)"
        let uncertainKey = "postSubmissionUncertain.\(board).\(thread)"
        let priorSubmissionUncertain = UserDefaults.standard.bool(forKey: uncertainKey)
        _vm = StateObject(wrappedValue: ComposeVM(requiresSubmissionReview: priorSubmissionUncertain))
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
        let start = savedText.isEmpty || initialText.isEmpty || savedText.contains(initialText)
            ? (savedText.isEmpty ? initialText : savedText)
            : savedText + "\n" + initialText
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
            .foregroundStyle(overLimit ? Color.red : appearance.palette.secondaryText)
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
                        Text("Отправляю…").foregroundStyle(appearance.palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(appearance.palette.canvas.ignoresSafeArea())
            .foregroundStyle(appearance.palette.primaryText)
            .navigationTitle(isNew ? "Новый тред" : "Ответ в тред")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
            .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") {
                        Task {
                            if await persistDraftImmediately() {
                                dismiss()
                            }
                        }
                    }
                    .disabled(vm.stage == .sending || draftRestoreInProgress || preparingSubmission)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if vm.stage == .editing {
                        Button {
                            Task {
                                if await persistDraftImmediately() {
                                    activeSheet = .drafts
                                }
                            }
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .disabled(draftRestoreInProgress || paranoia || preparingSubmission)
                        .accessibilityLabel("Черновики")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if vm.stage == .editing {
                        Button("Отправить") {
                            guard !preparingSubmission else { return }
                            preparingSubmission = true
                            Task {
                                // Сначала фиксируем актуальный текст и вложения.
                                // Иначе отложенное автосохранение могло бы завершиться
                                // уже после успешной публикации и воскресить удалённый черновик.
                                if await persistDraftImmediately() {
                                    vm.submit(
                                        board: board,
                                        thread: thread,
                                        name: name.trimmingCharacters(in: .whitespaces),
                                        email: sage ? "sage" : "",
                                        subject: subject,
                                        comment: text,
                                        opMark: opMark && !isNew,
                                        draftID: activeDraftID
                                    )
                                }
                                preparingSubmission = false
                            }
                        }
                        .bold()
                        .disabled(!canSend || vm.busy || vm.isImportingFiles || vm.submissionNeedsReview || vm.acceptedWithoutNumber || draftRestoreInProgress || preparingSubmission)
                    } else if vm.stage == .captcha {
                        Button("Назад") { vm.backToEditing() }
                    }
                }
            }
            .task {
                await restoreDraftLibrary()
                vm.prefetch()
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
                draftSaveTask?.cancel()
                if vm.postedNum == nil && !vm.acceptedWithoutNumber && !vm.discardDraftOnDismiss {
                    Task { await persistDraftImmediately() }
                }
                vm.cancelPendingWork()
            }
            .interactiveDismissDisabled(vm.stage == .sending || draftRestoreInProgress || preparingSubmission)
            .sheet(item: $activeSheet) { sheet in
                Group {
                    switch sheet {
                    case .preview:
                        PostPreviewView(subject: isNew ? subject : "", text: text, files: vm.files)
                    case .drafts:
                        ComposeDraftLibraryView(
                            board: board,
                            thread: thread,
                            activeDraftID: activeDraftID,
                            onSelect: { record in
                                Task { await loadDraft(record) }
                            },
                            onCreate: {
                                Task { await createNewDraft() }
                            },
                            onDelete: { id in
                                await handleDeletedDraft(id)
                            },
                            onRename: { record in
                                if activeDraftID == record.id { activeDraftName = record.name }
                                Task { await refreshDraftRecords() }
                            }
                        )
                    }
                }
                .presentationDragIndicator(.visible)
            }
            .onChange(of: vm.postedNum) { num in
                if let number = num {
                    draftSaveTask?.cancel()
                    UserDefaults.standard.removeObject(forKey: draftKey)
                    Haptics.success()
                    onPosted(number)
                    dismiss()
                }
            }
            .onChange(of: vm.acceptedWithoutNumber) { accepted in
                guard accepted else { return }
                draftSaveTask?.cancel()
                UserDefaults.standard.removeObject(forKey: draftKey)
                Haptics.success()
                onPosted(0)
                postNoticePresented = true
            }
            .alert("Пост принят", isPresented: $postNoticePresented) {
                Button("Понятно") { dismiss() }
            } message: {
                Text("Двач подтвердил отправку, но не вернул номер поста. Тред обновлён. Найдите сообщение вручную; повторно отправлять его не нужно.")
            }
            .onChange(of: text) { _ in persistDraft() }
            .onChange(of: subject) { _ in persistDraft() }
            .onChange(of: sage) { _ in persistDraft() }
            .onChange(of: opMark) { _ in persistDraft() }
            .onChange(of: vm.files.map(\.id)) { _ in persistDraft() }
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
            .sheet(isPresented: $showAppPicker) {
                AppMediaPicker(limit: max(0, ComposeVM.maxFiles - vm.files.count)) { urls in
                    importTask?.cancel()
                    importTask = Task {
                        await vm.addFiles(urls: urls)
                        if !Task.isCancelled { importTask = nil }
                    }
                }
                .environment(\.readerAppearance, appearance)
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

    private var hasDraftContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sage || opMark || !vm.files.isEmpty
    }

    private func refreshDraftRecords() async {
        draftRecords = await ComposeDraftStore.shared.records(board: board, thread: thread)
        if let active = draftRecords.first(where: { $0.id == activeDraftID }) {
            activeDraftName = active.name
        }
    }

    private func restoreDraftLibrary() async {
        guard !paranoia else {
            draftRestoreInProgress = false
            return
        }
        let records = await ComposeDraftStore.shared.records(board: board, thread: thread)
        draftRecords = records
        if let record = records.first {
            activeDraftID = record.id
            activeDraftName = record.name
            UserDefaults.standard.removeObject(forKey: draftKey)
            text = record.text.isEmpty || initialText.isEmpty || record.text.contains(initialText)
                ? (record.text.isEmpty ? initialText : record.text)
                : record.text + "\n" + initialText
            subject = record.subject
            sage = record.sage
            opMark = record.opMark
            let loaded = await ComposeDraftStore.shared.loadAttachments(for: record)
            vm.files = loaded.files
            if loaded.missing > 0 {
                vm.message = "Не удалось восстановить вложения: \(loaded.missing). Их нужно добавить заново."
            }
        }
        draftRestoreInProgress = false
        // Переносим старый единственный черновик в новую библиотеку.
        if records.isEmpty && hasDraftContent {
            await persistDraftImmediately()
        }
    }

    private func persistDraft() {
        guard !paranoia, !draftRestoreInProgress else { return }
        guard activeDraftID != nil || hasDraftContent else { return }
        draftSaveTask?.cancel()
        if activeDraftID == nil { activeDraftID = UUID().uuidString }
        let content = ComposeDraft(text: text, subject: subject, sage: sage, opMark: opMark)
        let attachments = vm.files
        let identifier = activeDraftID
        let draftName = activeDraftName
        draftSaveTask = Task {
            do {
                try await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                let record = try await ComposeDraftStore.shared.save(
                    board: board,
                    thread: thread,
                    id: identifier,
                    name: draftName,
                    content: content,
                    attachments: attachments
                )
                await MainActor.run {
                    activeDraftID = record.id
                    activeDraftName = record.name
                    UserDefaults.standard.removeObject(forKey: draftKey)
                    draftRecords.removeAll { $0.id == record.id }
                    draftRecords.insert(record, at: 0)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    vm.message = "Не удалось сохранить черновик: \(error.localizedDescription)"
                }
            }
        }
    }

    @discardableResult
    private func persistDraftImmediately() async -> Bool {
        draftSaveTask?.cancel()
        if paranoia { return true }
        guard !draftRestoreInProgress else { return false }
        guard activeDraftID != nil || hasDraftContent else { return true }
        if activeDraftID == nil { activeDraftID = UUID().uuidString }
        let content = ComposeDraft(text: text, subject: subject, sage: sage, opMark: opMark)
        do {
            let record = try await ComposeDraftStore.shared.save(
                board: board,
                thread: thread,
                id: activeDraftID,
                name: activeDraftName,
                content: content,
                attachments: vm.files
            )
            activeDraftID = record.id
            activeDraftName = record.name
            UserDefaults.standard.removeObject(forKey: draftKey)
            draftRecords.removeAll { $0.id == record.id }
            draftRecords.insert(record, at: 0)
            return true
        } catch {
            vm.message = "Не удалось сохранить черновик: \(error.localizedDescription)"
            return false
        }
    }

    private func createNewDraft() async {
        guard !paranoia else {
            vm.message = "Режим паранойи отключает сохранение черновиков."
            return
        }
        guard await persistDraftImmediately() else { return }
        do {
            let record = try await ComposeDraftStore.shared.create(
                board: board,
                thread: thread,
                name: "Черновик \(draftRecords.count + 1)"
            )
            draftRestoreInProgress = true
            activeDraftID = record.id
            activeDraftName = record.name
            text = initialText
            subject = ""
            sage = false
            opMark = false
            vm.files = []
            vm.message = nil
            draftRecords.insert(record, at: 0)
            await Task.yield()
            draftRestoreInProgress = false
        } catch {
            vm.message = "Не удалось создать черновик: \(error.localizedDescription)"
        }
    }

    private func loadDraft(_ record: ComposeSavedDraft) async {
        guard await persistDraftImmediately() else { return }
        draftSaveTask?.cancel()
        draftRestoreInProgress = true
        activeDraftID = record.id
        activeDraftName = record.name
        text = record.text.isEmpty || initialText.isEmpty || record.text.contains(initialText)
            ? (record.text.isEmpty ? initialText : record.text)
            : record.text + "\n" + initialText
        subject = record.subject
        sage = record.sage
        opMark = record.opMark
        let loaded = await ComposeDraftStore.shared.loadAttachments(for: record)
        vm.files = loaded.files
        await Task.yield()
        draftRestoreInProgress = false
        vm.message = loaded.missing > 0
            ? "Не удалось восстановить вложения: \(loaded.missing). Их нужно добавить заново."
            : nil
    }

    private func handleDeletedDraft(_ id: String) async {
        if activeDraftID == id {
            draftSaveTask?.cancel()
            draftRestoreInProgress = true
            activeDraftID = nil
            activeDraftName = "Черновик"
            UserDefaults.standard.removeObject(forKey: draftKey)
            text = initialText
            subject = ""
            sage = false
            opMark = false
            vm.files = []
            vm.message = nil
            await Task.yield()
            draftRestoreInProgress = false
        }
        try? await ComposeDraftStore.shared.delete(id: id)
        await refreshDraftRecords()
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
                FormatTextView(
                    text: $text,
                    controller: controller,
                    fontFamily: appearance.resolvedFontFamily,
                    fontSize: CGFloat(postFontSize) * bodyScale / 17,
                    light: lightFont,
                    textColor: UIColor(appearance.palette.primaryText),
                    tintColor: UIColor(appearance.palette.accent)
                )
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
                                Text(f.sizeText).font(.caption).foregroundStyle(appearance.palette.secondaryText)
                            }
                            Spacer()
                            Button {
                                vm.remove(f)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(appearance.palette.secondaryText)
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
                            .foregroundStyle(appearance.palette.secondaryText)
                        Spacer()
                        Button("Отменить") {
                            importTask?.cancel()
                            importTask = nil
                            pickerItems = []
                        }
                        .font(.caption)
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
                    Button {
                        showAppPicker = true
                    } label: {
                        Label("Из приложения (скачанное)", systemImage: "square.stack")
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
                    Text(m)
                        .font(.footnote)
                        .foregroundStyle(vm.submissionNeedsReview ? .orange : .red)
                    if vm.submissionNeedsReview {
                        Button {
                            Task {
                                draftSaveTask?.cancel()
                                await vm.confirmPostFound(board: board, thread: thread, draftID: activeDraftID)
                                dismiss()
                            }
                        } label: {
                            Label("Пост найден — закрыть черновик", systemImage: "checkmark.circle")
                        }
                        Button {
                            vm.confirmPostNotFound(board: board, thread: thread)
                        } label: {
                            Label("Проверил тред — поста нет", systemImage: "checkmark.magnifyingglass")
                        }
                    } else if vm.canRetry {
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
                    activeSheet = .preview
                } label: {
                    Label("Просмотр", systemImage: "eye")
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                }
                .buttonStyle(.plain)
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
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
                .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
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
                        .foregroundStyle(appearance.palette.secondaryText)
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
                                    .background(appearance.palette.surface,
                                                in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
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
    @Environment(\.readerAppearance) private var appearance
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
                    .foregroundStyle(appearance.palette.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(appearance.palette.surface)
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
