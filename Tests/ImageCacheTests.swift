import XCTest
@testable import Reader2ch

final class ImageCacheTests: XCTestCase {
    func testPixelBucketsKeepThumbnailAndFullSizeImagesSeparate() {
        XCTAssertEqual(ImageCache.pixelBucket(for: 512), 512)
        XCTAssertEqual(ImageCache.pixelBucket(for: 2048), 2048)
        XCTAssertEqual(ImageCache.pixelBucket(for: 4096), 4096)
        XCTAssertEqual(ImageCache.pixelBucket(for: 6000), 4096)
    }

    func testCacheKeysSeparateDifferentImageResolutions() {
        let url = URL(string: "https://2ch.su/test/image.jpg")!
        XCTAssertNotEqual(
            ImageCache.cacheKey(for: url, maxPixelSize: 512),
            ImageCache.cacheKey(for: url, maxPixelSize: 4096)
        )
        XCTAssertEqual(
            ImageCache.cacheKey(for: url, maxPixelSize: 500),
            ImageCache.cacheKey(for: url, maxPixelSize: 512)
        )
    }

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
