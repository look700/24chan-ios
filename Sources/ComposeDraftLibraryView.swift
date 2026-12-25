import SwiftUI

struct ComposeDraftLibraryView: View {
    @Environment(\.readerAppearance) private var appearance
    let board: String
    let thread: Int
    let activeDraftID: String?
    let onSelect: (ComposeSavedDraft) -> Void
    let onCreate: () -> Void
    let onDelete: (String) async -> Void
    let onRename: (ComposeSavedDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var records: [ComposeSavedDraft] = []
    @State private var renameID: String?
    @State private var renameName = ""
    @State private var showingRename = false

    var body: some View {
        NavigationStack {
            List {
                if records.isEmpty {
                    EmptyStateView(
                        icon: "doc.text",
                        title: "Черновиков пока нет",
                        message: "Текст и вложения будут сохраняться автоматически. Нажмите «+», чтобы начать отдельный черновик."
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(records) { record in
                        Button {
                            onSelect(record)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(appearance.palette.primaryText)
                                    Text(record.preview)
                                        .font(.footnote)
                                        .foregroundStyle(appearance.palette.secondaryText)
                                        .lineLimit(2)
                                    HStack(spacing: 8) {
                                        Text(record.updatedAt, style: .relative)
                                        if !record.attachments.isEmpty {
                                            Text("·")
                                            Text("\(record.attachments.count) влож.")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(appearance.palette.secondaryText.opacity(0.75))
                                }
                                Spacer(minLength: 4)
                                if record.id == activeDraftID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Текущий черновик")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                renameID = record.id
                                renameName = record.name
                                showingRename = true
                            } label: {
                                Label("Переименовать", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task {
                                    await onDelete(record.id)
                                    await reload()
                                }
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .navigationTitle("Черновики")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Готово") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        onCreate()
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Новый черновик")
                }
            }
            .alert("Переименовать черновик", isPresented: $showingRename) {
                TextField("Название", text: $renameName)
                Button("Сохранить") {
                    guard let id = renameID else { return }
                    Task {
                        try? await ComposeDraftStore.shared.rename(id: id, name: renameName)
                        await reload()
                        if let updated = records.first(where: { $0.id == id }) {
                            onRename(updated)
                        }
                    }
                }
                Button("Отмена", role: .cancel) {}
            }
            .task { await reload() }
        }
    }

    private func reload() async {
        records = await ComposeDraftStore.shared.records(board: board, thread: thread)
    }
}
