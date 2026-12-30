import SwiftUI
import UIKit

/// Все файлы треда одной сеткой. Можно выбрать файлы и сохранить их в Фото.
private enum GallerySaveDestination: Equatable {
    case photos, files, media
}

private enum GalleryFilter: String, CaseIterable, Identifiable {
    case all, images, video, audio, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Все"
        case .images: return "Изображения и GIF"
        case .video: return "Видео"
        case .audio: return "Аудио"
        case .other: return "Другие"
        }
    }
}

struct GalleryView: View {
    @Environment(\.readerAppearance) private var appearance
    let files: [MediaFile]
    let folder: String
    var isOffline: Bool = false
    var origins: [MediaOrigin?] = []
    var onOpenPost: ((Int, MediaOrigin?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @State private var viewer: ViewerState?
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var status: String?
    @State private var saving = false
    @State private var activeSaveDestination: GallerySaveDestination?
    @State private var saveTask: Task<Void, Never>?
    @State private var filter: GalleryFilter = .all
    @AppStorage("expandGallery") private var expandGallery = false
    @AppStorage("disableMedia") private var disableMedia = false

    private var expand: Bool { expandGallery && !disableMedia }

    private func includes(_ file: MediaFile) -> Bool {
        switch filter {
        case .all: return true
        case .images: return file.kind == .image || file.kind == .gif
        case .video: return file.kind == .video || (file.kind == .vlc && !["ogg", "opus", "flac"].contains(file.ext))
        case .audio: return file.kind == .audio || (file.kind == .vlc && ["ogg", "opus", "flac"].contains(file.ext))
        case .other: return file.kind == .other
        }
    }

    private var visibleIndices: [Int] {
        files.indices.filter { includes(files[$0]) }
    }

    private var visibleFiles: [MediaFile] {
        visibleIndices.map { files[$0] }
    }

    private var visibleOrigins: [MediaOrigin?] {
        visibleIndices.map { origins.indices.contains($0) ? origins[$0] : nil }
    }

    private func tapped(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) {
        if selecting {
            guard f.kind != .other else { return }
            if selected.contains(f.id) { selected.remove(f.id) } else { selected.insert(f.id) }
        } else {
            viewer = ViewerState(
                files: visible,
                index: idx,
                isOffline: isOffline,
                postNumbers: visibleOrigins.map { $0?.postNumber ?? 0 },
                origins: visibleOrigins,
                onOpenPost: onOpenPost
            )
        }
    }

    @ViewBuilder
    private func cell(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) -> some View {
        Group {
            if expand {
                ExpandedMedia(file: f, isOffline: isOffline) { tapped(idx, f, visible: visible) }
            } else {
                Thumb(file: f, isOffline: isOffline)
                    .contentShape(Rectangle())
                    .onTapGesture { tapped(idx, f, visible: visible) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if selecting && (f.kind == .image || f.kind == .gif || f.kind == .video) {
                Image(systemName: selected.contains(f.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(f.id) ? appearance.palette.accent : Color.white)
                    .shadow(radius: 2)
                    .padding(5)
            }
        }
    }

    private var savable: [MediaFile] {
        files.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
    }

    private func selectedMedia(from list: [MediaFile]) -> [MediaFile] {
        list.filter { selected.contains($0.id) }
    }

    private func selectedPhotoMedia(from list: [MediaFile]) -> [MediaFile] {
        selectedMedia(from: list).filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
    }

    var body: some View {
        let displayedFiles = visibleFiles
        let savableFiles = savable
        return NavigationStack {
            ScrollView {
                if displayedFiles.isEmpty {
                    EmptyStateView(
                        icon: "photo.on.rectangle.angled",
                        title: "Нет файлов этого типа",
                        message: "Выберите другой фильтр, чтобы посмотреть остальные вложения."
                    )
                    .frame(minHeight: 280)
                } else if expand {
                    LazyVStack(spacing: 8) {
                        ForEach(displayedFiles.indices, id: \.self) { idx in
                            cell(idx, displayedFiles[idx], visible: displayedFiles)
                        }
                    }
                    .padding(4)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize) * 0.8), spacing: appearance.metrics.catalogGridSpacing)],
                        spacing: appearance.metrics.catalogGridSpacing
                    ) {
                        ForEach(displayedFiles.indices, id: \.self) { idx in
                            cell(idx, displayedFiles[idx], visible: displayedFiles)
                        }
                    }
                    .padding(4)
                }
            }
            .background(appearance.palette.canvas.ignoresSafeArea())
            .tint(appearance.palette.accent)
            .navigationTitle(selecting ? "Выбрано: \(selected.count)" : "Файлы: \(displayedFiles.count) / \(files.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
            .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
            .toolbarBackground(appearance.palette.barSurface, for: .bottomBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if selecting {
                        Button("Отмена") { selecting = false; selected = [] }
                    } else {
                        Menu {
                            Button { selecting = true } label: {
                                Label("Выбрать файлы", systemImage: "checkmark.circle")
                            }
                            Button {
                                toggleSave(.photos, items: savableFiles)
                            } label: {
                                Label(saving && activeSaveDestination == .photos ? "Отменить сохранение в Фото" : "Все в Фото (\(savableFiles.count))", systemImage: saving && activeSaveDestination == .photos ? "xmark.circle" : "square.and.arrow.down.on.square")
                            }
                            .disabled((savableFiles.isEmpty && !(saving && activeSaveDestination == .photos)) || (saving && activeSaveDestination != .photos))
                            Button {
                                toggleSave(.files, items: savableFiles)
                            } label: {
                                Label(saving && activeSaveDestination == .files ? "Отменить сохранение в Файлы" : "Все в Файлы (\(savableFiles.count))", systemImage: saving && activeSaveDestination == .files ? "xmark.circle" : "folder")
                            }
                            .disabled((savableFiles.isEmpty && !(saving && activeSaveDestination == .files)) || (saving && activeSaveDestination != .files))
                            Button {
                                toggleSave(.media, items: files.filter { $0.kind != .other })
                            } label: {
                                Label(saving && activeSaveDestination == .media ? "Отменить сохранение в медиа" : "Все в медиа (\(files.filter { $0.kind != .other }.count))", systemImage: saving && activeSaveDestination == .media ? "xmark.circle" : "arrow.down.to.line")
                            }
                            .disabled((files.allSatisfy { $0.kind == .other } && !(saving && activeSaveDestination == .media)) || (saving && activeSaveDestination != .media) || (PrivacyMode.isEnabled && !(saving && activeSaveDestination == .media)))
                        } label: {
                            Text("Сохранить")
                        }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Тип файлов", selection: $filter) {
                            ForEach(GalleryFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if selecting {
                        Button("Все") { selected = Set(displayedFiles.filter { $0.kind != .other }.map { $0.id }) }
                        Spacer()
                        Button(saving && activeSaveDestination == .media ? "Отменить" : "В медиа (\(selected.count))") {
                            let picked = displayedFiles.filter { selected.contains($0.id) }
                            toggleSave(.media, items: picked)
                        }
                        .disabled((selected.isEmpty && !(saving && activeSaveDestination == .media)) || (saving && activeSaveDestination != .media) || (PrivacyMode.isEnabled && !(saving && activeSaveDestination == .media)))
                        Button(saving && activeSaveDestination == .files ? "Отменить" : "В Файлы (\(selectedPhotoMedia(from: displayedFiles).count))") {
                            toggleSave(.files, items: selectedPhotoMedia(from: displayedFiles))
                        }
                        .disabled((selectedPhotoMedia(from: displayedFiles).isEmpty && !(saving && activeSaveDestination == .files)) || (saving && activeSaveDestination != .files))
                        Button(saving && activeSaveDestination == .photos ? "Отменить" : "В Фото (\(selectedPhotoMedia(from: displayedFiles).count))") {
                            toggleSave(.photos, items: selectedPhotoMedia(from: displayedFiles))
                        }
                        .disabled((selectedPhotoMedia(from: displayedFiles).isEmpty && !(saving && activeSaveDestination == .photos)) || (saving && activeSaveDestination != .photos))
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let s = status {
                    Text(s)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                        .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        .padding(.bottom, 60)
                        .padding(.horizontal)
                }
            }
                .onChange(of: filter) { _ in selected = [] }
            .onDisappear { saveTask?.cancel() }
            .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
        }
    }

    private func toggleSave(_ destination: GallerySaveDestination, items: [MediaFile]) {
        if saving {
            guard activeSaveDestination == destination else { return }
            status = "Отменяю загрузку…"
            saveTask?.cancel()
            return
        }
        guard !items.isEmpty else { return }

        saving = true
        activeSaveDestination = destination
        saveTask = Task {
            switch destination {
            case .photos:
                await save(items)
            case .files:
                await saveToFiles(items)
            case .media:
                await saveToMedia(items)
            }
            if Task.isCancelled {
                status = "Загрузка отменена"
            }
            saving = false
            activeSaveDestination = nil
            saveTask = nil
        }
    }

    private func save(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Фото попадают картинки, GIF и mp4/mov")
            return
        }
        var done = 0
        var failed = 0
        var denied = false
        for f in items {
            guard !Task.isCancelled else { break }
            status = "Сохраняю \(done + failed + 1) из \(items.count)…"
            guard let url = resolvedMediaURL(for: f.path, offline: isOffline) else { failed += 1; continue }
            do {
                try await Downloader.saveToPhotos(url, kind: f.kind, fileName: f.name)
                done += 1
            } catch SaveError.denied {
                denied = true
                break
            } catch is CancellationError {
                break
            } catch {
                failed += 1
            }
        }
        if Task.isCancelled {
            status = "Загрузка отменена. Сохранено: \(done)"
            return
        }
        if denied {
            await flash("Нет доступа к Фото. Разрешите добавление в Настройки → \(AppInfo.name) → Фото.")
            return
        }
        selecting = false
        selected = []
        var text = "В Фото сохранено: \(done) из \(items.count)"
        if failed > 0 { text += " (ошибок: \(failed))" }
        await flash(text)
    }

    private func saveToMedia(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind != .other }
        guard !items.isEmpty else {
            await flash("Нет файлов для сохранения в медиатеку.")
            return
        }
        guard !PrivacyMode.isEnabled else {
            await flash("Сохранение отключено в режиме повышенной приватности.")
            return
        }

        let requests = items.compactMap { file -> SavedMediaRequest? in
            guard let remoteURL = API.shared.url(file.path),
                  let sourceURL = resolvedMediaURL(for: file.path, offline: isOffline) else { return nil }
            let sourceIndex = files.firstIndex(where: { $0.id == file.id })
            let origin = sourceIndex.flatMap { origins.indices.contains($0) ? origins[$0] : nil }
            return SavedMediaRequest(
                file: file,
                remoteURL: remoteURL,
                sourceURL: sourceURL,
                origin: origin
            )
        }
        let result = await SavedMediaStore.shared.saveBatch(requests) { completed, total in
            status = "Сохраняю в медиа \(completed) из \(total)…"
        }
        if Task.isCancelled {
            status = "Загрузка отменена. Сохранено: \(result.saved)"
            return
        }
        selecting = false
        selected = []
        var message = "В медиатеку сохранено: \(result.saved)"
        if result.alreadySaved > 0 { message += ", уже было: \(result.alreadySaved)" }
        if result.failed > 0 { message += ", ошибок: \(result.failed)" }
        if requests.count < items.count { message += ", недоступно: \(items.count - requests.count)" }
        await flash(message)
    }

    private func saveToFiles(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Файлы попадают картинки, GIF и mp4/mov")
            return
        }

        let downloads = items.compactMap { file -> MediaDownloadItem? in
            guard let localURL = resolvedMediaURL(for: file.path, offline: isOffline) else { return nil }
            return MediaDownloadItem(url: localURL, name: file.name, size: Int64(max(0, file.size)) * 1024)
        }
        guard !downloads.isEmpty else {
            await flash("Не удалось получить адреса файлов")
            return
        }
        // Загрузка идёт в общем центре: прогресс, пауза и отмена — на индикаторе
        // внизу экрана и в Настройки → Загрузки; уход с экрана её не прерывает.
        MediaDownloadCenter.shared.enqueue(
            key: "gallery:\(folder):\(UUID().uuidString)",
            title: "Выбранные файлы · \(folder)",
            folder: folder,
            items: downloads
        )
        selecting = false
        selected = []
        let skipped = items.count - downloads.count
        await flash("Скачивание началось: \(downloads.count) файлов" + (skipped > 0 ? " (недоступно: \(skipped))" : ""))
    }

    private func flash(_ text: String) async {
        status = text
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        status = nil
    }
}
