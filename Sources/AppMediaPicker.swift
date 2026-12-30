import SwiftUI

/// Выбор вложения из самого приложения: «Скачанные» (с папками) и медиа из
/// скачанных тредов. Возвращает локальные файлы — дальше они проходят тот же
/// путь, что и файлы из «Файлов» (проверка размера, удаление EXIF, случайное имя).
struct AppMediaPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = SavedMediaStore.shared
    @StateObject private var index = MediaLibraryIndex()

    let limit: Int
    let onPick: ([URL]) -> Void

    private enum Source: String, CaseIterable, Identifiable {
        case saved, threads
        var id: String { rawValue }
        var title: String { self == .saved ? "Скачанные" : "Скачанные треды" }
    }

    @State private var source: Source = .saved
    @State private var folderID: String?
    @State private var selected: [String: URL] = [:]
    @State private var order: [String] = []

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6)]

    private func isAttachable(_ file: MediaFile) -> Bool {
        file.kind == .image || file.kind == .gif || file.kind == .video
    }

    private var savedItems: [SavedMediaEntry] {
        store.entries.filter { $0.folderID == folderID && isAttachable($0.file) && $0.localURL != nil }
    }

    private var threadItems: [MediaLibraryItem] {
        index.downloadedItems.filter { isAttachable($0.file) && $0.cachedURL != nil }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Источник", selection: $source) {
                    ForEach(Source.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if source == .saved, folderID != nil || !store.folders.isEmpty {
                    SavedFolderBreadcrumbs(currentID: folderID) { folderID = $0 }
                }
                content
            }
            .background(appearance.palette.canvas.ignoresSafeArea())
            .navigationTitle("Файлы приложения")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить (\(selected.count))") {
                        onPick(order.compactMap { selected[$0] })
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .tint(appearance.palette.accent)
            .task {
                if index.lastUpdated == nil { await index.refresh() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if source == .saved {
            let folders = store.subfolders(in: folderID)
            if savedItems.isEmpty && folders.isEmpty {
                EmptyStateView(
                    icon: "arrow.down.circle",
                    title: "Нет подходящих файлов",
                    message: "Здесь показываются картинки, GIF и видео из «Скачанных»."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(folders) { folder in
                            Button { folderID = folder.id } label: {
                                SavedFolderTile(
                                    folder: folder,
                                    fileCount: store.entryCount(in: folder.id),
                                    subfolderCount: store.subfolders(in: folder.id).count,
                                    height: 70
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(savedItems) { entry in
                            cell(id: entry.id, file: entry.file, url: entry.localURL)
                        }
                    }
                    .padding(8)
                }
            }
        } else if index.isLoading && threadItems.isEmpty {
            ProgressView("Проверяю скачанные треды…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if threadItems.isEmpty {
            EmptyStateView(
                icon: "arrow.down.circle",
                title: "Нет медиа из скачанных тредов",
                message: "Скачай тред для офлайна — его вложения появятся здесь."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(threadItems) { item in
                        cell(id: item.id, file: item.file, url: item.cachedURL)
                    }
                }
                .padding(8)
            }
        }
    }

    private func cell(id: String, file: MediaFile, url: URL?) -> some View {
        let isSelected = selected[id] != nil
        return Button {
            guard let url else { return }
            if isSelected {
                selected[id] = nil
                order.removeAll { $0 == id }
            } else if selected.count < limit {
                selected[id] = url
                order.append(id)
                Haptics.selection()
            }
        } label: {
            ZStack(alignment: .topLeading) {
                Thumb(file: file, size: 96, localOnly: true, localFileURL: url)
                    .frame(height: 100)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .cornerRadius(6)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(appearance.palette.accent, lineWidth: 3)
                        }
                    }
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? appearance.palette.accent : Color.white)
                    .shadow(radius: 2)
                    .padding(5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil || (!isSelected && selected.count >= limit))
    }
}
