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

    func testLocalOnlyAndNetworkImageLoadsUseDifferentInFlightKeys() {
        let url = URL(string: "https://2ch.su/test/image.jpg")!
        XCTAssertNotEqual(
            ImageLoader.requestKey(for: url, maxPixelSize: 512, allowsNetwork: false),
            ImageLoader.requestKey(for: url, maxPixelSize: 512, allowsNetwork: true)
        )
        XCTAssertEqual(
            ImageLoader.requestKey(for: url, maxPixelSize: 500, allowsNetwork: false),
            ImageLoader.requestKey(for: url, maxPixelSize: 512, allowsNetwork: false)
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


private actor ImageLoadTestCounter {
    private var count = 0

    func increment() { count += 1 }
    func value() -> Int { count }
}

extension ImageCacheTests {
    func testConcurrentImageLoadsShareOneUnderlyingOperation() async {
        let coordinator = ImageLoadCoordinator()
        let counter = ImageLoadTestCounter()

        async let first = coordinator.load(key: "same-url|1024") {
            await counter.increment()
            try? await Task.sleep(nanoseconds: 80_000_000)
            return nil
        }
        async let second = coordinator.load(key: "same-url|1024") {
            await counter.increment()
            try? await Task.sleep(nanoseconds: 80_000_000)
            return nil
        }

        _ = await (first, second)
        let operations = await counter.value()
        XCTAssertEqual(operations, 1)
    }
}
