import SwiftUI
import UniformTypeIdentifiers

private enum StorageConfirmation: Equatable {
    case resetReadMarks
    case deleteAllDownloads
    case clearFourChanSession
    case clearFourChanDrafts
    case clearTwoChanDrafts
    case clearFourChanBoardNames
}

private struct SettingsCategoryView: View {
    let category: SettingsCategory
    @Environment(\.readerAppearance) private var appearance
    @AppStorage("hideNSFW") private var hideNSFW = false
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("autoRefreshCatalog") private var autoRefreshCatalog = false
    @AppStorage("readingDensity") private var readingDensity = 1
    @AppStorage("readingHideMedia") private var readingHideMedia = false
    @ObservedObject private var store = AppStore.shared
    @StateObject private var offlineArchive = OfflineArchiveStore.shared
    @ObservedObject private var offlineDownloads = OfflineDownloadManager.shared
    @State private var storageConfirmation: StorageConfirmation?
    @State private var isClearingDownloads = false
    @State private var info: String?
    @AppStorage("appLock") private var appLock = false
    @AppStorage("catalogGrid") private var catalogGrid = false
    @AppStorage("catalogColumns") private var catalogColumns = 2
    @AppStorage("expandThreads") private var expandThreads = false
    @AppStorage("expandPosts") private var expandPosts = false
    @AppStorage("expandGallery") private var expandGallery = false
    @AppStorage("showMediaExt") private var showExt = false
    @AppStorage("showMediaSize") private var showSize = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("videoInline") private var videoInline = false
    @AppStorage("muteVideosByDefault") private var muteVideosByDefault = false
    @AppStorage("playbackSpeed") private var playbackSpeed = 1.0
    @AppStorage("slowConnection") private var slowConnection = false
    @AppStorage("hideTopBar") private var hideTopBar = true
    @AppStorage("paranoia") private var paranoia = false
    @AppStorage("disableHistory") private var disableHistory = false
    @AppStorage("disableAnimations") private var disableAnimations = false
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("reselectTabReturnsToRoot") private var reselectTabReturnsToRoot = true
    @AppStorage("postName") private var postName = ""
    @AppStorage("fourChanPostName") private var fourChanPostName = ""
    @State private var isClearingFourChanSession = false
    @State private var twoChanDraftCount = 0
    @State private var twoChanDraftBytes = 0
    @State private var fourChanHasWebsiteData: Bool?
    @State private var isCheckingFourChanSession = false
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
            if category == .catalog {
                Section {
                    Toggle("Режим сетки по умолчанию", isOn: $catalogGrid)
                    Stepper("Колонок в сетке: \(catalogColumns)", value: $catalogColumns, in: 2...4)
                } header: {
                    Label("Каталог тредов", systemImage: "square.grid.2x2")
                } footer: {
                    Text("Эти параметры задают начальный вид каталогов. Режим и сортировку можно менять непосредственно в списке тредов.")
                }
            }

            if category == .media {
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
                    Toggle("Режим только текста (без медиа)", isOn: $disableMedia)
                } header: {
                    Label("Медиа в тредах и галерее", systemImage: "play.rectangle")
                } footer: {
                    Text("Раскрытые картинки загружают полные файлы и расходуют трафик. В ленте воспроизводятся mp4/mov, остальные форматы открываются в просмотрщике. Беззвучный запуск можно изменить прямо в плеере.")
                }

                Section {
                    NavigationLink {
                        MediaLibrarySettingsView()
                    } label: {
                        Label("Настройки медиатеки", systemImage: "photo.on.rectangle.angled")
                    }
                }
            }

            if category == .reading {
                Section {
                    Picker("Плотность постов", selection: $readingDensity) {
                        Text("Компактно").tag(0)
                        Text("Обычно").tag(1)
                        Text("Свободно").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Скрывать медиа при чтении", isOn: $readingHideMedia)
                } header: {
                    Label("Отображение треда", systemImage: "text.alignleft")
                } footer: {
                    Text("Скрытие медиа убирает вложения из ленты, но не отключает их в галерее. Переключатель также доступен в меню открытого треда.")
                }

                Section {
                    Toggle("Автообновление списка (раз в 30 секунд)", isOn: $autoRefreshCatalog)
                    Toggle("Автообновление постов (раз в 30 секунд)", isOn: $autoRefresh)
                } header: {
                    Label("Автообновление", systemImage: "arrow.clockwise")
                } footer: {
                    Text("Автообновление может приостанавливаться при включённом режиме медленного соединения.")
                }

                Section {
                    Toggle("Прятать верхнюю панель при прокрутке", isOn: $hideTopBar)
                } header: {
                    Label("Поведение при прокрутке", systemImage: "arrow.up.arrow.down")
                }
            }

            if category == .filters {
                Section {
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
                } header: {
                    Label("Фильтры содержимого", systemImage: "line.3.horizontal.decrease.circle")
                } footer: {
                    Text("Фильтры применяются к каталогам и лентам. Сброс скрытых или свёрнутых тредов не удаляет сами треды.")
                }
            }

            if category == .privacy {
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
                    Toggle("Тактильный отклик", isOn: $hapticsEnabled)
                } header: {
                    Label("Приватность и поведение", systemImage: "hand.raised")
                } footer: {
                    Text("Медленное соединение отключает автообновление и проверку избранного, увеличивая таймауты. Режим паранойи ограничивает локальное сохранение истории, отметок прочтения, позиций видео и дискового кэша. При отключении истории вкладка «История» скрывается, а накопленная история очищается.")
                }
            }

            if category == .security {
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
                    Label("Защита приложения", systemImage: "lock.shield")
                } footer: {
                    Text("Face ID запрашивается при запуске и после возвращения из фона. При неудаче можно использовать код-пароль телефона. Защита при записи скрывает изображение экрана в трансляциях и записях, но не блокирует обычные скриншоты.")
                }
            }

            if category == .storage {
                Section {
                    NavigationLink {
                        StorageManagementView()
                    } label: {
                        Label("Управление хранилищем", systemImage: "externaldrive")
                    }
                    Button(role: .destructive) {
                        storageConfirmation = .deleteAllDownloads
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
                    Button {
                        storageConfirmation = .resetReadMarks
                    } label: {
                        Label("Сбросить отметки прочтения", systemImage: "checkmark.circle")
                    }
                } header: {
                    Label("Хранилище и данные", systemImage: "externaldrive")
                } footer: {
                    Text("Очистка кэша и управление отдельными хранилищами находятся на экране управления хранилищем. Удаление офлайн-тредов не затрагивает закладки.")
                }
            }

            if category == .backup {
                Section {
                    Button {
                        if let data = Backup.export() {
                            backupDoc = BackupDocument(data: data)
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
                    Label("Резервная копия", systemImage: "arrow.triangle.2.circlepath")
                } footer: {
                    Text("В копию входят настройки, избранное, история, скрытые и свёрнутые треды, скрытые слова, правила фильтрации, отметки прочтения и ваши посты. Сессия пасскода не сохраняется.")
                }
            }

            if category == .about {
                Section {
                    NavigationLink {
                        FAQView()
                    } label: {
                        Label("Справка и FAQ", systemImage: "questionmark.circle")
                    }
                    NavigationLink {
                        LogView()
                    } label: {
                        Label("Журнал ошибок", systemImage: "doc.text.magnifyingglass")
                    }
                    NavigationLink("Лицензии и пояснения") {
                        LicensesView()
                    }
                } header: {
                    Label("Помощь", systemImage: "questionmark.circle")
                }

                Section {
                    LabeledContent("Сборка", value: "№ \(BuildStamp.run)")
                    LabeledContent("Собрано", value: BuildStamp.date)
                    LabeledContent("Версия кода", value: BuildStamp.commit)
                    Text("Неофициальный клиент. Не связан с администрацией сайтов.")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                } header: {
                    Label("О приложении", systemImage: "info.circle")
                }

                Section {
                    Text("Кнопка «Сохранить медиа в Файлы» в треде сохраняет вложения в папку приложения. Её видно в приложении «Файлы» → «На iPhone» → «\(AppInfo.name)».")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                } header: {
                    Label("Файлы", systemImage: "folder")
                }
            }

            if category == .posting {
                Section {
                    TextField("Имя по умолчанию", text: $postName)
                    Toggle("Удалять EXIF и геотеги из картинок", isOn: $stripMetadata)
                    if passLoggedIn {
                        Label("Пасскод сохранён", systemImage: "checkmark.seal")
                        Button(passBusy ? "Проверяю сессию…" : "Проверить сессию") {
                            Task {
                                passBusy = true
                                do {
                                    let active = try await PostingAPI.passSessionIsActive()
                                    passLoggedIn = active
                                    info = active
                                        ? "Сервер подтвердил доступ без CAPTCHA"
                                        : "Сессия пасскода не действует. Для публикации потребуется CAPTCHA или повторный вход."
                                } catch {
                                    // Сетевая ошибка не доказывает, что сессия истекла.
                                    info = "Не удалось проверить сессию: \(error.localizedDescription)"
                                }
                                passBusy = false
                            }
                        }
                        .disabled(passBusy)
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
                    Label("Публикация постов", systemImage: "paperplane")
                } footer: {
                    Text("С пасскодом капча не нужна. Сам пасскод в приложении не сохраняется, хранится только сессия сайта. Очистка EXIF работает для JPEG и PNG без потери качества; метаданные видео и GIF не меняются.")
                }

                Section {
                    LabeledContent("Сохранённые черновики", value: "\(twoChanDraftCount)")
                    LabeledContent(
                        "Объём вложений",
                        value: ByteCountFormatter.string(fromByteCount: Int64(twoChanDraftBytes), countStyle: .file)
                    )
                    Button("Удалить все черновики Двача", role: .destructive) {
                        storageConfirmation = .clearTwoChanDrafts
                    }
                    .disabled(twoChanDraftCount == 0)
                } footer: {
                    Text("Черновики Двача хранятся отдельно от настроек и резервных копий. Для них выделено до 200 МБ; режим паранойи отключает автосохранение, но техническая отметка незавершённой отправки сохраняется для защиты от дублей.")
                }

                Section {
                    TextField("Имя по умолчанию для 4chan", text: $fourChanPostName)
                    Button {
                        storageConfirmation = .clearFourChanSession
                    } label: {
                        if isClearingFourChanSession {
                            Label("Очищаю сессию…", systemImage: "hourglass")
                        } else {
                            Label("Очистить сессию 4chan", systemImage: "trash")
                        }
                    }
                    .disabled(isClearingFourChanSession)
                    if let fourChanHasWebsiteData {
                        Label(
                            fourChanHasWebsiteData ? "Локальные данные сайта сохранены" : "Локальных данных сайта пока нет",
                            systemImage: fourChanHasWebsiteData ? "checkmark.circle" : "circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                    } else if isCheckingFourChanSession {
                        Label("Проверяю данные сайта…", systemImage: "hourglass")
                            .font(.footnote)
                            .foregroundStyle(appearance.palette.secondaryText)
                    }
                    Button("Проверить состояние сессии") { refreshFourChanSessionStatus() }
                        .disabled(isCheckingFourChanSession)
                    Button {
                        storageConfirmation = .clearFourChanDrafts
                    } label: {
                        Label("Удалить черновики 4chan", systemImage: "trash")
                    }
                    Button {
                        storageConfirmation = .clearFourChanBoardNames
                    } label: {
                        Label("Сбросить имена для досок", systemImage: "person.crop.circle.badge.xmark")
                    }
                    Text("Форма, CAPTCHA и вложения работают через официальный сайт внутри приложения. Cookies сохраняются между открытиями. Имя подставляется только в пустое поле или вместо Anonymous. Введённое имя запоминается отдельно для каждой доски. Текст, тема и имя черновика сохраняются отдельно для каждой доски и треда; вложения и CAPTCHA не сохраняются.")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                } header: {
                    Label("4chan", systemImage: "globe")
                } footer: {
                    Text("Для нового треда 4chan требует изображение. Если вы впервые публикуете, сайт может попросить подождать 15 минут после получения CAPTCHA. Статус выше показывает только наличие локальных данных сайта, а не подтверждает активность 4chan Pass. Режим паранойи отключает сохранение черновиков. Очистка сессии удаляет cookies и локальные данные 4chan; после неё потребуется заново принять условия сайта.")
                }
                .onAppear { refreshFourChanSessionStatus() }
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $exporting,
            document: backupDoc,
            contentType: .propertyList,
            defaultFilename: "24chan-backup"
        ) { result in
            switch result {
            case .success: info = "Копия сохранена"
            case .failure(let error): info = "Не удалось сохранить: \(error.localizedDescription)"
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
                if let data = try? Data(contentsOf: url), let count = Backup.restore(data) {
                    info = "Восстановлено значений: \(count). Если что-то выглядит по-старому, перезапустите приложение."
                } else {
                    info = "Этот файл не похож на резервную копию 24chan"
                }
            case .failure(let error):
                info = "Не удалось открыть файл: \(error.localizedDescription)"
            }
        }
        .confirmationDialog(
            storageConfirmation == .resetReadMarks
                ? "Сбросить все отметки прочтения?"
                : (storageConfirmation == .deleteAllDownloads
                    ? "Удалить все скачанные треды?"
                    : (storageConfirmation == .clearTwoChanDrafts
                        ? "Удалить черновики Двача?"
                        : (storageConfirmation == .clearFourChanSession
                            ? "Очистить сессию 4chan?"
                            : (storageConfirmation == .clearFourChanDrafts
                                ? "Удалить черновики 4chan?"
                                : "Сбросить имена досок 4chan?")))),
            isPresented: Binding(
                get: { storageConfirmation != nil },
                set: { if !$0 { storageConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if storageConfirmation == .resetReadMarks {
                Button("Сбросить отметки", role: .destructive) {
                    ReadStore.shared.clear()
                    info = "Отметки прочтения сброшены"
                    storageConfirmation = nil
                }
            } else if storageConfirmation == .deleteAllDownloads {
                Button("Удалить все скачанные треды", role: .destructive) {
                    deleteAllDownloads()
                    storageConfirmation = nil
                }
            } else if storageConfirmation == .clearTwoChanDrafts {
                Button("Удалить черновики Двача", role: .destructive) {
                    Task {
                        do {
                            try await ComposeDraftStore.shared.clearAll()
                            let legacyKeys = UserDefaults.standard.dictionaryRepresentation().keys
                                .filter { $0.hasPrefix("draft.") }
                            for key in legacyKeys { UserDefaults.standard.removeObject(forKey: key) }
                            twoChanDraftCount = 0
                            twoChanDraftBytes = 0
                            info = "Черновики Двача и их вложения удалены. Посты и история не затронуты."
                        } catch {
                            info = error.localizedDescription
                        }
                    }
                    storageConfirmation = nil
                }
            } else if storageConfirmation == .clearFourChanSession {
                Button("Очистить сессию 4chan", role: .destructive) {
                    storageConfirmation = nil
                    isClearingFourChanSession = true
                    FourChanSessionStore.clear {
                        isClearingFourChanSession = false
                        fourChanHasWebsiteData = false
                        info = "Сессия 4chan очищена. При следующем открытии сайта потребуется заново принять условия и пройти CAPTCHA."
                    }
                }
            } else if storageConfirmation == .clearFourChanDrafts {
                Button("Удалить черновики 4chan", role: .destructive) {
                    FourChanDraftStore.clearAll()
                    storageConfirmation = nil
                    info = "Черновики 4chan удалены. Черновики 2ch не затронуты."
                }
            } else if storageConfirmation == .clearFourChanBoardNames {
                Button("Сбросить имена досок", role: .destructive) {
                    FourChanBoardNameStore.clearAll()
                    storageConfirmation = nil
                    info = "Имена для досок 4chan сброшены. Общее имя по умолчанию не изменено."
                }
            }
            Button("Отмена", role: .cancel) {
                storageConfirmation = nil
            }
        } message: {
            if storageConfirmation == .resetReadMarks {
                Text("Будут сброшены все отметки прочтения. Скачанные треды и закладки не затрагиваются.")
            } else if storageConfirmation == .deleteAllDownloads {
                Text("Будут удалены локальные копии всех тредов и вложения, которые больше не используются другими архивами.")
            } else if storageConfirmation == .clearTwoChanDrafts {
                Text("Будут удалены только черновики Двача и сохранённые к ним вложения. Черновики 4chan, список своих постов, избранное и история не затрагиваются.")
            } else if storageConfirmation == .clearFourChanSession {
                Text("Будут удалены только cookies и локальные данные доменов 4chan.org и 4channel.org. Данные других сайтов не затрагиваются.")
            } else if storageConfirmation == .clearFourChanDrafts {
                Text("Будут удалены только черновики публикаций 4chan. Черновики 2ch, избранное, история и сессии сайтов не затрагиваются.")
            } else {
                Text("Будут сброшены только имена, запомненные отдельно для досок 4chan. Общее имя по умолчанию останется прежним.")
            }
        }
        .alert("Готово", isPresented: Binding(
            get: { info != nil },
            set: { if !$0 { info = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(info ?? "")
        }
        .task {
            if case .posting = category {
                let storedCount = await ComposeDraftStore.shared.count()
                let legacyCount = UserDefaults.standard.dictionaryRepresentation().keys
                    .filter { $0.hasPrefix("draft.") }.count
                twoChanDraftCount = storedCount + legacyCount
                twoChanDraftBytes = await ComposeDraftStore.shared.totalAttachmentBytes()
            }
        }
    }

    private func refreshFourChanSessionStatus() {
        guard !isCheckingFourChanSession else { return }
        isCheckingFourChanSession = true
        FourChanSessionStore.hasWebsiteData { hasData in
            fourChanHasWebsiteData = hasData
            isCheckingFourChanSession = false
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

private enum SettingsCategory: CaseIterable, Hashable {
    case catalog, media, reading, filters, privacy, security, storage, backup, about, posting

    var searchTerms: String {
        switch self {
        case .catalog: return "каталог каталоги доски треды сетка колонки"
        case .media: return "медиа медиатека картинки видео аудио файлы миниатюры"
        case .reading: return "чтение автообновление посты плотность прокрутка"
        case .filters: return "фильтры скрыть слова автор tripcode id страна"
        case .privacy: return "приватность паранойя история данные анимации тактильный отклик вибрация haptic"
        case .security: return "безопасность пароль passcode блокировка"
        case .storage: return "хранилище очистка кэш загрузки"
        case .backup: return "резервная копия экспорт импорт восстановление"
        case .about: return "о приложении помощь faq журнал ошибки лицензии"
        case .posting: return "постинг публикация черновики 2ch 4chan"
        }
    }

    var symbol: String {
        switch self {
        case .catalog: return "square.grid.2x2"
        case .media: return "play.rectangle"
        case .reading: return "text.alignleft"
        case .filters: return "line.3.horizontal.decrease.circle"
        case .privacy: return "hand.raised"
        case .security: return "lock.shield"
        case .storage: return "externaldrive"
        case .backup: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle"
        case .posting: return "paperplane"
        }
    }

    var title: String {
        switch self {
        case .catalog: return "Каталог"
        case .media: return "Медиа"
        case .reading: return "Чтение"
        case .filters: return "Фильтры"
        case .privacy: return "Приватность"
        case .security: return "Безопасность"
        case .storage: return "Хранилище"
        case .backup: return "Резервная копия"
        case .about: return "О приложении и помощь"
        case .posting: return "Постинг"
        }
    }
}

struct SettingsView: View {
    @Environment(\.readerAppearance) private var appearance
    @AppStorage("reselectTabReturnsToRoot") private var reselectTabReturnsToRoot = true
    @AppStorage("tabBarStyle") private var tabBarStyle = "custom"
    @AppStorage("autoHideTabBar") private var autoHideTabBar = true
    @AppStorage("hideTopBar") private var hideTopBar = true
    @State private var navigationPath = NavigationPath()
    @State private var settingsSearch = ""

    private var matchingCategories: [SettingsCategory] {
        let query = settingsSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SettingsCategory.allCases }
        return SettingsCategory.allCases.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.searchTerms.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                if settingsSearch.isEmpty {
                Section {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        Label("Темы и оформление", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .catalog)
                    } label: {
                        Label("Каталоги", systemImage: "square.grid.2x2")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .media)
                    } label: {
                        Label("Медиа и медиатека", systemImage: "play.rectangle")
                    }
                } header: {
                    Label("Интерфейс", systemImage: "paintbrush")
                }

                Section {
                    Picker("Нижняя панель", selection: $tabBarStyle) {
                        Text("Системная").tag("system")
                        Text("Пользовательская").tag("custom")
                    }
                    .pickerStyle(.segmented)
                    Toggle("Автоматически скрывать нижнюю панель", isOn: $autoHideTabBar)
                    Toggle("Автоматически скрывать верхнюю панель в тредах", isOn: $hideTopBar)
                    if tabBarStyle == "custom" {
                        Toggle("Повторное нажатие вкладки возвращает к началу", isOn: $reselectTabReturnsToRoot)
                    } else {
                        if #available(iOS 18.0, *) {
                            Text("На iOS 18 и новее повторное нажатие системной вкладки возвращает вложенную навигацию к корню штатными средствами системы.")
                                .font(.footnote)
                                .foregroundStyle(appearance.palette.secondaryText)
                        } else {
                            Toggle("Повторное нажатие вкладки возвращает к началу", isOn: $reselectTabReturnsToRoot)
                            Text("На iOS 16–17 это поведение обрабатывается через привязку SwiftUI; его можно отключить переключателем выше.")
                                .font(.footnote)
                                .foregroundStyle(appearance.palette.secondaryText)
                        }
                    }
                    NavigationLink {
                        TabOrderSettingsView()
                    } label: {
                        Label("Вкладки и внутренние разделы", systemImage: "square.grid.2x2")
                    }
                } header: {
                    Label("Навигация", systemImage: "square.grid.2x2")
                } footer: {
                    Text("Здесь включается автоскрытие верхней панели в тредах и нижней панели приложения. Для нижней панели настройка общая для системного и пользовательского вариантов. Системная панель iOS — рекомендуемый и более стабильный вариант.")
                }

                Section {
                    NavigationLink {
                        SettingsCategoryView(category: .reading)
                    } label: {
                        Label("Автообновление и отображение тредов", systemImage: "text.alignleft")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .filters)
                    } label: {
                        Label("Фильтры содержимого", systemImage: "line.3.horizontal.decrease.circle")
                    }
                } header: {
                    Label("Чтение", systemImage: "book")
                }

                if settingsSearch.isEmpty || "уведомления".localizedCaseInsensitiveContains(settingsSearch) {
                    Section {
                        NavigationLink {
                            ThreadNotificationsSettingsView()
                        } label: {
                            Label("Уведомления", systemImage: "bell.badge")
                        }
                    } header: {
                        Label("Уведомления", systemImage: "bell")
                    }
                }

                Section {
                    NavigationLink {
                        SettingsCategoryView(category: .privacy)
                    } label: {
                        Label("Приватность и поведение", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .security)
                    } label: {
                        Label("Защита приложения", systemImage: "lock.shield")
                    }
                } header: {
                    Label("Приватность и защита", systemImage: "lock")
                }

                Section {
                    NavigationLink {
                        DownloadsView()
                    } label: {
                        Label("Загрузки", systemImage: "arrow.down.circle")
                    }
                } header: {
                    Label("Загрузки", systemImage: "arrow.down.circle")
                } footer: {
                    Text("Текущие и недавние загрузки: треды для офлайна и файлы, сохраняемые в «Файлы». Здесь их можно приостановить или отменить.")
                }

                Section {
                    NavigationLink {
                        SettingsCategoryView(category: .storage)
                    } label: {
                        Label("Хранилище и очистка", systemImage: "externaldrive")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .backup)
                    } label: {
                        Label("Резервная копия", systemImage: "arrow.triangle.2.circlepath")
                    }
                } header: {
                    Label("Данные", systemImage: "externaldrive")
                }

                Section {
                    NavigationLink {
                        SettingsCategoryView(category: .posting)
                    } label: {
                        Label("Публикация постов", systemImage: "paperplane")
                    }
                    NavigationLink {
                        SettingsCategoryView(category: .about)
                    } label: {
                        Label("Справка и сведения", systemImage: "info.circle")
                    }
                } header: {
                    Label("Дополнительно", systemImage: "ellipsis.circle")
                }

                Section {
                    NavigationLink {
                        SupportDevelopmentView()
                    } label: {
                        Label("Поддержать разработку", systemImage: "heart")
                    }
                } header: {
                    Label("Поддержка проекта", systemImage: "heart")
                }
                } else {
                    if ["темы", "оформление", "шрифт", "цвет", "appearance"].contains(where: { settingsSearch.localizedCaseInsensitiveContains($0) }) {
                        Section("Оформление") {
                            NavigationLink {
                                AppearanceSettingsView()
                            } label: {
                                Label("Темы и оформление", systemImage: "paintpalette")
                            }
                        }
                    }
                    if ["нижняя панель", "вкладки", "навигация", "скрывать панель"].contains(where: { settingsSearch.localizedCaseInsensitiveContains($0) }) {
                        Section("Навигация") {
                            Picker("Нижняя панель", selection: $tabBarStyle) {
                                Text("Системная").tag("system")
                                Text("Пользовательская").tag("custom")
                            }
                            .pickerStyle(.segmented)
                            Toggle("Автоматически скрывать нижнюю панель", isOn: $autoHideTabBar)
                            NavigationLink {
                                TabOrderSettingsView()
                            } label: {
                                Label("Вкладки и внутренние разделы", systemImage: "square.grid.2x2")
                            }
                        }
                    }
                    Section("Разделы настроек") {
                        ForEach(matchingCategories, id: \.self) { category in
                            NavigationLink {
                                SettingsCategoryView(category: category)
                            } label: {
                                Label(category.title, systemImage: category.symbol)
                            }
                        }
                    }
                    if matchingCategories.isEmpty
                        && !["темы", "оформление", "шрифт", "цвет", "appearance", "нижняя панель", "вкладки", "навигация", "скрывать панель"].contains(where: { settingsSearch.localizedCaseInsensitiveContains($0) }) {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").font(.title2)
                            Text("Ничего не найдено")
                            Text("Попробуйте другое название настройки или раздела.")
                                .font(.footnote)
                                .foregroundStyle(appearance.palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }
            }
            .searchable(text: $settingsSearch, prompt: "Поиск по настройкам")
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listRowBackground(appearance.palette.surface)
            .tint(appearance.palette.accent)
            .background(appearance.palette.canvas)
            .navigationTitle("Настройки")
        .readerAutoHidesTabBar()
            .onReceive(NotificationCenter.default.publisher(for: .chan24TabReselected)) { notification in
                guard notification.object as? String == AppTab.settings.rawValue else { return }
                navigationPath = NavigationPath()
            }
        }
    }
}

private struct SupportDevelopmentView: View {
    @Environment(\.readerAppearance) private var appearance
    @Environment(\.openURL) private var openURL

    private let donationURL = URL(string: "https://boosty.to/24chan/donate")

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "heart.circle.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(appearance.palette.accent)

                    Text("Поддержать разработку 24chan")
                        .font(.title3.weight(.semibold))

                    Text("Спасибо, что пользуетесь 24chan! Если приложение вам нравится, вы можете добровольно помочь его развитию.")
                        .foregroundStyle(appearance.palette.secondaryText)

                    Text("Поддержка помогает уделять больше времени исправлению ошибок, развитию функций и поддержке проекта.")
                        .foregroundStyle(appearance.palette.secondaryText)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Button {
                    if let donationURL {
                        openURL(donationURL)
                    }
                } label: {
                    Label("Поддержать на Boosty", systemImage: "heart.fill")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .disabled(donationURL == nil)
            } footer: {
                Text("Откроется внешняя страница Boosty. Сумму и способ оплаты вы выбираете самостоятельно; поддержка добровольная и не предоставляет платных преимуществ в приложении.")
            }

            Section {
                Text("24chan не получает и не хранит платёжные данные. Оплата и обработка персональных данных выполняются Boosty по его правилам. Анонимность от платёжной платформы не гарантируется.")
                    .font(.footnote)
                    .foregroundStyle(appearance.palette.secondaryText)
            } header: {
                Text("Приватность и оплата")
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .background(appearance.palette.canvas)
        .navigationTitle("Поддержать проект")
        .navigationBarTitleDisplayMode(.inline)
        .readerAutoHidesTabBar()
    }
}

struct MediaLibrarySettingsView: View {
    @Environment(\.readerAppearance) private var appearance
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
        normalizeDefaultSection()
    }

    var body: some View {
        Form {
            Section {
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
            } header: {
                Label("Открытие медиатеки", systemImage: "arrow.up.arrow.down")
            }

            Section {
                Toggle("Сохранённые файлы", isOn: $showSavedSection)
                    .disabled(showSavedSection && !showDownloadedThreadsSection && !showCacheSection)
                Toggle("Скачанные треды", isOn: $showDownloadedThreadsSection)
                    .disabled(showDownloadedThreadsSection && !showSavedSection && !showCacheSection)
                Toggle("Кэш", isOn: $showCacheSection)
                    .disabled(showCacheSection && !showSavedSection && !showDownloadedThreadsSection)
            } header: {
                Label("Разделы медиатеки", systemImage: "square.grid.2x2")
            } footer: {
                Text("Можно скрыть ненужные разделы. Хотя бы один раздел должен оставаться доступным; скрытие не удаляет файлы.")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Размер карточек")
                        Spacer()
                        Text("\(Int(gridSize)) pt")
                            .foregroundStyle(appearance.palette.secondaryText)
                            .monospacedDigit()
                    }
                    Slider(value: $gridSize, in: 88...160, step: 8)
                    HStack {
                        Text("Компактно")
                        Spacer()
                        Text("Крупно")
                    }
                    .font(.caption)
                    .foregroundStyle(appearance.palette.secondaryText)
                }
                Toggle("Показывать имена файлов", isOn: $showFileNames)
                Toggle("Показывать доску и источник", isOn: $showSourceInfo)
            } header: {
                Label("Отображение", systemImage: "rectangle.grid.2x2")
            } footer: {
                Text("Настройки влияют только на карточки медиатеки и не меняют отображение вложений в тредах и галерее.")
            }

            Section {
                Button("Вернуть настройки медиатеки по умолчанию") {
                    showResetConfirmation = true
                }
            } footer: {
                Text("Сброс меняет только параметры медиатеки и не удаляет сохранённые файлы.")
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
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
            Button("Сбросить") { resetSettings() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут сброшены только параметры отображения и открытия медиатеки. Сохранённые файлы не затрагиваются.")
        }
    }
}

struct HiddenWordsView: View {
    @Environment(\.readerAppearance) private var appearance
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
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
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
    @Environment(\.readerAppearance) private var appearance
    @AppStorage("tabOrder") private var storedOrder = AppTab.defaultOrder
    @AppStorage("hiddenTabs") private var hiddenTabs = ""
    @AppStorage("disableHistory") private var disableHistory = false
    @State private var order = AppTab.allCases
    @State private var showResetConfirmation = false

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
                            .foregroundStyle(appearance.palette.secondaryText)
                        Text(tab.title)
                        Spacer()
                        if tab == .settings {
                            Text("Всегда доступна")
                                .font(.caption)
                                .foregroundStyle(appearance.palette.secondaryText)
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
                    Label("Внутренние разделы вкладок", systemImage: "square.grid.2x2")
                }
                Button {
                    showResetConfirmation = true
                } label: {
                    Label("Вернуть вкладки по умолчанию", systemImage: "arrow.counterclockwise")
                }
            } footer: {
                Text("Здесь настраиваются видимость и порядок вкладок, а также внутренние подразделы. Настройки всегда остаются доступны.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
        .navigationTitle("Навигация")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { restoreOrder() }
        .confirmationDialog(
            "Вернуть нижнюю панель по умолчанию?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Сбросить настройки вкладок") {
                storedOrder = AppTab.defaultOrder
                hiddenTabs = ""
                order = AppTab.allCases
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Все вкладки снова станут видимыми, а их порядок вернётся к исходному. Глобальное отключение истории останется без изменений.")
        }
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
    @Environment(\.readerAppearance) private var appearance
    @AppStorage("boardsShowRecent") private var boardsShowRecent = true
    @AppStorage("boardsShowPinned") private var boardsShowPinned = true
    @AppStorage("hideFavBoards") private var hideFavBoards = false
    @AppStorage("favoritesShowBoards") private var favoritesShowBoards = true
    @AppStorage("favoritesShowCatalog") private var favoritesShowCatalog = true
    @AppStorage("favoritesShowGroups") private var favoritesShowGroups = true
    @AppStorage("threadsShowBookmarks") private var threadsShowBookmarks = true
    @AppStorage("threadsShowDownloaded") private var threadsShowDownloaded = true
    @AppStorage("historyShowHistory") private var historyShowHistory = true
    @AppStorage("historyShowMyPosts") private var historyShowMyPosts = true
    @AppStorage("historyShowReplies") private var historyShowReplies = true
    @AppStorage("disableHistory") private var disableHistory = false
    @State private var showResetConfirmation = false

    private func resetSections() {
        boardsShowRecent = true
        boardsShowPinned = true
        hideFavBoards = false
        favoritesShowBoards = true
        favoritesShowCatalog = true
        favoritesShowGroups = true
        threadsShowBookmarks = true
        threadsShowDownloaded = true
        historyShowHistory = true
        historyShowMyPosts = true
        historyShowReplies = true
    }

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
                    .disabled(favoritesShowCatalog && !favoritesShowBoards && !favoritesShowGroups)
                Toggle("Группы досок", isOn: $favoritesShowGroups)
                    .disabled(favoritesShowGroups && !favoritesShowBoards && !favoritesShowCatalog)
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
                Button {
                    showResetConfirmation = true
                } label: {
                    Label("Вернуть внутренние разделы по умолчанию", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .readerAutoHidesTabBar()
        .navigationTitle("Внутренние разделы")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Вернуть внутренние разделы по умолчанию?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Сбросить разделы") { resetSections() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Все дополнительные подразделы снова станут видимыми. Сохранённые данные не изменятся.")
        }
    }
}
