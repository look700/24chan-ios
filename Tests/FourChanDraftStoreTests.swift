import Foundation
import XCTest
@testable import Reader2ch

final class FourChanDraftStoreTests: XCTestCase {
    func testDraftRoundTripsAndClearRemovesOnlyItsEntry() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        defaults.set(false, forKey: "paranoia")
        defer {
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
        }
        let board = "test-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let thread = 987654321
        let draft = FourChanComposeDraft(text: "Текст ответа", name: "Anon", subject: "Тема")
        let unrelatedBoard = board + "other"
        let unrelated = FourChanComposeDraft(text: "Не трогать", name: "", subject: "")

        FourChanDraftStore.save(draft, board: board, thread: thread)
        FourChanDraftStore.save(unrelated, board: unrelatedBoard, thread: thread)
        XCTAssertEqual(FourChanDraftStore.load(board: board, thread: thread), draft)

        FourChanDraftStore.clear(board: board, thread: thread)
        XCTAssertNil(FourChanDraftStore.load(board: board, thread: thread))
        XCTAssertEqual(FourChanDraftStore.load(board: unrelatedBoard, thread: thread), unrelated)

        FourChanDraftStore.clear(board: unrelatedBoard, thread: thread)
    }

    func testPrivacyModeDoesNotRestoreOrRetainFourChanDrafts() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        let board = "privacy-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let thread = 987654322
        defer {
            FourChanDraftStore.clear(board: board, thread: thread)
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
        }

        defaults.set(false, forKey: "paranoia")
        FourChanDraftStore.save(
            FourChanComposeDraft(text: "Секретный текст", name: "", subject: ""),
            board: board,
            thread: thread
        )
        XCTAssertNotNil(FourChanDraftStore.load(board: board, thread: thread))

        defaults.set(true, forKey: "paranoia")
        XCTAssertNil(FourChanDraftStore.load(board: board, thread: thread))
        FourChanDraftStore.save(
            FourChanComposeDraft(text: "Не сохранять", name: "", subject: ""),
            board: board,
            thread: thread
        )

        defaults.set(false, forKey: "paranoia")
        XCTAssertNil(FourChanDraftStore.load(board: board, thread: thread))
    }
    func testSavingEmptyDraftClearsOnlyItsOwnKey() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        defaults.set(false, forKey: "paranoia")
        defer {
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
        }
        let board = "empty-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let thread = 987654323
        FourChanDraftStore.save(
            FourChanComposeDraft(text: "Старый текст", name: "", subject: ""),
            board: board,
            thread: thread
        )
        FourChanDraftStore.save(
            FourChanComposeDraft(text: "", name: "", subject: ""),
            board: board,
            thread: thread
        )
        XCTAssertNil(FourChanDraftStore.load(board: board, thread: thread))
    }

}
