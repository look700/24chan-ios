import Foundation
import WebKit

/// Управление только данными сайта 4chan в постоянном хранилище WebKit.
enum FourChanSessionStore {
    private static let domains = ["4chan.org", "4channel.org"]

    static func hasWebsiteData(completion: @escaping (Bool) -> Void) {
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let hasData = records.contains { record in
                let host = record.displayName.lowercased()
                return domains.contains { host == $0 || host.hasSuffix(".\($0)") }
            }
            DispatchQueue.main.async { completion(hasData) }
        }
    }

    static func clear(completion: @escaping () -> Void) {
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let matching = records.filter { record in
                let host = record.displayName.lowercased()
                return domains.contains { host == $0 || host.hasSuffix(".\($0)") }
            }

            guard !matching.isEmpty else {
                DispatchQueue.main.async(execute: completion)
                return
            }

            store.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                for: matching
            ) {
                DispatchQueue.main.async(execute: completion)
            }
        }
    }
}
