import SwiftUI

/// Цель выбора папки: что именно переносим или копируем.
struct SavedFolderPickRequest: Identifiable {
    enum Action { case move, copy, saveCopy }
    let id = UUID()
    let action: Action
    let entryIDs: Set<String>
    /// Если переносится сама папка.
    var folderID: String? = nil

    var title: String {
        switch action {
        case .move: return "Переместить в…"
        case .copy: return "Копировать в…"
        case .saveCopy: return "Копировать в «Скачанные»"
        }
    }
}

/// Выбор папки назначения («Скачанные» → корень или любая папка).
struct SavedFolderPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = SavedMediaStore.shared
    let request: SavedFolderPickRequest
    let onPick: (String?) -> Void

    @State private var creating = false
    @State private var newName = ""

    private struct Node: Identifiable {
        let folder: SavedMediaFolder
        let depth: Int
        var id: String { folder.id }
    }

    private var blocked: Set<String> {
        guard let id = request.folderID else { return [] }
        return store.descendantIDs(of: id)
    }

    private var nodes: [Node] {
        var result: [Node] = []
        func walk(_ parent: String?, depth: Int) {
            for folder in store.subfolders(in: parent) where !blocked.contains(folder.id) {
                result.append(Node(folder: folder, depth: depth))
                if depth < 8 { walk(folder.id, depth: depth + 1) }
            }
        }
        walk(nil, depth: 0)
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onPick(nil)
                        dismiss()
                    } label: {
                        Label("Скачанные (корень)", systemImage: "arrow.down.circle")
                    }
                    ForEach(nodes) { node in
                        Button {
                            onPick(node.folder.id)
                            dismiss()
                        } label: {
                            Label(node.folder.name, systemImage: "folder")
                                .padding(.leading, CGFloat(node.depth) * 18)
                        }
                    }
                }
                Section {
                    Button {
                        newName = ""
                        creating = true
                    } label: {
                        Label("Новая папка…", systemImage: "folder.badge.plus")
                    }
                }
            }
            .tint(appearance.palette.accent)
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
            .alert("Новая папка", isPresented: $creating) {
                TextField("Название", text: $newName)
                Button("Создать и выбрать") {
                    if let folder = store.createFolder(name: newName, parent: nil) {
                        onPick(folder.id)
                        dismiss()
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Папка будет создана в корне «Скачанных».")
            }
        }
    }
}

/// Плитка папки в сетке «Скачанных».
struct SavedFolderTile: View {
    @Environment(\.readerAppearance) private var appearance
    let folder: SavedMediaFolder
    let fileCount: Int
    let subfolderCount: Int
    let height: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: height * 0.42))
                .foregroundStyle(appearance.palette.accent)
                .frame(height: height, alignment: .center)
                .frame(maxWidth: .infinity)
            Text(folder.name)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(appearance.palette.primaryText)
            Text(detail)
                .font(.caption2)
                .lineLimit(1)
                .foregroundStyle(appearance.palette.secondaryText)
        }
        .padding(appearance.metrics.cardPadding)
        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                .stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth)
        }
        .contentShape(Rectangle())
    }

    private var detail: String {
        var parts = ["\(fileCount) файл."]
        if subfolderCount > 0 { parts.append("\(subfolderCount) папок") }
        return parts.joined(separator: " · ")
    }
}

/// «Хлебные крошки» текущей папки.
struct SavedFolderBreadcrumbs: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = SavedMediaStore.shared
    let currentID: String?
    let open: (String?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                crumb("Скачанные", id: nil)
                ForEach(store.breadcrumbs(to: currentID)) { folder in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(appearance.palette.secondaryText)
                    crumb(folder.name, id: folder.id)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
    }

    private func crumb(_ title: String, id: String?) -> some View {
        Button(title) { open(id) }
            .font(.footnote.weight(id == currentID ? .semibold : .regular))
            .foregroundStyle(id == currentID ? appearance.palette.primaryText : appearance.palette.accent)
            .buttonStyle(.plain)
    }
}
