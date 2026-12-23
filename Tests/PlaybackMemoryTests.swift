import XCTest
@testable import Reader2ch

final class PlaybackMemoryTests: XCTestCase {
    func testOnlyUsefulLongVideoPositionsArePersisted() {
        let defaults = UserDefaults.standard
        let previousPrivacy = defaults.object(forKey: "paranoia")
        let previousPositions = defaults.data(forKey: "playbackPositions")
        let url = URL(string: "https://example.com/playback-test-\(UUID().uuidString).mp4")!

        defer {
            if let previousPrivacy { defaults.set(previousPrivacy, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            if let previousPositions { defaults.set(previousPositions, forKey: "playbackPositions") }
            else { defaults.removeObject(forKey: "playbackPositions") }
        }

        defaults.set(false, forKey: "paranoia")
        PlaybackMemory.save(seconds: 42, duration: 180, for: url)
        XCTAssertEqual(PlaybackMemory.position(for: url), 42)

        PlaybackMemory.save(seconds: 4, duration: 180, for: url)
        XCTAssertNil(PlaybackMemory.position(for: url))

        PlaybackMemory.save(seconds: 42, duration: 180, for: url)
        PlaybackMemory.save(seconds: 176, duration: 180, for: url)
        XCTAssertNil(PlaybackMemory.position(for: url))

        let shortURL = URL(string: "https://example.com/short-playback-test-\(UUID().uuidString).mp4")!
        PlaybackMemory.save(seconds: 30, duration: 59, for: shortURL)
        XCTAssertNil(PlaybackMemory.position(for: shortURL))
    }

    func testPlaybackPositionIsNotSavedInPrivacyMode() {
        let defaults = UserDefaults.standard
        let previousPrivacy = defaults.object(forKey: "paranoia")
        let previousPositions = defaults.data(forKey: "playbackPositions")
        let url = URL(string: "https://example.com/private-playback-test-\(UUID().uuidString).mp4")!

        defer {
            if let previousPrivacy { defaults.set(previousPrivacy, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
            if let previousPositions { defaults.set(previousPositions, forKey: "playbackPositions") }
            else { defaults.removeObject(forKey: "playbackPositions") }
        }

        defaults.set(true, forKey: "paranoia")
        let positionsBeforeSave = defaults.data(forKey: "playbackPositions")
        PlaybackMemory.save(seconds: 42, duration: 180, for: url)
        XCTAssertEqual(defaults.data(forKey: "playbackPositions"), positionsBeforeSave)
        XCTAssertNil(PlaybackMemory.position(for: url))
    }
}
