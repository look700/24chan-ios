import XCTest
@testable import Reader2ch

final class DiskCacheTests: XCTestCase {
    func testPruningIsDeferredUntilBatchThreshold() {
        XCTAssertFalse(DiskCache.shouldPrune(writeCount: 1))
        XCTAssertFalse(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval - 1))
    }

    func testPruningStartsAtConfiguredBatchThreshold() {
        XCTAssertTrue(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval))
        XCTAssertTrue(DiskCache.shouldPrune(writeCount: DiskCache.pruneInterval + 1))
    }
}
