import XCTest
@testable import Reader2ch

final class AttachmentLimitsTests: XCTestCase {
    func testAllowsAttachmentWithinCountAndSizeLimits() {
        XCTAssertNil(AttachmentLimits.rejectionReason(
            fileCount: 0,
            totalBytes: 0,
            incomingBytes: 1024
        ))
    }

    func testRejectsFifthAttachment() {
        XCTAssertEqual(
            AttachmentLimits.rejectionReason(fileCount: 4, totalBytes: 0, incomingBytes: 1),
            "Максимум файлов: 4"
        )
    }

    func testRejectsAttachmentThatWouldExceedAggregateLimit() {
        XCTAssertEqual(
            AttachmentLimits.rejectionReason(
                fileCount: 1,
                totalBytes: AttachmentLimits.maxBytes - 10,
                incomingBytes: 11
            ),
            "Общий размер вложений не должен превышать 40 МБ"
        )
    }

    func testAllowsAttachmentExactlyAtAggregateLimit() {
        XCTAssertNil(AttachmentLimits.rejectionReason(
            fileCount: 3,
            totalBytes: AttachmentLimits.maxBytes - 10,
            incomingBytes: 10
        ))
    }

    func testRejectsEmptyAttachment() {
        XCTAssertEqual(
            AttachmentLimits.rejectionReason(fileCount: 0, totalBytes: 0, incomingBytes: 0),
            "Файл пустой"
        )
    }
}
