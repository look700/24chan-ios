import SwiftUI
import UIKit

/// Все файлы треда одной сеткой. Можно выбрать файлы и сохранить их в Фото.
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
    let files: [MediaFile]
    let folder: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @State private var viewer: ViewerState?
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var status: String?
    @State private var saving = false
    @State private var filter: GalleryFilter = .all
    @AppStorage("expandGallery") private var expandGallery = false
    @AppStorage("disableMedia") private var disableMedia = false

    private var expand: Bool { expandGallery && !disableMedia }

    private var visibleFiles: [MediaFile] {
        switch filter {
        case .all: return files
        case .images: return files.filter { $0.kind == .image || $0.kind == .gif }
        case .video: return files.filter { $0.kind == .video || ($0.kind == .vlc && !["ogg", "opus", "flac"].contains($0.ext)) }
        case .audio: return files.filter { $0.kind == .audio || ($0.kind == .vlc && ["ogg", "opus", "flac"].contains($0.ext)) }
        case .other: return files.filter { $0.kind == .other }
        }
    }

    private func tapped(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) {
        if selecting {
            guard f.kind == .image || f.kind == .gif || f.kind == .video else { return }
            if selected.contains(f.id) { selected.remove(f.id) } else { selected.insert(f.id) }
        } else {
            viewer = ViewerState(files: visible, index: idx)
        }
    }

    @ViewBuilder
    private func cell(_ idx: Int, _ f: MediaFile, visible: [MediaFile]) -> some View {
        Group {
            if expand {
                ExpandedMedia(file: f) { tapped(idx, f, visible: visible) }
            } else {
                Thumb(file: f)
                    .contentShape(Rectangle())
                    .onTapGesture { tapped(idx, f, visible: visible) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if selecting && (f.kind == .image || f.kind == .gif || f.kind == .video) {
                Image(systemName: selected.contains(f.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(f.id) ? Color.blue : Color.white)
                    .shadow(radius: 2)
                    .padding(5)
            }
        }
    }

    private var savable: [MediaFile] {
        files.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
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
                        columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize) * 0.8), spacing: 4)],
                        spacing: 4
                    ) {
                        ForEach(displayedFiles.indices, id: \.self) { idx in
                            cell(idx, displayedFiles[idx], visible: displayedFiles)
                        }
                    }
                    .padding(4)
                }
            }
            .navigationTitle(selecting ? "Выбрано: \(selected.count)" : "Файлы: \(displayedFiles.count) / \(files.count)")
            .navigationBarTitleDisplayMode(.inline)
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
                                Task { await save(savableFiles) }
                            } label: {
                                Label("Все в Фото (\(savableFiles.count))", systemImage: "square.and.arrow.down.on.square")
                            }
                            .disabled(savableFiles.isEmpty || saving)
                            Button {
                                Task { await saveToFiles(savableFiles) }
                            } label: {
                                Label("Все в Файлы (\(savable.count))", systemImage: "folder")
                            }
                            .disabled(savable.isEmpty || saving)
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
                        Button("Все") { selected = Set(visibleFiles.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }.map { $0.id }) }
                        Spacer()
                        Button("В Файлы (\(selected.count))") {
                            let picked = visibleFiles.filter { selected.contains($0.id) }
                            Task { await saveToFiles(picked) }
                        }
                        .disabled(selected.isEmpty || saving)
                        Button("В Фото (\(selected.count))") {
                            let picked = visibleFiles.filter { selected.contains($0.id) }
                            Task { await save(picked) }
                        }
                        .disabled(selected.isEmpty || saving)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let s = status {
                    Text(s)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.bottom, 60)
                        .padding(.horizontal)
                }
            }
            .onChange(of: filter) { _ in selected = [] }
            .onChange(of: viewer?.id) { _ in
                if let v = viewer {
                    viewer = nil
                    ViewerPresenter.present(v)
                }
            }
        }
    }

    private func save(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Фото попадают картинки, GIF и mp4/mov")
            return
        }
        saving = true
        defer { saving = false }
        var done = 0
        var failed = 0
        var denied = false
        for f in items {
            status = "Сохраняю \(done + failed + 1) из \(items.count)…"
            guard let remoteURL = API.shared.url(f.path) else { failed += 1; continue }
            let url = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            do {
                try await Downloader.saveToPhotos(url, kind: f.kind, fileName: f.name)
                done += 1
            } catch SaveError.denied {
                denied = true
                break
            } catch {
                failed += 1
            }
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

    private func saveToFiles(_ list: [MediaFile]) async {
        let items = list.filter { $0.kind == .image || $0.kind == .gif || $0.kind == .video }
        guard !items.isEmpty else {
            await flash("Нечего сохранять: в Файлы попадают картинки, GIF и mp4/mov")
            return
        }

        saving = true
        defer { saving = false }
        let downloads = items.compactMap { file -> (url: URL, name: String)? in
            guard let remoteURL = API.shared.url(file.path) else { return nil }
            let localURL = DiskCache.localURL("archiveMedia", key: remoteURL.absoluteString) ?? remoteURL
            return (localURL, file.name)
        }
        let urls = downloads.map(\.url)
        let names = downloads.map(\.name)
        let invalid = items.count - urls.count
        let result = await Downloader.saveBatchToDocuments(
            urls,
            folder: folder,
            maxConcurrent: 3,
            fileNames: names
        ) { completed, total in
            status = "Сохраняю в Файлы \(completed) из \(total)…"
        }

        selecting = false
        selected = []
        let failed = result.failed + invalid
        var message = "В Файлы сохранено: \(result.saved) из \(items.count)"
        if failed > 0 { message += " (ошибок: \(failed))" }
        await flash(message)
    }

    private func flash(_ text: String) async {
        status = text
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        status = nil
    }
}
