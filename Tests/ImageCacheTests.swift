import XCTest
@testable import Reader2ch

final class ImageCacheTests: XCTestCase {
    func testMemoryCostUsesDecodedPixelDimensions() {
        XCTAssertEqual(ImageCache.memoryCost(width: 100, height: 50), 20_000)
    }

    func testMemoryCostNeverReturnsZeroForInvalidDimensions() {
        XCTAssertEqual(ImageCache.memoryCost(width: 0, height: 100), 1)
        XCTAssertEqual(ImageCache.memoryCost(width: 100, height: -1), 1)
    }

    func testMemoryCostSaturatesInsteadOfOverflowing() {
        XCTAssertEqual(ImageCache.memoryCost(width: Int.max, height: 2), Int.max)
    }
}
