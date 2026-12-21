import XCTest
@testable import Reader2ch

final class PrivacyModeTests: XCTestCase {
    func testDiskCacheIsNotReadInPrivacyMode() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        defer {
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
        }

        let key = "privacy-test-\\(UUID().uuidString)"
        defaults.set(false, forKey: "paranoia")
        DiskCache.write("privacy-tests", key: key, data: Data("private".utf8))
        XCTAssertEqual(DiskCache.read("privacy-tests", key: key), Data("private".utf8))

        defaults.set(true, forKey: "paranoia")
        XCTAssertNil(DiskCache.read("privacy-tests", key: key))
    }

    func testPlaybackPositionIsNotRestoredInPrivacyMode() throws {
        let defaults = UserDefaults.standard
        let previousPrivacy = defaults.object(forKey: "paranoia")
        let previousPositions = defaults.data(forKey: "playbackPositions")
        defer {
            if let previousPrivacy { defaults.set(previousPrivacy, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            if let previousPositions { defaults.set(previousPositions, forKey: "playbackPositions") }
            else { defaults.removeObject(forKey: "playbackPositions") }
        }

        let url = URL(string: "https://example.com/privacy-test.mp4")!
        let encoded = try JSONEncoder().encode([url.absoluteString: [42.0, 1_800_000_000.0]])
        defaults.set(encoded, forKey: "playbackPositions")

        defaults.set(false, forKey: "paranoia")
        XCTAssertEqual(PlaybackMemory.position(for: url), 42.0)

        defaults.set(true, forKey: "paranoia")
        XCTAssertNil(PlaybackMemory.position(for: url))
    }
}
