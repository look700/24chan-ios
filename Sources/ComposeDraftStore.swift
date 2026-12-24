import Foundation

struct ComposeSavedAttachment: Codable, Hashable, Sendable {
    let id: UUID
    let name: String
    let mime: String
    let fileName: String
    let byteCount: Int
}

struct ComposeSavedDraft: Codable, Identifiable, Sendable {
    let id: String
    let board: String
    let thread: Int
    var name: String
    var text: String
    var subject: String
    var sage: Bool
    var opMark: Bool
    var updatedAt: Date
    var attachments: [ComposeSavedAttachment]

    var totalAttachmentBytes: Int {
        attachments.reduce(0) { total, attachment in
            let (sum, overflow) = total.addingReportingOverflow(max(0, attachment.byteCount))
            return overflow ? Int.max : sum
        }
    }

    var preview: String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { return String(value.prefix(100)) }
        if !subject.isEmpty { return subject }
        return attachments.isEmpty ? "Пустой черновик" : "Вложения: \(attachments.count)"
    }
}

enum ComposeDraftStoreError: LocalizedError {
    case tooManyDrafts
    case storageLimit
    case invalidDraft
    case fileWrite(String)

    var errorDescription: String? {
        switch self {
        case .tooManyDrafts:
            return "Сохранено слишком много черновиков. Удалите ненужные и попробуйте снова."
        case .storageLimit:
            return "Черновики заняли лимит хранилища (200 МБ). Удалите старые черновики или вложения."
        case .invalidDraft:
            return "Не удалось проверить данные черновика."
        case .fileWrite(let message):
            return "Не удалось сохранить вложение черновика: \(message)"
        }
    }
}

/// Индекс и бинарные вложения черновиков хранятся в отдельном каталоге Application Support.
actor ComposeDraftStore {
    static let shared = ComposeDraftStore()

    private let indexKey = "composeDraftLibrary"
    private let maximumDrafts = 50
    private let maximumStoredBytes = 200 * 1024 * 1024
    private let defaults: UserDefaults
    private let storageRoot: URL?

    init(defaults: UserDefaults = .standard, storageRoot: URL? = nil) {
        self.defaults = defaults
        self.storageRoot = storageRoot
    }

    private func indexURL() throws -> URL {
        try rootURL().appendingPathComponent("index.json", isDirectory: false)
    }

    private func readRecords() -> [ComposeSavedDraft] {
        guard let url = try? indexURL() else { return [] }
        if let data = try? Data(contentsOf: url) {
            return (try? JSONDecoder().decode([ComposeSavedDraft].self, from: data)) ?? []
        }

        // Миграция с ранней версии, где индекс хранился в UserDefaults.
        // После переноса и индекс, и вложения находятся внутри исключённого
        // из системных резервных копий каталога.
        if let legacyData = defaults.data(forKey: indexKey),
           let records = try? JSONDecoder().decode([ComposeSavedDraft].self, from: legacyData) {
            do {
                try writeRecords(records)
                defaults.removeObject(forKey: indexKey)
            } catch {
                // Старый индекс оставляем на месте, пока перенос не завершился.
            }
            return records
        }
        return []
    }

    private func writeRecords(_ records: [ComposeSavedDraft]) throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: indexURL(), options: .atomic)
    }

    private func rootURL() throws -> URL {
        var root: URL
        if let storageRoot {
            root = storageRoot
        } else {
            guard let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first else {
                throw ComposeDraftStoreError.fileWrite("Не найден каталог приложения")
            }
            root = base.appendingPathComponent("Reader2chDrafts", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
        // Черновики исключены из iCloud/iTunes backup: индекс и вложения
        // одинаково чувствительны и не должны расходиться по политикам хранения.
        do {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try root.setResourceValues(resourceValues)
        } catch {
            throw ComposeDraftStoreError.fileWrite(
                "Не удалось исключить черновики из резервного копирования: \(error.localizedDescription)"
            )
        }
        return root
    }

    private func folderURL(for id: String) throws -> URL {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw ComposeDraftStoreError.invalidDraft
        }
        return try rootURL().appendingPathComponent(id, isDirectory: true)
    }

    private func isSafeFileName(_ name: String) -> Bool {
        name == URL(fileURLWithPath: name).lastPathComponent
            && name.hasSuffix(".bin")
    }

    func records(board: String, thread: Int) -> [ComposeSavedDraft] {
        let records = readRecords()
        cleanupOrphanedFolders(keeping: records)
        return records
            .filter { $0.board == board && $0.thread == thread }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func count() -> Int {
        let records = readRecords()
        cleanupOrphanedFolders(keeping: records)
        return records.count
    }

    func totalAttachmentBytes() -> Int {
        let records = readRecords()
        cleanupOrphanedFolders(keeping: records)
        return records.reduce(0) { total, record in
            let (sum, overflow) = total.addingReportingOverflow(record.totalAttachmentBytes)
            return overflow ? Int.max : sum
        }
    }

    /// Удаляет каталоги, оставшиеся после аварийного завершения приложения
    /// между удалением записи из индекса и удалением файлов. Повреждённый
    /// индекс не трактуем как пустой: в этом случае ничего не удаляем.
    private func cleanupOrphanedFolders(keeping records: [ComposeSavedDraft]) {
        guard let root = try? rootURL() else { return }
        let index = root.appendingPathComponent("index.json")
        if FileManager.default.fileExists(atPath: index.path) {
            guard let data = try? Data(contentsOf: index),
                  (try? JSONDecoder().decode([ComposeSavedDraft].self, from: data)) != nil else {
                return
            }
        } else if let legacyData = defaults.data(forKey: indexKey),
                  (try? JSONDecoder().decode([ComposeSavedDraft].self, from: legacyData)) != nil {
            // Не удаляем файлы, пока старый индекс не удалось перенести.
            return
        }
        guard let folders = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey]
              ) else { return }
        let retainedIDs = Set(records.map(\.id))
        for folder in folders {
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey]),
                  values.isDirectory == true,
                  !retainedIDs.contains(folder.lastPathComponent) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func create(board: String, thread: Int, name: String) throws -> ComposeSavedDraft {
        try save(
            board: board,
            thread: thread,
            id: nil,
            name: name,
            content: ComposeDraft(text: "", subject: "", sage: false, opMark: false),
            attachments: []
        )
    }

    @discardableResult
    func save(
        board: String,
        thread: Int,
        id: String?,
        name: String,
        content: ComposeDraft,
        attachments: [Attachment]
    ) throws -> ComposeSavedDraft {
        var records = readRecords()
        cleanupOrphanedFolders(keeping: records)
        let identifier = id ?? UUID().uuidString
        let existing = records.first(where: { $0.id == identifier })
        if let existing, (existing.board != board || existing.thread != thread) {
            throw ComposeDraftStoreError.invalidDraft
        }
        if existing == nil && records.count >= maximumDrafts {
            throw ComposeDraftStoreError.tooManyDrafts
        }
        guard attachments.count <= AttachmentLimits.maxFiles,
              attachments.reduce(0, { $0 + $1.data.count }) <= AttachmentLimits.maxBytes else {
            throw ComposeDraftStoreError.storageLimit
        }

        let otherBytes = records
            .filter { $0.id != identifier }
            .reduce(0) { total, record in
                let (sum, overflow) = total.addingReportingOverflow(record.totalAttachmentBytes)
                return overflow ? Int.max : sum
            }
        let newBytes = attachments.reduce(0) { $0 + $1.data.count }
        guard newBytes <= maximumStoredBytes,
              otherBytes <= maximumStoredBytes - newBytes else {
            throw ComposeDraftStoreError.storageLimit
        }

        let folder = try folderURL(for: identifier)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
        let oldByID = Dictionary(
            (existing?.attachments ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var descriptors: [ComposeSavedAttachment] = []
        var newlyWritten: [URL] = []

        do {
            for attachment in attachments {
                let old = oldByID[attachment.id]
                let oldURL = old.flatMap { isSafeFileName($0.fileName) ? folder.appendingPathComponent($0.fileName) : nil }
                let canReuse = old?.byteCount == attachment.data.count
                    && oldURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
                let fileName: String
                if canReuse, let old {
                    fileName = old.fileName
                } else {
                    fileName = attachment.id.uuidString + "-" + UUID().uuidString + ".bin"
                    let fileURL = folder.appendingPathComponent(fileName)
                    try attachment.data.write(to: fileURL, options: .atomic)
                    newlyWritten.append(fileURL)
                }
                descriptors.append(
                    ComposeSavedAttachment(
                        id: attachment.id,
                        name: attachment.name,
                        mime: attachment.mime,
                        fileName: fileName,
                        byteCount: attachment.data.count
                    )
                )
            }

            let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            let record = ComposeSavedDraft(
                id: identifier,
                board: board,
                thread: thread,
                name: cleanName.isEmpty ? "Черновик" : cleanName,
                text: content.text,
                subject: content.subject,
                sage: content.sage,
                opMark: content.opMark,
                updatedAt: Date(),
                attachments: descriptors
            )
            records.removeAll { $0.id == identifier }
            records.append(record)
            records.sort { $0.updatedAt > $1.updatedAt }
            try writeRecords(records)

            let retainedFiles = Set(descriptors.map(\.fileName))
            // Убираем также файлы-сироты, оставшиеся после аварийного завершения
            // приложения между записью файла и обновлением индекса.
            if let storedFiles = try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil
            ) {
                for fileURL in storedFiles
                where fileURL.pathExtension == "bin"
                    && !retainedFiles.contains(fileURL.lastPathComponent)
                    && isSafeFileName(fileURL.lastPathComponent) {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
            return record
        } catch {
            for url in newlyWritten {
                try? FileManager.default.removeItem(at: url)
            }
            if existing == nil {
                try? FileManager.default.removeItem(at: folder)
            }
            if let error = error as? ComposeDraftStoreError { throw error }
            throw ComposeDraftStoreError.fileWrite(error.localizedDescription)
        }
    }

    func loadAttachments(for record: ComposeSavedDraft) -> (files: [Attachment], missing: Int) {
        guard record.attachments.count <= AttachmentLimits.maxFiles,
              record.totalAttachmentBytes <= AttachmentLimits.maxBytes,
              let folder = try? folderURL(for: record.id) else {
            return ([], record.attachments.count)
        }
        var files: [Attachment] = []
        var missing = 0
        for item in record.attachments {
            guard isSafeFileName(item.fileName), item.byteCount >= 0 else {
                missing += 1
                continue
            }
            let url = folder.appendingPathComponent(item.fileName)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let storedSize = attributes[.size] as? NSNumber,
                  storedSize.intValue == item.byteCount,
                  let data = try? Data(contentsOf: url),
                  data.count == item.byteCount else {
                missing += 1
                continue
            }
            files.append(Attachment(id: item.id, name: item.name, mime: item.mime, data: data))
        }
        return (files, missing)
    }

    func rename(id: String, name: String) throws {
        var records = readRecords()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        records[index].name = cleanName.isEmpty ? "Черновик" : cleanName
        records[index].updatedAt = Date()
        try writeRecords(records)
    }

    func delete(id: String) throws {
        var records = readRecords()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records.remove(at: index)
        try writeRecords(records)
        if let folder = try? folderURL(for: id) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func clearAll() throws {
        let root = try rootURL()
        try FileManager.default.removeItem(at: root)
        defaults.removeObject(forKey: indexKey)
    }
}
