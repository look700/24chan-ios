import SwiftUI

struct ThreadCollection: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var threads: [FavThread]
    let createdAt: Date

    init(id: String = UUID().uuidString, name: String, threads: [FavThread] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.threads = threads
        self.createdAt = createdAt
    }

    static func normalizedName(_ rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return String(name.prefix(40))
    }
}

struct FavoriteThreadCollectionsView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = AppStore.shared
    @State private var showingCreate = false
    @State private var newName = ""
    @State private var renamingCollection: ThreadCollection?
    @State private var renamedName = ""

    var body: some View {
        List {
            Section {
                NavigationLink(value: CombinedCatalogNavigationRoute.catalog) {
                    Label("Общий каталог по доскам", systemImage: "square.grid.3x3")
                }
            }

            if store.threadCollections.isEmpty {
                EmptyStateView(
                    icon: "square.stack.3d.up",
                    title: "Подборок пока нет",
                    message: "Нажмите «+» сверху, задайте название и соберите в подборку нужные треды. Подборки независимы: один тред может находиться в нескольких."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(store.threadCollections) { collection in
                        NavigationLink {
                            FavoriteThreadCollectionDetailView(collectionID: collection.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "text.book.closed")
                                    .font(.title2)
                                    .foregroundStyle(appearance.palette.accent)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(collection.name)
                                        .lineLimit(1)
                                    Text("\(collection.threads.count) тредов")
                                        .font(.caption)
                                        .foregroundStyle(appearance.palette.secondaryText)
                                }
                                Spacer()
                                Text(collection.createdAt, style: .date)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .contextMenu {
                            Button {
                                renamingCollection = collection
                                renamedName = collection.name
                            } label: {
                                Label("Переименовать", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                store.deleteThreadCollection(collection.id)
                            } label: {
                                Label("Удалить подборку", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap {
                            store.threadCollections.indices.contains($0) ? store.threadCollections[$0].id : nil
                        })
                        for id in ids { store.deleteThreadCollection(id) }
                    }
                } footer: {
                    Text("Каждая подборка хранит собственный список. Изменения в одной не затрагивают остальные.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newName = ""
                    showingCreate = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Создать подборку тредов")
            }
        }
        .alert("Новая подборка", isPresented: $showingCreate) {
            TextField("Название подборки", text: $newName)
            Button("Создать") { _ = store.createThreadCollection(newName) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Название — до 40 символов. Подборки с одинаковыми именами не создаются.")
        }
        .alert("Переименовать подборку", isPresented: Binding(
            get: { renamingCollection != nil },
            set: { if !$0 { renamingCollection = nil } }
        )) {
            TextField("Название", text: $renamedName)
            Button("Сохранить") {
                if let collection = renamingCollection {
                    _ = store.renameThreadCollection(collection.id, to: renamedName)
                }
                renamingCollection = nil
            }
            Button("Отмена", role: .cancel) { renamingCollection = nil }
        } message: {
            Text("Название должно быть непустым и уникальным.")
        }
    }
}

private struct FavoriteThreadCollectionDetailView: View {
    @Environment(\.readerAppearance) private var appearance
    let collectionID: String
    @ObservedObject private var store = AppStore.shared
    @State private var showingThreadPicker = false
    @State private var search = ""

    private var collection: ThreadCollection? {
        store.threadCollections.first { $0.id == collectionID }
    }

    private var displayedThreads: [FavThread] {
        let threads = collection?.threads ?? []
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return threads }
        return threads.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.board.localizedCaseInsensitiveContains(query)
                || displayBoard($0.board).localizedCaseInsensitiveContains(query)
                || String($0.num).contains(query)
        }
    }

    var body: some View {
        List {
            if displayedThreads.isEmpty {
                EmptyStateView(
                    icon: "text.book.closed",
                    title: collection?.threads.isEmpty == false ? "Ничего не найдено" : "Подборка пуста",
                    message: collection?.threads.isEmpty == false
                        ? "Измените поисковый запрос."
                        : "Нажмите «+», чтобы добавить в эту подборку треды из закладок."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(displayedThreads) { thread in
                        NavigationLink(value: thread.ref) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(thread.title.isEmpty ? "Тред №\(thread.num)" : thread.title)
                                    .lineLimit(2)
                                Text("/\(thread.board)/ · № \(thread.num)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap {
                            displayedThreads.indices.contains($0) ? displayedThreads[$0].id : nil
                        })
                        store.removeThreadsFromCollection(ids, collectionID: collectionID)
                    }
                } header: {
                    Text("\(collection?.threads.count ?? 0) тредов")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
        .navigationTitle(collection?.name ?? "Подборка")
        .navigationBarTitleDisplayMode(.inline)
        .compactSearch(text: $search, prompt: "Поиск в подборке")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingThreadPicker = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Добавить треды в подборку")
            }
        }
        .sheet(isPresented: $showingThreadPicker) {
            ThreadCollectionThreadPicker(collectionID: collectionID)
                .presentationDragIndicator(.visible)
        }
    }
}

private struct ThreadCollectionThreadPicker: View {
    @Environment(\.readerAppearance) private var appearance
    let collectionID: String
    @ObservedObject private var store = AppStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selectedIDs = Set<String>()

    private var availableThreads: [FavThread] {
        let existing = Set(store.threadCollections.first(where: { $0.id == collectionID })?.threads.map(\.id) ?? [])
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.bookmarkedThreads.filter { thread in
            !existing.contains(thread.id) && (
                query.isEmpty
                    || thread.title.localizedCaseInsensitiveContains(query)
                    || thread.board.localizedCaseInsensitiveContains(query)
                    || displayBoard(thread.board).localizedCaseInsensitiveContains(query)
                    || String(thread.num).contains(query)
            )
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if availableThreads.isEmpty {
                    EmptyStateView(
                        icon: "bookmark",
                        title: store.bookmarkedThreads.isEmpty ? "Нет закладок" : "Нет доступных тредов",
                        message: store.bookmarkedThreads.isEmpty
                            ? "Добавьте треды из закладок или откройте нужный тред и выберите в его меню «Добавить в подборку»."
                            : "Все закладки уже находятся в этой подборке либо не подходят под поиск."
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        HStack {
                            Text("Выбрано: \(selectedIDs.count)")
                            Spacer()
                            Button("Снять выбор") { selectedIDs.removeAll() }
                                .disabled(selectedIDs.isEmpty)
                        }
                    }
                    ForEach(availableThreads) { thread in
                        Button {
                            if !selectedIDs.insert(thread.id).inserted {
                                selectedIDs.remove(thread.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedIDs.contains(thread.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(thread.id) ? appearance.palette.accent : appearance.palette.secondaryText)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(thread.title.isEmpty ? "Тред №\(thread.num)" : thread.title)
                                        .lineLimit(2)
                                    Text("/\(thread.board)/ · № \(thread.num)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(appearance.palette.secondaryText)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .navigationTitle("Добавить треды")
            .navigationBarTitleDisplayMode(.inline)
            .compactSearch(text: $search, prompt: "Поиск по закладкам")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        store.addThreadsToCollection(
                            store.bookmarkedThreads.filter { selectedIDs.contains($0.id) },
                            collectionID: collectionID
                        )
                        dismiss()
                    }
                    .disabled(selectedIDs.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
