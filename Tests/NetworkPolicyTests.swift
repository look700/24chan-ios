import XCTest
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
