import XCTest
@testable import Chan24

final class RefreshGenerationTests: XCTestCase {
    func testStartingNewRefreshInvalidatesOlderRequest() {
        var generation = LoadGeneration()

        let older = generation.begin()
        let newer = generation.begin()

        XCTAssertFalse(generation.isCurrent(older))
        XCTAssertTrue(generation.isCurrent(newer))
    }

    func testCurrentRefreshRemainsValidUntilAnotherStarts() {
        var generation = LoadGeneration()

        let request = generation.begin()

        XCTAssertTrue(generation.isCurrent(request))
    }
}
