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

        let key = "privacy-test-\(UUID().uuidString)"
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

    func testOwnPostMarkersAreHiddenButPreservedInPrivacyMode() {
        let defaults = UserDefaults.standard
        let previousPrivacy = defaults.object(forKey: "paranoia")
        let previousPosts = defaults.stringArray(forKey: "myPosts")
        let board = "privacy-test-\(UUID().uuidString)"
        let postNumber = 123456

        defer {
            if let previousPrivacy { defaults.set(previousPrivacy, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            if let previousPosts { defaults.set(previousPosts, forKey: "myPosts") }
            else { defaults.removeObject(forKey: "myPosts") }
            MyPosts.reload()
        }

        defaults.set([ "\(board)/\(postNumber)" ], forKey: "myPosts")
        defaults.set(false, forKey: "paranoia")
        MyPosts.reload()
        XCTAssertTrue(MyPosts.contains(board: board, num: postNumber))

        defaults.set(true, forKey: "paranoia")
        XCTAssertFalse(MyPosts.contains(board: board, num: postNumber))
        XCTAssertEqual(defaults.stringArray(forKey: "myPosts"), [ "\(board)/\(postNumber)" ])

        defaults.set(false, forKey: "paranoia")
        XCTAssertTrue(MyPosts.contains(board: board, num: postNumber))
    }

    func testReadProgressFlushDoesNotWriteInPrivacyMode() {
        let defaults = UserDefaults.standard
        let previousPrivacy = defaults.object(forKey: "paranoia")
        let previousProgress = defaults.data(forKey: "readProgress")
        let board = "privacy-flush-test-\\(UUID().uuidString)"

        defer {
            if let previousPrivacy { defaults.set(previousPrivacy, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            if let previousProgress { defaults.set(previousProgress, forKey: "readProgress") }
            else { defaults.removeObject(forKey: "readProgress") }
            ReadStore.shared.reload()
        }

        defaults.set(false, forKey: "paranoia")
        ReadStore.shared.visit(board: board, num: 123)

        defaults.set(true, forKey: "paranoia")
        ReadStore.shared.flush()

        XCTAssertEqual(defaults.data(forKey: "readProgress"), previousProgress)
    }
}
