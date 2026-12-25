import SwiftUI
import UniformTypeIdentifiers

/// Резервная копия: настройки, избранное, история, скрытые слова и треды, отметки прочтения.
/// Хранится одним файлом .plist, который можно сохранить в «Файлы» и вернуть после переустановки.
enum Backup {
    private static let skipPrefixes = [
        "Apple", "NS", "AK", "com.apple", "INNext", "PK", "WebKit", "_", "MetricKit",
        "PayloadDecoded", "AddingEmojiKeybordHandled", "draft.", "fourChanDraft.", "postSubmissionUncertain.", "fourChanPostSubmissionUncertain."
    ]
    /// Эти ключи не переносим: сессию сайта и журнал.
    private static let skipKeys: Set<String> = [
        "passLoggedIn", "appLogEntries", "host", "composeDraftLibrary",
        // Резервная копия не содержит физические файлы архива, поэтому не должна
        // восстанавливать записи, которые выглядят как скачанные, но не открываются офлайн.
        "offlineArchiveEntries", "offlineDownloadRecovery"
    ]
    private static let maximumImportSize = 10 * 1024 * 1024
    private static let maximumValueCount = 10_000

    static func allowed(_ key: String) -> Bool {
        if skipKeys.contains(key) { return false }
        return !skipPrefixes.contains { key.hasPrefix($0) }
    }

    static func export() -> Data? {
        // Перед экспортом завершаем отложенные записи, чтобы архив включал
        // последние изменения избранного, истории и прогресса чтения.
        AppStore.flushPersistence()
        OpenThreadStore.flushPersistence()
        ReadStore.shared.flushAndWait()
        var values: [String: Any] = [:]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where allowed(k) {
            values[k] = v
        }
        let root: [String: Any] = [
            "app": "24chan",
            "format": 1,
            "date": Date(),
            "values": values
        ]
        return try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    /// Возвращает число восстановленных значений или nil, если файл не подходит.
    static func restore(_ data: Data) -> Int? {
        // Не разбираем чрезмерно большие файлы и принимаем только известную версию формата.
        guard data.count <= maximumImportSize,
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = obj as? [String: Any],
              ["24chan", "Reader2ch"].contains(root["app"] as? String ?? ""),
              (root["format"] as? Int) == 1,
              let values = root["values"] as? [String: Any],
              values.count <= maximumValueCount else { return nil }
        // Старые отложенные записи не должны перезаписать восстанавливаемые данные.
        AppStore.flushPersistence()
        OpenThreadStore.flushPersistence()
        ReadStore.shared.flushAndWait()
        var count = 0
        for (k, v) in values where allowed(k) {
            UserDefaults.standard.set(v, forKey: k)
            count += 1
        }
        AppStore.shared.reload()
        OpenThreadStore.shared.reload()
        ReadStore.shared.reload()
        MyPosts.reload()
        return count
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.propertyList, .data] }
    static var writableContentTypes: [UTType] { [.propertyList] }

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
