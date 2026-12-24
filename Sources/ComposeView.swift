import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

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
    @State private var postNoticePresented = false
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
                        .disabled(!canSend || vm.busy || vm.isImportingFiles || vm.submissionNeedsReview || vm.acceptedWithoutNumber)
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
                    .presentationDragIndicator(.visible)
            }
            .onChange(of: vm.postedNum) { num in
                if let number = num {
                    UserDefaults.standard.removeObject(forKey: draftKey)
                    onPosted(number)
                    dismiss()
                }
            }
            .onChange(of: vm.acceptedWithoutNumber) { accepted in
                guard accepted else { return }
                UserDefaults.standard.removeObject(forKey: draftKey)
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
                    Text(m)
                        .font(.footnote)
                        .foregroundStyle(vm.submissionNeedsReview ? .orange : .red)
                    if vm.submissionNeedsReview {
                        Button {
                            vm.confirmPostNotFound()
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
