import XCTest
import WebKit
@testable import Reader2ch

final class NetworkPolicyTests: XCTestCase {
    func testOnlySupportedHostIsUsedRegardlessOfLegacyPreference() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "host")
        defer {
            if let previous { defaults.set(previous, forKey: "host") }
            else { defaults.removeObject(forKey: "host") }
        }

        defaults.set("2ch.hk", forKey: "host")
        XCTAssertEqual(API.shared.host, "2ch.su")
        XCTAssertEqual(API.shared.baseURL.absoluteString, "https://2ch.su")

        defaults.set("another.example", forKey: "host")
        XCTAssertEqual(API.shared.host, "2ch.su")
    }

    func testGETRetryPolicyRetriesOnlyTransientFailures() {
        XCTAssertTrue(API.shouldRetry(APIError.http(408)))
        XCTAssertTrue(API.shouldRetry(APIError.http(429)))
        XCTAssertTrue(API.shouldRetry(APIError.http(503)))
        XCTAssertTrue(API.shouldRetry(URLError(.timedOut)))
        XCTAssertTrue(API.shouldRetry(URLError(.networkConnectionLost)))
        XCTAssertTrue(API.shouldRetry(URLError(.notConnectedToInternet)))

        XCTAssertFalse(API.shouldRetry(APIError.http(404)))
        XCTAssertFalse(API.shouldRetry(APIError.badURL))
        XCTAssertFalse(API.shouldRetry(URLError(.cancelled)))
        XCTAssertFalse(API.shouldRetry(URLError(.badURL)))
        XCTAssertTrue(API.shouldRetry(APIError.empty))
        XCTAssertFalse(API.shouldRetry(APIError.invalidResponse))
    }

    func testRetryAfterAcceptsSecondsAndHTTPDate() {
        XCTAssertEqual(API.retryAfterInterval("3") ?? -1, 3, accuracy: 0.001)
        XCTAssertEqual(API.retryAfterInterval("0") ?? -1, 0, accuracy: 0.001)
        XCTAssertNil(API.retryAfterInterval("not-a-date"))
        XCTAssertNil(API.retryAfterInterval("-2"))
        XCTAssertNotNil(API.retryAfterInterval("Wed, 21 Oct 2037 07:28:00 GMT"))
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

    func testCacheKeysUseFixed2chHostAndSeparate4chan() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "host")
        defer {
            if let previous { defaults.set(previous, forKey: "host") }
            else { defaults.removeObject(forKey: "host") }
        }

        defaults.set("2ch.hk", forKey: "host")
        let legacyHostKey = API.shared.cacheStorageKey(board: "b", resource: "catalog.json")
        defaults.set("another.example", forKey: "host")
        let otherLegacyHostKey = API.shared.cacheStorageKey(board: "b", resource: "catalog.json")

        XCTAssertEqual(legacyHostKey, otherLegacyHostKey)
        XCTAssertTrue(legacyHostKey.hasPrefix("2ch.su/b/"))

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

    func testPostingNetworkErrorsAreActionable() {
        XCTAssertTrue(PostingAPI.networkErrorMessage(for: .notConnectedToInternet).contains("Нет подключения"))
        XCTAssertTrue(PostingAPI.networkErrorMessage(for: .timedOut).contains("ожидания"))
        XCTAssertTrue(PostingAPI.networkErrorMessage(for: .cannotFindHost).contains("2ch.su"))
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


final class IncrementalThreadMergeTests: XCTestCase {
    func testDeltaPostsMergeByNumberAndReplaceBoundaryPost() throws {
        let existing = Data(#"{"threads":[{"posts":[{"num":10,"comment":"first"},{"num":11,"comment":"old boundary"}]}]}"#.utf8)
        let delta = Data(#"{"result":1,"posts":[{"num":11,"comment":"updated boundary"},{"num":12,"comment":"new reply"}]}"#.utf8)
        let merged = try API.mergeThreadJSON(existing: existing, delta: delta)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let threads = try XCTUnwrap(root["threads"] as? [[String: Any]])
        let posts = try XCTUnwrap(threads.first?["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.compactMap { $0["num"] as? Int }, [10, 11, 12])
        XCTAssertEqual(posts[1]["comment"] as? String, "updated boundary")
    }

    func testEmptyDeltaPreservesCachedPosts() throws {
        let existing = Data(#"{"threads":[{"posts":[{"num":10,"comment":"first"}]}]}"#.utf8)
        let delta = Data(#"{"result":1,"posts":[]}"#.utf8)
        let merged = try API.mergeThreadJSON(existing: existing, delta: delta)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let threads = try XCTUnwrap(root["threads"] as? [[String: Any]])
        let posts = try XCTUnwrap(threads.first?["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.count, 1)
    }
}


final class IncrementalThreadResponseValidationTests: XCTestCase {
    func testFailedDeltaResponseIsRejected() {
        let existing = Data(#"{"threads":[{"posts":[{"num":10,"comment":"first"}]}]}"#.utf8)
        let delta = Data(#"{"result":0,"posts":[{"num":11,"comment":"must not merge"}]}"#.utf8)
        XCTAssertThrowsError(try API.mergeThreadJSON(existing: existing, delta: delta))
    }
}
