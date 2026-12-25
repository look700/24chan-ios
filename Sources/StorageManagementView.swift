import SwiftUI

private struct StorageBucket: Identifiable {
    let id: String
    let title: String
    let detail: String
    let isClearable: Bool
}

struct StorageManagementView: View {
    @Environment(\.readerAppearance) private var appearance
    @State private var sizes: [String: Int] = [:]
    @State private var totalBytes = 0
    @State private var freeBytes: Int?
    @State private var isRefreshing = false
    @State private var clearingBucket: String?
    @State private var pendingClearBucket: StorageBucket?
    @State private var message: String?

    private let buckets: [StorageBucket] = [
        StorageBucket(id: "img", title: "Изображения и миниатюры", detail: "Временный кэш, можно очистить", isClearable: true),
        StorageBucket(id: "threads", title: "Данные тредов", detail: "Перестраиваются при повторном открытии", isClearable: true),
        StorageBucket(id: "catalog", title: "Каталоги", detail: "Снимки списков досок", isClearable: true),
        StorageBucket(id: "boards", title: "Данные досок", detail: "Служебные данные приложения", isClearable: true),
        StorageBucket(id: "archiveThreads", title: "Скачанные треды", detail: "Постоянные офлайн-архивы", isClearable: false),
        StorageBucket(id: "archiveMedia", title: "Медиа офлайн-архивов", detail: "Общие вложения сохранённых тредов", isClearable: false),
        StorageBucket(id: "savedMedia", title: "Скачанные медиа", detail: "Файлы, которые ты сохранил в медиатеку", isClearable: false)
    ]

    var body: some View {
        List {
            Section {
                LabeledContent("Кэш и сохранённые данные", value: DiskCache.sizeText(totalBytes))
                if let freeBytes {
                    LabeledContent("Свободно на устройстве", value: DiskCache.sizeText(freeBytes))
                }
            } header: {
                Text("Объём хранилища")
            } footer: {
                Text("Учитываются локальные кэши и офлайн-архивы, которыми управляет Reader2ch. Файлы, экспортированные в приложение «Файлы», в этот расчёт не входят. Подсчёт может занять несколько секунд.")
            }

            Section {
                ForEach(buckets) { bucket in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(bucket.title)
                            Spacer()
                            Text(DiskCache.sizeText(sizes[bucket.id] ?? 0))
                                .monospacedDigit()
                                .foregroundStyle(appearance.palette.secondaryText)
                        }
                        HStack {
                            Text(bucket.detail)
                                .font(.caption)
                                .foregroundStyle(appearance.palette.secondaryText)
                            Spacer()
                            if bucket.isClearable {
                                if clearingBucket == bucket.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button("Очистить", role: .destructive) {
                                        pendingClearBucket = bucket
                                    }
                                    .font(.caption)
                                    .disabled(isRefreshing || clearingBucket != nil)
                                }
                            } else {
                                Text("Защищено")
                                    .font(.caption)
                                    .foregroundStyle(appearance.palette.secondaryText)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            } header: {
                Text("По категориям")
            } footer: {
                Text("Офлайн-треды, их вложения и отдельно сохранённые медиа защищены от этой очистки. Для удаления используйте соответствующие разделы.")
            }

            Section("Управление архивами") {
                NavigationLink {
                    OfflineArchiveView()
                        .navigationTitle("Скачанные треды")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Скачанные треды", systemImage: "arrow.down.circle")
                }
                NavigationLink {
                    MediaLibraryView(embedsInNavigationStack: false)
                } label: {
                    Label("Медиатека", systemImage: "photo.on.rectangle.angled")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .navigationTitle("Хранилище")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isRefreshing || clearingBucket != nil)
            }
        }
        .overlay {
            if isRefreshing && sizes.isEmpty {
                ProgressView("Подсчитываю файлы…")
            }
        }
        .task {
            if sizes.isEmpty { refresh() }
        }
        .confirmationDialog(
            "Очистить раздел «\(pendingClearBucket?.title ?? "")»?",
            isPresented: Binding(
                get: { pendingClearBucket != nil },
                set: { if !$0 { pendingClearBucket = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Очистить", role: .destructive) {
                if let bucket = pendingClearBucket {
                    pendingClearBucket = nil
                    clear(bucket)
                }
            }
            Button("Отмена", role: .cancel) {
                pendingClearBucket = nil
            }
        } message: {
            Text("Файлы этого раздела будут удалены. Скачанные треды, их вложения и отдельно сохранённые медиа не затрагиваются.")
        }
        .alert("Хранилище", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            let snapshot = await Task.detached(priority: .utility) {
                let ids = ["img", "threads", "catalog", "boards", "archiveThreads", "archiveMedia", "savedMedia"]
                let values = Dictionary(uniqueKeysWithValues: ids.map { ($0, DiskCache.bucketSize($0)) })
                return (values, DiskCache.totalSize(), DiskCache.availableCapacityBytes())
            }.value
            sizes = snapshot.0
            totalBytes = snapshot.1
            freeBytes = snapshot.2
            isRefreshing = false
        }
    }

    private func clear(_ bucket: StorageBucket) {
        guard bucket.isClearable, clearingBucket == nil else { return }
        clearingBucket = bucket.id
        Task {
            let didClear = await Task.detached(priority: .utility) {
                let success = DiskCache.clearCacheBucket(bucket.id)
                if success && bucket.id == "img" {
                    ImageCache.shared.removeAllObjects()
                    URLCache.shared.removeAllCachedResponses()
                }
                return success
            }.value
            clearingBucket = nil
            message = didClear
                ? "Раздел «\(bucket.title)» очищен."
                : "Не удалось очистить раздел «\(bucket.title)»."
            refresh()
        }
    }
}
