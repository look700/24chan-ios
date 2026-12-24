import XCTest
@testable import Reader2ch

final class DownloadValidationTests: XCTestCase {
    func testRejectsZeroByteDownload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))
        XCTAssertFalse(API.isNonEmptyDownloadFile(at: url))
    }

    func testAcceptsNonEmptyDownload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data([0x52, 0x32, 0x43])))
        XCTAssertTrue(API.isNonEmptyDownloadFile(at: url))
    }

    func testRejectsMissingDownloadFile() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertFalse(API.isNonEmptyDownloadFile(at: url))
    }
}
