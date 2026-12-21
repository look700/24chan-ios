import XCTest
import WebKit
@testable import Reader2ch

final class NetworkPolicyTests: XCTestCase {
    func testNormalizesSupportedHostInput() {
        XCTAssertEqual(API.normalizedHost("2ch.su"), "2ch.su")
        XCTAssertEqual(API.normalizedHost(" HTTPS://2CH.SU/ "), "2ch.su")
        XCTAssertEqual(API.normalizedHost("2ch.hk"), "2ch.hk")
    }

    func testRejectsHostWithPathPortOrCredentials() {
        XCTAssertNil(API.normalizedHost("2ch.su/thread"))
        XCTAssertNil(API.normalizedHost("2ch.su:8443"))
        XCTAssertNil(API.normalizedHost("https://user:pass@2ch.su"))
        XCTAssertNil(API.normalizedHost("https://2ch.su/path"))
        XCTAssertNil(API.normalizedHost(""))
    }

    func testURLBuilderRejectsInsecureAndCrossHostRelativeURLs() {
        XCTAssertNil(API.shared.url("http://example.com/image.jpg"))
        XCTAssertEqual(API.shared.url("//example.com/image.jpg")?.scheme, "https")
        XCTAssertNotNil(API.shared.url("/b/res/123.json"))
    }

    func testPrivacyModeUsesEphemeralWebKitWebsiteDataStore() {
        let privateConfig = WebMediaView.makeConfiguration(privacyMode: true)
        XCTAssertFalse(privateConfig.websiteDataStore.isPersistent)

        let normalConfig = WebMediaView.makeConfiguration(privacyMode: false)
        XCTAssertTrue(normalConfig.websiteDataStore.isPersistent)
    }

    func testCatalogAndThreadCacheKeysAreScopedToHost() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "host")
        defer {
            if let previous { defaults.set(previous, forKey: "host") }
            else { defaults.removeObject(forKey: "host") }
        }

        defaults.set("one.example", forKey: "host")
        let first = API.shared.cacheStorageKey(board: "b", resource: "catalog.json")
        defaults.set("two.example", forKey: "host")
        let second = API.shared.cacheStorageKey(board: "b", resource: "catalog.json")

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasPrefix("one.example/"))
        XCTAssertTrue(second.hasPrefix("two.example/"))

        let fourChanKey = API.shared.cacheStorageKey(board: "4:g", resource: "catalog.json")
        XCTAssertTrue(fourChanKey.hasPrefix(FourChan.apiHost + "/"))
    }

    func testPrivacyModeDisablesURLRequestCaching() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "paranoia")
        defer {
            if let previous { defaults.set(previous, forKey: "paranoia") }
            else { defaults.removeObject(forKey: "paranoia") }
        }

        let url = URL(string: "https://2ch.su/b/res/1.json")!
        defaults.set(true, forKey: "paranoia")
        let privateRequest = API.shared.request(url)
        XCTAssertEqual(privateRequest.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(privateRequest.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(privateRequest.value(forHTTPHeaderField: "Pragma"), "no-cache")

        defaults.set(false, forKey: "paranoia")
        let normalRequest = API.shared.request(url)
        XCTAssertEqual(normalRequest.cachePolicy, .useProtocolCachePolicy)
        XCTAssertNil(normalRequest.value(forHTTPHeaderField: "Cache-Control"))
    }

    func testRefererIsNotSentToUnrelatedHosts() {
        let original = UserDefaults.standard.string(forKey: "host")
        UserDefaults.standard.set("2ch.su", forKey: "host")
        defer {
            if let original { UserDefaults.standard.set(original, forKey: "host") }
            else { UserDefaults.standard.removeObject(forKey: "host") }
        }

        XCTAssertEqual(API.shared.referer(for: URL(string: "https://2ch.su/b/res/1.json")!), "https://2ch.su/")
        XCTAssertNil(API.shared.referer(for: URL(string: "https://example.com/image.jpg")!))
        XCTAssertEqual(API.shared.referer(for: URL(string: "https://i.4cdn.org/g/1.jpg")!), "https://boards.4chan.org/")
    }
}
