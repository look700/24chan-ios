import Foundation
import XCTest
@testable import Reader2ch

final class ComposeDraftStoreTests: XCTestCase {
    private func makeStore() throws -> (ComposeDraftStore, UserDefaults, URL, String) {
        let suite = "ComposeDraftStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposeDraftStoreTests-\(UUID().uuidString)", isDirectory: true)
        return (ComposeDraftStore(defaults: defaults, storageRoot: root), defaults, root, suite)
    }

    func testDraftAndAttachmentRoundTripAndBackupExclusion() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let attachment = Attachment(
            name: "private.jpg",
            mime: "image/jpeg",
            data: Data([1, 2, 3, 4, 5])
        )
        let draft = try await store.save(
            board: "b",
            thread: 123,
            id: nil,
            name: "Проверка",
            content: ComposeDraft(text: "Текст", subject: "Тема", sage: true, opMark: false),
            attachments: [attachment]
        )

        let restored = await store.records(board: "b", thread: 123)
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.text, "Текст")
        XCTAssertEqual(restored.first?.subject, "Тема")
        XCTAssertEqual(restored.first?.sage, true)

        let files = await store.loadAttachments(for: draft)
        XCTAssertEqual(files.missing, 0)
        XCTAssertEqual(files.files.count, 1)
        XCTAssertEqual(files.files.first?.data, attachment.data)
        XCTAssertEqual(files.files.first?.name, attachment.name)

        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("index.json").path))
        XCTAssertNil(defaults.data(forKey: "composeDraftLibrary"))
    }

    func testDraftIDsCannotBeMovedBetweenThreads() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let draft = try await store.create(board: "b", thread: 10, name: "Первый")
        do {
            _ = try await store.save(
                board: "b",
                thread: 11,
                id: draft.id,
                name: "Подмена",
                content: ComposeDraft(text: "Текст", subject: "", sage: false, opMark: false),
                attachments: []
            )
            XCTFail("Ожидалась ошибка при переносе черновика в другой тред")
        } catch ComposeDraftStoreError.invalidDraft {
            // Expected.
        }
    }

    func testDeleteAndClearAllRemoveOnlyDraftStorage() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set("keep-me", forKey: "unrelated-setting")
        let first = try await store.create(board: "b", thread: 10, name: "Первый")
        _ = try await store.create(board: "b", thread: 10, name: "Второй")
        try await store.delete(id: first.id)
        var count = await store.count()
        XCTAssertEqual(count, 1)

        try await store.clearAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(defaults.string(forKey: "unrelated-setting"), "keep-me")
        count = await store.count()
        XCTAssertEqual(count, 0)
    }

    func testTotalAttachmentBytesSaturatesForCorruptedIndexValues() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let records = (0..<2).map { index in
            ComposeSavedDraft(
                id: UUID().uuidString,
                board: "b",
                thread: index + 1,
                name: "Черновик",
                text: "",
                subject: "",
                sage: false,
                opMark: false,
                updatedAt: Date(),
                attachments: [
                    ComposeSavedAttachment(
                        id: UUID(),
                        name: "large.jpg",
                        mime: "image/jpeg",
                        fileName: "\(index).bin",
                        byteCount: Int.max
                    )
                ]
            )
        }
        let data = try JSONEncoder().encode(records)
        try data.write(to: root.appendingPathComponent("index.json"), options: .atomic)

        let total = await store.totalAttachmentBytes()
        XCTAssertEqual(total, Int.max)
    }

    func testOrphanedDraftFoldersAreCleanedWithoutTouchingIndexedDrafts() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let orphan = root.appendingPathComponent("orphan-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: orphan.appendingPathComponent("orphan.bin"))

        let count = await store.count()
        XCTAssertEqual(count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testMigratesLegacyDefaultsIndexIntoExcludedDirectory() async throws {
        let (store, defaults, root, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let legacy = ComposeSavedDraft(
            id: UUID().uuidString,
            board: "b",
            thread: 777,
            name: "Старый черновик",
            text: "Сохранённый текст",
            subject: "",
            sage: false,
            opMark: false,
            updatedAt: Date(),
            attachments: []
        )
        defaults.set(try JSONEncoder().encode([legacy]), forKey: "composeDraftLibrary")

        let records = await store.records(board: "b", thread: 777)
        XCTAssertEqual(records.first?.text, "Сохранённый текст")
        XCTAssertNil(defaults.data(forKey: "composeDraftLibrary"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("index.json").path))
    }

}
