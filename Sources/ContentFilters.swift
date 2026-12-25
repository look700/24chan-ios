import SwiftUI
import Foundation

enum ContentFilterField: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case postText
    case author
    case threadText
    case mediaName
    case mediaType

    var id: String { rawValue }

    var title: String {
        switch self {
        case .postText: return "Текст поста"
        case .author: return "Автор: имя / tripcode / ID / страна"
        case .threadText: return "Заголовок и текст треда"
        case .mediaName: return "Имя файла / путь вложения"
        case .mediaType: return "Тип вложения"
        }
    }

    var explanation: String {
        switch self {
        case .postText: return "Скрывает отдельные посты с совпадением."
        case .author: return "Ищет совпадения в имени, tripcode, ID автора, стране и флаге доски."
        case .threadText: return "Скрывает тред целиком в каталоге."
        case .mediaName: return "Скрывает посты с вложениями, в имени или пути которых есть совпадение."
        case .mediaType: return "Скрывает посты с выбранным типом вложения: изображение, GIF, видео, аудио или прочее."
        }
    }
}

struct ContentFilterRule: Codable, Hashable, Identifiable, Sendable {
    private static let regexCache = NSCache<NSString, NSRegularExpression>()

    var id: UUID = UUID()
    var pattern: String
    var field: ContentFilterField
    var board: String = ""
    var usesRegex = false
    var isEnabled = true

    func applies(to boardID: String) -> Bool {
        let scope = board.trimmingCharacters(in: .whitespacesAndNewlines)
        return scope.isEmpty || scope.caseInsensitiveCompare(boardID) == .orderedSame
    }

    func matches(_ value: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        if usesRegex {
            guard value.utf16.count <= 20_000,
                  let regex = Self.compiledRegex(for: pattern) else { return false }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return regex.firstMatch(in: value, range: range) != nil
        }
        return value.localizedCaseInsensitiveContains(pattern)
    }

    static func isValidRegex(_ pattern: String) -> Bool {
        compiledRegex(for: pattern) != nil
    }

    private static func compiledRegex(for pattern: String) -> NSRegularExpression? {
        guard !pattern.isEmpty, pattern.utf16.count <= 128 else { return nil }
        let key = pattern as NSString
        if let cached = regexCache.object(forKey: key) { return cached }

        // Avoid common catastrophic-backtracking forms such as (a+)+ or (a|aa)*.
        let riskyForms = [
            #"\([^)]*[+*][^)]*\)[+*{]"#,
            #"\([^)]*\|[^)]*\)[+*{]"#
        ]
        for form in riskyForms {
            if let detector = try? NSRegularExpression(pattern: form),
               detector.firstMatch(in: pattern, range: NSRange(pattern.startIndex..<pattern.endIndex, in: pattern)) != nil {
                return nil
            }
        }

        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        regexCache.setObject(regex, forKey: key)
        return regex
    }
}

/// Подготовленный набор правил для массовой фильтрации каталога или длинного треда.
/// Области действия и отключённые правила вычисляются один раз на проход.
struct ContentFilterEvaluator: Sendable {
    private let hiddenWords: [String]
    private let hiddenThreadIDs: Set<String>
    private let exceptions: Set<String>
    private let threadRules: [ContentFilterRule]
    private let postTextRules: [ContentFilterRule]
    private let authorRules: [ContentFilterRule]
    private let mediaNameRules: [ContentFilterRule]
    private let mediaTypeRules: [ContentFilterRule]
    private let board: String

    init(
        board: String,
        hiddenWords: [String],
        hiddenThreads: Set<String>,
        exceptions: Set<String>,
        rules: [ContentFilterRule]
    ) {
        self.board = board
        self.hiddenWords = hiddenWords.filter { !$0.isEmpty }
        self.hiddenThreadIDs = hiddenThreads
        self.exceptions = exceptions
        let applicable = rules.filter { $0.isEnabled && $0.applies(to: board) && !$0.pattern.isEmpty }
        threadRules = applicable.filter { $0.field == .threadText }
        postTextRules = applicable.filter { $0.field == .postText }
        authorRules = applicable.filter { $0.field == .author }
        mediaNameRules = applicable.filter { $0.field == .mediaName }
        mediaTypeRules = applicable.filter { $0.field == .mediaType }
    }

    func isHidden(_ thread: CatalogThread) -> Bool {
        if hiddenThreadIDs.contains("\(board)/\(thread.num)") { return true }
        for word in hiddenWords where
            thread.subject.localizedCaseInsensitiveContains(word)
                || thread.plain.localizedCaseInsensitiveContains(word) {
            return true
        }
        guard !threadRules.isEmpty else { return false }
        let text = thread.subject + "\n" + thread.plain
        return threadRules.contains { $0.matches(text) }
    }

    func isHidden(_ post: Post) -> Bool {
        guard !exceptions.contains("\(board)/\(post.num)") else { return false }

        if !postTextRules.isEmpty {
            let text = post.subject + "\n" + post.plain
            if postTextRules.contains(where: { $0.matches(text) }) { return true }
        }
        let authorValues = [
            post.name, post.trip ?? "", post.posterID ?? "",
            post.countryCode ?? "", post.countryName ?? "",
            post.boardFlagCode ?? "", post.boardFlagName ?? "",
            post.capcode ?? ""
        ].filter { !$0.isEmpty }
        if authorRules.contains(where: { rule in authorValues.contains(where: rule.matches) }) { return true }

        if !mediaNameRules.isEmpty, !post.files.isEmpty {
            for file in post.files {
                let value = file.name + "\n" + file.path
                if mediaNameRules.contains(where: { $0.matches(value) }) { return true }
            }
        }
        if !mediaTypeRules.isEmpty, !post.files.isEmpty {
            for file in post.files {
                let value: String
                switch file.kind {
                case .image: value = "изображение"
                case .gif: value = "gif"
                case .video: value = "видео"
                case .audio: value = "аудио"
                case .vlc: value = ["ogg", "opus", "flac"].contains(file.ext) ? "аудио" : "видео"
                case .other: value = "прочее"
                }
                if mediaTypeRules.contains(where: { $0.matches(value) }) { return true }
            }
        }
        return false
    }
}

struct ContentFiltersView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var store = AppStore.shared
    @State private var pattern = ""
    @State private var field = ContentFilterField.postText
    @State private var board = ""
    @State private var usesRegex = false
    @State private var validationMessage: String?

    var body: some View {
        List {
            Section {
                TextField("Слово или выражение", text: $pattern)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Picker("Где искать", selection: $field) {
                    ForEach(ContentFilterField.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }

                TextField("Доска (пусто — все)", text: $board)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Toggle("Регулярное выражение", isOn: $usesRegex)

                Text(field.explanation)
                    .font(.footnote)
                    .foregroundStyle(appearance.palette.secondaryText)

                if let validationMessage {
                    Text(validationMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    addRule()
                } label: {
                    Label("Добавить правило", systemImage: "plus.circle.fill")
                }
                .disabled(pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Новое правило")
            } footer: {
                Text("Для доски указывайте ID без слэшей: например, b. Для 4chan используйте формат 4:g. Регулярные выражения используют синтаксис ICU.")
            }

            Section {
                if store.filterRules.isEmpty {
                    Text("Пока правил нет.")
                        .foregroundStyle(appearance.palette.secondaryText)
                } else {
                    ForEach($store.filterRules) { $rule in
                        VStack(alignment: .leading, spacing: 7) {
                            Toggle(isOn: $rule.isEnabled) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.pattern)
                                        .font(.body.monospaced())
                                        .lineLimit(3)
                                    HStack(spacing: 6) {
                                        Text(rule.field.title)
                                        if rule.usesRegex { Text("· regex") }
                                        if !rule.board.isEmpty { Text("· /\(rule.board)/") }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(appearance.palette.secondaryText)
                                }
                            }
                            .tint(appearance.palette.accent)
                        }
                        .padding(.vertical, 3)
                    }
                    .onDelete { store.filterRules.remove(atOffsets: $0) }
                }
            } header: {
                Text("Активные правила · \(store.filterRules.filter(\.isEnabled).count)")
            } footer: {
                Text("Отключённые правила сохраняются. Смахните правило влево, чтобы удалить его.")
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .navigationTitle("Правила фильтрации")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addRule() {
        let value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if usesRegex && !ContentFilterRule.isValidRegex(value) {
            validationMessage = "Некорректное регулярное выражение. Проверьте скобки и специальные символы."
            return
        }

        let scope = board.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        store.filterRules.append(
            ContentFilterRule(
                pattern: value,
                field: field,
                board: scope,
                usesRegex: usesRegex,
                isEnabled: true
            )
        )
        pattern = ""
        validationMessage = nil
    }
}
