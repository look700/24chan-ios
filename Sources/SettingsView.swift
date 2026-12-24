import SwiftUI
import UniformTypeIdentifiers

private struct SettingsCategoryView: View {
    let category: SettingsCategory
    @AppStorage("theme") private var theme = 0
    @AppStorage("fontStep") private var fontStep = 2
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("blurThumbs") private var blurThumbs = false
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("autoRefresh") private var autoRefresh = false
    @AppStorage("autoRefreshCatalog") private var autoRefreshCatalog = false
    @ObservedObject private var store = AppStore.shared
    @StateObject private var offlineArchive = OfflineArchiveStore.shared
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @State private var confirmDeleteAllDownloads = false
    @State private var isClearingDownloads = false
    @State private var info: String?
    @AppStorage("appLock") private var appLock = false
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("lightFont") private var lightFont = false
    @AppStorage("relativeTime") private var relativeTime = false
    @AppStorage("dateUS") private var dateUS = false
    @AppStorage("catalogGrid") private var catalogGrid = false
    @AppStorage("catalogColumns") private var catalogColumns = 2
    @AppStorage("expandThreads") private var expandThreads = false
    @AppStorage("expandPosts") private var expandPosts = false
    @AppStorage("expandGallery") private var expandGallery = false
    @AppStorage("showMediaExt") private var showExt = false
    @AppStorage("showMediaSize") private var showSize = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("showReactions") private var showReactions = true
    @AppStorage("videoInline") private var videoInline = false
    @AppStorage("muteVideosByDefault") private var muteVideosByDefault = false
    @AppStorage("playbackSpeed") private var playbackSpeed = 1.0
    @AppStorage("slowConnection") private var slowConnection = false
    @AppStorage("hideTopBar") private var hideTopBar = true
    @AppStorage("paranoia") private var paranoia = false
    @AppStorage("disableHistory") private var disableHistory = false
    @AppStorage("disableAnimations") private var disableAnimations = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @AppStorage("postName") private var postName = ""
    @AppStorage("passLoggedIn") private var passLoggedIn = false
    @State private var passcode = ""
    @State private var passBusy = false
    @AppStorage("privacyBlur") private var privacyBlur = true
    @AppStorage("hideOnCapture") private var hideOnCapture = false
    @AppStorage("stripMetadata") private var stripMetadata = true
    @State private var exporting = false
    @State private var importing = false
    @State private var backupDoc = BackupDocument(data: Data())

    var body: some View {
            Form {
                if category == .appearance {
                    Group {
                Section("Сайт") {
                    LabeledContent("Адрес", value: "2ch.su")
                    Label("Используется единственный рабочий адрес сайта.", systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Внешний вид") {
                    Picker("Тема", selection: $theme) {
                        Text("Системная").tag(0)
                        Text("Светлая").tag(1)
                        Text("Тёмная").tag(2)
                    }
                    .pickerStyle(.segmented)

                    Stepper("Размер шрифта: \(fontStep + 1) из 7", value: $fontStep, in: 0...6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Размер текста постов: \(Int(postFontSize))")
                        Slider(value: $postFontSize, in: 12...26, step: 1)
                        Text("№ 12345678 · Так выглядит текст поста. Когда у меня был iPhone, и я заходил в App Store...")
                            .font(.system(size: CGFloat(postFontSize) * bodyScale / 17, weight: lightFont ? .light : .regular))
                    }
                    Toggle("Тонкий шрифт в постах", isOn: $lightFont)
                    Toggle("Время «5 мин. назад» вместо даты", isOn: $relativeTime)
                    Toggle("Дата в американском формате", isOn: $dateUS)

                    VStack(alignment: .leading) {
                        Text("Размер миниатюр: \(Int(thumbSize))")
                        Slider(value: $thumbSize, in: 80...180, step: 10)
                    }
                    Toggle("Размывать миниатюры", isOn: $blurThumbs)
                }

                Section("Посты") {
                    Toggle("Показывать реакции", isOn: $showReactions)
                }

                Section("Каталог") {
                    Toggle("Режим сетки по умолчанию", isOn: $catalogGrid)
                    Stepper("Колонок в сетке: \(catalogColumns)", value: $catalogColumns, in: 2...4)
                }

                Section {
                    Toggle("Раскрывать картинки в тредах", isOn: $expandThreads)
                    Toggle("Раскрывать картинки в ветках ответов", isOn: $expandPosts)
                    Toggle("Раскрывать картинки в галерее", isOn: $expandGallery)
                    Toggle("Показывать расширение файла", isOn: $showExt)
                    Toggle("Показывать размер файла", isOn: $showSize)
                    Toggle("Играть mp4 прямо в ленте", isOn: $videoInline)
                    Toggle("Запускать видео без звука", isOn: $muteVideosByDefault)
                    Picker("Скорость видео по умолчанию", selection: $playbackSpeed) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                            Text("\(rate, specifier: "%.2g")×").tag(rate)
                        }
                    }
                    Toggle("Отключить медиа (только текст)", isOn: $disableMedia)
                } header: {
                    Text("Медиа")
                } footer: {
                    Text("Раскрытые картинки грузят полные файлы, это расходует трафик. В ленте играют только mp4/mov, остальные форматы открываются в просмотрщике. При включённой настройке каждое новое видео запускается без звука; его можно включить вручную в плеере.")
                }

                }
                }
                if category == .privacy {
                    Group {
                Section("Фильтры") {
                    Toggle("Скрывать доски 18+", isOn: $hideNSFW)
                    NavigationLink("Скрытые слова (\(store.hiddenWords.count))") {
                        HiddenWordsView()
                    }
                    NavigationLink("Правила фильтрации (\(store.filterRules.count))") {
                        ContentFiltersView()
                    }
                    Button("Развернуть свёрнутые треды (\(store.collapsedThreads.count))") {
                        store.collapsedThreads = []
                        info = "Все свёрнутые треды развернуты"
                    }
                    .disabled(store.collapsedThreads.isEmpty)
                    Button("Вернуть скрытые треды (\(store.hiddenThreads.count))") {
                        store.hiddenThreads = []
                        info = "Скрытые треды возвращены"
                    }
                    .disabled(store.hiddenThreads.isEmpty)
                }

                Section {
                    Toggle("Медленное соединение", isOn: $slowConnection)
                    Toggle("Режим паранойи", isOn: $paranoia)
                    Toggle("Не вести историю", isOn: Binding(
                        get: { disableHistory },
                        set: { disabled in
                            disableHistory = disabled
                            if disabled {
                                store.history = []
                                OpenThreadStore.shared.closeAll()
                            }
                        }
                    ))
                    Toggle("Отключить анимации", isOn: $disableAnimations)
                } header: {
                    Text("Приватность и поведение")
                } footer: {
                    Text("Медленное соединение: без автообновления и проверки избранного, таймаут запросов дольше. Режим паранойи отключает сохранение истории, отметок прочтения, позиций видео и дискового кэша. При отключении истории вкладка исчезает с нижней панели, а накопленная история очищается.")
                }

                Section("Список тредов") {
                    Toggle("Автообновление списка (раз в 30 секунд)", isOn: $autoRefreshCatalog)
                }

                Section("Открытый тред") {
                    Toggle("Автообновление постов (раз в 30 секунд)", isOn: $autoRefresh)
                    Toggle("Прятать верхнюю панель при прокрутке", isOn: $hideTopBar)
                }

                Section {
                    Toggle("Блокировка Face ID", isOn: Binding(
                        get: { appLock },
                        set: { newValue in
                            Task {
                                let ok = await AppLock.authenticate(
                                    reason: newValue ? "Включить блокировку приложения" : "Выключить блокировку приложения"
                                )
                                if ok {
                                    appLock = newValue
                                } else if newValue {
                                    info = "Не удалось подтвердить. Проверьте, что на телефоне включены Face ID или код-пароль."
                                }
                            }
                        }
                    ))
                    Toggle("Скрывать экран в переключателе приложений", isOn: $privacyBlur)
                    Toggle("Скрывать экран при записи и трансляции", isOn: $hideOnCapture)
                } header: {
                    Text("Безопасность")
                } footer: {
                    Text("Приложение запрашивает Face ID при запуске и после возвращения из фона. Если Face ID не сработает, можно ввести код-пароль телефона. Закрытие экрана при записи действует и на вашу запись для отчёта об ошибке: на ней будет чёрный экран. Скриншоты не затрагиваются.")
                }

                }
                }
                if category == .data {
                    Group {
                Section("Данные") {
                    NavigationLink {
                        StorageManagementView()
                    } label: {
                        Label("Управление хранилищем", systemImage: "externaldrive")
                    }
                    Button(role: .destructive) {
                        confirmDeleteAllDownloads = true
                    } label: {
                        if isClearingDownloads {
                            Label("Удаляю скачанные треды…", systemImage: "hourglass")
                        } else {
                            Label(
                                "Удалить все скачанные треды (\(offlineArchive.entries.count + offlineDownloads.activeCount))",
                                systemImage: "trash"
                            )
                        }
                    }
                    .disabled(isClearingDownloads || (offlineArchive.entries.isEmpty && offlineDownloads.activeCount == 0))
                    Button("Сбросить отметки прочтения", role: .destructive) {
                        ReadStore.shared.clear()
                        info = "Отметки прочтения сброшены"
                    }
                }

                Section {
                    Button {
                        if let d = Backup.export() {
                            backupDoc = BackupDocument(data: d)
                            exporting = true
                        } else {
                            info = "Не удалось собрать копию"
                        }
                    } label: {
                        Label("Сохранить копию в «Файлы»", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        importing = true
                    } label: {
                        Label("Восстановить из файла", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("Резервная копия")
                } footer: {
                    Text("В копию входят настройки, избранное, история, скрытые и свёрнутые треды, скрытые слова, правила фильтрации, отметки прочтения и ваши посты. Сессия пасскода не сохраняется. Копия нужна, если приложение придётся ставить заново через GBox.")
                }

                Section {
                    NavigationLink {
                        FAQView()
                    } label: {
                        Label("FAQ: что умеет приложение", systemImage: "questionmark.circle")
                    }
                    NavigationLink {
                        LogView()
                    } label: {
                        Label("Журнал ошибок", systemImage: "doc.text.magnifyingglass")
                    }
                }

                Section("О приложении") {
                    HStack {
                        Text("Сборка")
                        Spacer()
                        Text("№ \(BuildStamp.run)").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Собрано")
                        Spacer()
                        Text(BuildStamp.date).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Версия кода")
                        Spacer()
                        Text(BuildStamp.commit).foregroundStyle(.secondary)
                    }
                    Text("Неофициальный клиент. Не связан с администрацией сайтов.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    NavigationLink("Лицензии и пояснения") {
                        LicensesView()
                    }
                }

                Section("Файлы") {
                    Text("Кнопка «Сохранить медиа в Файлы» в треде сохраняет вложения в папку приложения. Её видно в приложении «Файлы» → «На iPhone» → «\(AppInfo.name)».")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Имя по умолчанию", text: $postName)
                    Toggle("Удалять EXIF и геотеги из картинок", isOn: $stripMetadata)
                    if passLoggedIn {
                        Label("Пасскод активен", systemImage: "checkmark.seal")
                        Button("Выйти из пасскода", role: .destructive) {
                            PostingAPI.logout()
                            passLoggedIn = false
                        }
                    } else {
                        SecureField("Пасскод", text: $passcode)
                        Button(passBusy ? "Вхожу…" : "Войти по пасскоду") {
                            Task {
                                passBusy = true
                                do {
                                    try await PostingAPI.passLogin(passcode)
                                    passLoggedIn = true
                                    passcode = ""
                                    info = "Пасскод принят"
                                } catch {
                                    info = error.localizedDescription
                                }
                                passBusy = false
                            }
                        }
                        .disabled(passcode.isEmpty || passBusy)
                    }
                } header: {
                    Text("Постинг")
                } footer: {
                    Text("С пасскодом капча не нужна. Сам пасскод в приложении не сохраняется, хранится только сессия сайта. Очистка EXIF работает для JPEG и PNG без потери качества, у видео и GIF метаданные не трогаются.")
                }
                }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(category.title)
            .fileExporter(
                isPresented: $exporting,
                document: backupDoc,
                contentType: .propertyList,
                defaultFilename: "Reader2ch-backup"
            ) { result in
                switch result {
                case .success: info = "Копия сохранена"
                case .failure(let e): info = "Не удалось сохранить: \(e.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [.propertyList, .data]
            ) { result in
                switch result {
                case .success(let url):
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    if let d = try? Data(contentsOf: url), let n = Backup.restore(d) {
                        info = "Восстановлено значений: \(n). Если что-то выглядит по-старому, перезапустите приложение."
                    } else {
                        info = "Этот файл не похож на копию Reader2ch"
                    }
                case .failure(let e):
                    info = "Не удалось открыть файл: \(e.localizedDescription)"
                }
            }
            .confirmationDialog(
                "Удалить все скачанные треды?",
                isPresented: $confirmDeleteAllDownloads,
                titleVisibility: .visible
            ) {
                Button("Удалить все скачанные треды", role: .destructive) {
                    deleteAllDownloads()
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Будут удалены локальные копии всех тредов и вложения, которые больше не используются другими архивами.")
            }
            .alert("Готово", isPresented: Binding(
                get: { info != nil },
                set: { if !$0 { info = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(info ?? "")
            }
    }

    private func deleteAllDownloads() {
        guard !isClearingDownloads else { return }
        isClearingDownloads = true
        Task {
            await offlineDownloads.clearAllAndWait()
            isClearingDownloads = false
            info = "Скачанные треды и их неиспользуемые вложения удалены. Закладки не затронуты."
        }
    }
}

private enum SettingsCategory {
    case appearance, privacy, data

    var title: String {
        switch self {
        case .appearance: return "Интерфейс и медиа"
        case .privacy: return "Чтение и приватность"
        case .data: return "Данные и помощь"
        }
    }
}

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Навигация") {
                    NavigationLink {
                        TabOrderSettingsView()
                    } label: {
                        Label("Нижняя панель и разделы", systemImage: "square.grid.2x2")
                    }
                }
                Section("Медиатека") {
                    NavigationLink {
                        MediaLibrarySettingsView()
                    } label: {
                        Label("Отображение и поведение", systemImage: "photo.on.rectangle.angled")
                    }
                }
                Section("Интерфейс") {
                    NavigationLink {
                        SettingsCategoryView(category: .appearance)
                    } label: {
                        Label("Внешний вид, каталог и медиа", systemImage: "paintbrush")
                    }
                }
                Section("Чтение и приватность") {
                    NavigationLink {
                        SettingsCategoryView(category: .privacy)
                    } label: {
                        Label("Автообновление, фильтры и защита", systemImage: "hand.raised")
                    }
                }
                Section("Данные и помощь") {
                    NavigationLink {
                        SettingsCategoryView(category: .data)
                    } label: {
                        Label("Кэш, резервная копия и постинг", systemImage: "externaldrive")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Настройки")
        }
    }
}

struct MediaLibrarySettingsView: View {
    @AppStorage("mediaLibraryShowSaved") private var showSavedSection = true
    @AppStorage("mediaLibraryShowDownloadedThreads") private var showDownloadedThreadsSection = true
    @AppStorage("mediaLibraryShowCache") private var showCacheSection = true
    @AppStorage("mediaLibraryRememberLastSection") private var rememberLastSection = true
    @AppStorage("mediaLibraryDefaultSection") private var defaultSectionRaw = "saved"
    @AppStorage("mediaLibraryDefaultSort") private var defaultSortRaw = "newest"
    @AppStorage("mediaLibraryGridSize") private var gridSize = 112.0
    @AppStorage("mediaLibraryShowFileNames") private var showFileNames = true
    @AppStorage("mediaLibraryShowSourceInfo") private var showSourceInfo = true
    @State private var showResetConfirmation = false

    private var visibleSections: [MediaLibrarySection] {
        MediaLibrarySection.allCases.filter { section in
            switch section {
            case .saved: return showSavedSection
            case .downloadedThreads: return showDownloadedThreadsSection
            case .cache: return showCacheSection
            }
        }
    }

    private func normalizeDefaultSection() {
        if !showSavedSection && !showDownloadedThreadsSection && !showCacheSection {
            showSavedSection = true
        }
        guard !visibleSections.contains(where: { $0.rawValue == defaultSectionRaw }),
              let first = visibleSections.first else { return }
        defaultSectionRaw = first.rawValue
    }

    private var defaultSectionSelection: Binding<String> {
        Binding(
            get: { defaultSectionRaw },
            set: { value in
                guard visibleSections.contains(where: { $0.rawValue == value }) else { return }
                defaultSectionRaw = value
            }
        )
    }

    private var defaultSortSelection: Binding<String> {
        Binding(get: { defaultSortRaw }, set: { defaultSortRaw = $0 })
    }

    private func resetSettings() {
        showSavedSection = true
        showDownloadedThreadsSection = true
        showCacheSection = true
        rememberLastSection = true
        defaultSectionRaw = "saved"
        defaultSortRaw = "newest"
        gridSize = 112
        showFileNames = true
        showSourceInfo = true
        UserDefaults.standard.set("saved", forKey: "mediaLibraryLastSection")
    }

    var body: some View {
        Form {
            Section("Открытие медиатеки") {
                Toggle("Запоминать последний раздел", isOn: $rememberLastSection)
                if !rememberLastSection {
                    Picker("Открывать по умолчанию", selection: defaultSectionSelection) {
                        ForEach(visibleSections) { section in
                            Text(section.title).tag(section.rawValue)
                        }
                    }
                }
                Picker("Сортировка по умолчанию", selection: defaultSortSelection) {
                    ForEach(MediaLibrarySort.allCases) { sort in
                        Text(sort.title).tag(sort.rawValue)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Размер карточек")
                        Spacer()
                        Text("\(Int(gridSize)) pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $gridSize, in: 88...160, step: 8)
                    HStack {
                        Text("Компактно")
                        Spacer()
                        Text("Крупно")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Toggle("Показывать имена файлов", isOn: $showFileNames)
                Toggle("Показывать доску и источник", isOn: $showSourceInfo)
            } header: {
                Text("Отображение")
            } footer: {
                Text("Настройки влияют только на карточки медиатеки и не меняют отображение вложений в тредах и галерее.")
            }

            Section {
                Button("Вернуть настройки медиатеки по умолчанию") {
                    showResetConfirmation = true
                }
            }
        }
        .navigationTitle("Медиатека")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { normalizeDefaultSection() }
        .onChange(of: showSavedSection) { _ in normalizeDefaultSection() }
        .onChange(of: showDownloadedThreadsSection) { _ in normalizeDefaultSection() }
        .onChange(of: showCacheSection) { _ in normalizeDefaultSection() }
        .confirmationDialog(
            "Сбросить настройки медиатеки?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Сбросить", role: .destructive) { resetSettings() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут сброшены только параметры отображения и открытия медиатеки. Сохранённые файлы не затрагиваются.")
        }
    }
}

struct HiddenWordsView: View {
    @ObservedObject private var store = AppStore.shared
    @State private var newWord = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Новое слово", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { add() }
                    Button("Добавить") { add() }
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Треды, где слово встречается в заголовке или тексте ОП-поста, скрываются в каталоге.")
            }

            Section {
                ForEach(store.hiddenWords, id: \.self) { Text($0) }
                    .onDelete { store.hiddenWords.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("Скрытые слова")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        let w = newWord.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !store.hiddenWords.contains(w) else { return }
        store.hiddenWords.append(w)
        newWord = ""
    }
}


struct TabOrderSettingsView: View {
    @AppStorage("tabOrder") private var storedOrder = AppTab.defaultOrder
    @AppStorage("hiddenTabs") private var hiddenTabs = ""
    @AppStorage("disableHistory") private var disableHistory = false
    @State private var order = AppTab.allCases

    private var hidden: Set<String> {
        Set(hiddenTabs.split(separator: ",").map(String.init))
    }

    private func isVisible(_ tab: AppTab) -> Bool {
        tab == .settings || (!hidden.contains(tab.rawValue) && !(tab == .history && disableHistory))
    }

    var body: some View {
        List {
            Section {
                ForEach(order) { tab in
                    HStack(spacing: 12) {
                        Image(systemName: tab.symbol)
                            .frame(width: 24)
                            .foregroundStyle(.secondary)
                        Text(tab.title)
                        Spacer()
                        if tab == .settings {
                            Text("Всегда доступна")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Toggle("Показывать вкладку \(tab.title)", isOn: Binding(
                                get: { isVisible(tab) },
                                set: { value in
                                    var updated = hidden
                                    if value { updated.remove(tab.rawValue) }
                                    else { updated.insert(tab.rawValue) }
                                    hiddenTabs = updated.sorted().joined(separator: ",")
                                }
                            ))
                            .labelsHidden()
                            .disabled(tab == .history && disableHistory)
                        }
                    }
                    .opacity(tab == .history && disableHistory ? 0.45 : 1)
                }
                .onMove(perform: move)
            } header: {
                Label("Вкладки", systemImage: "square.grid.2x2")
            } footer: {
                Text("Все включённые вкладки помещаются на нижнюю панель без пункта «Ещё». Настройки всегда доступны. Порядок меняется перетаскиванием строк.")
            }

            Section {
                NavigationLink {
                    TabSectionsSettingsView()
                } label: {
                    Label("Внутренние разделы вкладок", systemImage: "rectangle.3.group")
                }
            } footer: {
                Text("Здесь можно отдельно скрыть ненужные подразделы внутри «Досок», «Избранного», «Тредов», «Истории» и «Медиа».")
            }
        }
        .navigationTitle("Навигация")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { restoreOrder() }
    }

    private func restoreOrder() {
        let saved = storedOrder.split(separator: ",").compactMap { AppTab(rawValue: String($0)) }
        var result: [AppTab] = []
        for tab in saved + AppTab.allCases where !result.contains(tab) { result.append(tab) }
        order = result
    }

    private func move(from source: IndexSet, to destination: Int) {
        order.move(fromOffsets: source, toOffset: destination)
        storedOrder = order.map(\.rawValue).joined(separator: ",")
    }
}

struct TabSectionsSettingsView: View {
    @AppStorage("boardsShowRecent") private var boardsShowRecent = true
    @AppStorage("boardsShowPinned") private var boardsShowPinned = true
    @AppStorage("hideFavBoards") private var hideFavBoards = false
    @AppStorage("favoritesShowBoards") private var favoritesShowBoards = true
    @AppStorage("favoritesShowCatalog") private var favoritesShowCatalog = true
    @AppStorage("threadsShowBookmarks") private var threadsShowBookmarks = true
    @AppStorage("threadsShowDownloaded") private var threadsShowDownloaded = true
    @AppStorage("historyShowHistory") private var historyShowHistory = true
    @AppStorage("historyShowMyPosts") private var historyShowMyPosts = true
    @AppStorage("historyShowReplies") private var historyShowReplies = true
    @AppStorage("mediaLibraryShowSaved") private var mediaShowSaved = true
    @AppStorage("mediaLibraryShowDownloadedThreads") private var mediaShowDownloaded = true
    @AppStorage("mediaLibraryShowCache") private var mediaShowCache = true
    @AppStorage("disableHistory") private var disableHistory = false

    var body: some View {
        Form {
            Section {
                Toggle("Недавние доски", isOn: $boardsShowRecent)
                Toggle("Закреплённые доски", isOn: $boardsShowPinned)
                Toggle("Избранные доски", isOn: Binding(
                    get: { !hideFavBoards },
                    set: { hideFavBoards = !$0 }
                ))
            } header: {
                Label("Доски", systemImage: "square.grid.2x2")
            } footer: {
                Text("Список категорий досок остаётся основным содержимым вкладки.")
            }

            Section {
                Toggle("Доски", isOn: $favoritesShowBoards)
                    .disabled(favoritesShowBoards && !favoritesShowCatalog)
                Toggle("Каталог тредов", isOn: $favoritesShowCatalog)
                    .disabled(favoritesShowCatalog && !favoritesShowBoards)
            } header: {
                Label("Избранное", systemImage: "star")
            }

            Section {
                Toggle("Закладки", isOn: $threadsShowBookmarks)
                    .disabled(threadsShowBookmarks && !threadsShowDownloaded)
                Toggle("Скачанные", isOn: $threadsShowDownloaded)
                    .disabled(threadsShowDownloaded && !threadsShowBookmarks)
            } header: {
                Label("Треды", systemImage: "text.book.closed")
            }

            Section {
                Toggle("История просмотров", isOn: $historyShowHistory)
                    .disabled(historyShowHistory && !historyShowMyPosts && !historyShowReplies)
                Toggle("Мои посты", isOn: $historyShowMyPosts)
                    .disabled(historyShowMyPosts && !historyShowHistory && !historyShowReplies)
                Toggle("Ответы", isOn: $historyShowReplies)
                    .disabled(historyShowReplies && !historyShowHistory && !historyShowMyPosts)
            } header: {
                Label("История", systemImage: "clock")
            } footer: {
                Text(disableHistory
                    ? "Сбор истории просмотров выключен глобальной настройкой приватности. Раздел можно оставить скрытым или включить снова."
                    : "Отключение истории просмотров здесь скрывает только подраздел; настройка приватности отдельно управляет сбором истории.")
            }

            Section {
                Toggle("Скачанные", isOn: $mediaShowSaved)
                    .disabled(mediaShowSaved && !mediaShowDownloaded && !mediaShowCache)
                Toggle("Скачанные треды", isOn: $mediaShowDownloaded)
                    .disabled(mediaShowDownloaded && !mediaShowSaved && !mediaShowCache)
                Toggle("Кэш", isOn: $mediaShowCache)
                    .disabled(mediaShowCache && !mediaShowSaved && !mediaShowDownloaded)
            } header: {
                Label("Медиа", systemImage: "photo.on.rectangle")
            } footer: {
                Text("Скрытие разделов не удаляет файлы и не очищает данные.")
            }
        }
        .navigationTitle("Внутренние разделы")
        .navigationBarTitleDisplayMode(.inline)
    }
}
