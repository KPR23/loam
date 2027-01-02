import Foundation
import UIKit

/// Tells a person on an older version that the App Store has a newer one, at most once a day.
/// The latest version comes from Apple's public lookup of Loam's App Store page, so a release needs no extra step.
struct AppUpdateCheck {
    /// When the person was last told, or last found up to date.
    static let lastSettledKey = "loam.appUpdate.lastSettled"
    static let interval: TimeInterval = 86_400
    /// Only the App Store app has the page this leads to; Loam RC and Loam Dev are updated elsewhere.
    static let appStoreBundleID = "app.loam.Loam"

    var defaults: UserDefaults = .standard
    var bundleID = Bundle.main.bundleIdentifier
    var currentVersion = WhatsNew.currentVersion
    var fetchLatestVersion: () async -> String? = Self.appStoreVersion

    /// Whether to tell the person now. Offline or an unreadable answer counts as up to date, and is asked again.
    func isDue(now: Date = Date()) async -> Bool {
        guard bundleID == Self.appStoreBundleID, !isSettled(now: now), let latest = await fetchLatestVersion() else { return false }
        // Another window may have told them while this one was waiting for the answer.
        guard !isSettled(now: now) else { return false }
        guard Self.isOlder(currentVersion, than: latest) else {
            markSettled(now: now)
            return false
        }
        return true
    }

    /// Nothing more to ask or say for a day.
    func markSettled(now: Date = Date()) {
        defaults.set(now, forKey: Self.lastSettledKey)
    }

    private func isSettled(now: Date) -> Bool {
        guard let lastSettled = defaults.object(forKey: Self.lastSettledKey) as? Date else { return false }
        return now.timeIntervalSince(lastSettled) < Self.interval
    }

    /// Compares number by number, so "1.3" and "1.3.0" are the same version.
    static func isOlder(_ version: String, than other: String) -> Bool {
        var lhs = version.split(separator: ".").map { Int($0) ?? 0 }
        var rhs = other.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhs.count, rhs.count)
        lhs += Array(repeating: 0, count: count - lhs.count)
        rhs += Array(repeating: 0, count: count - rhs.count)
        return lhs.lexicographicallyPrecedes(rhs)
    }

    static func version(fromLookup data: Data) -> String? {
        struct Lookup: Decodable {
            struct App: Decodable { let version: String }
            let results: [App]
        }
        return (try? JSONDecoder().decode(Lookup.self, from: data))?.results.first?.version
    }

    private static func appStoreVersion() async -> String? {
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(AppStoreLinks.appStoreID)") else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return version(fromLookup: data)
    }
}

extension Toast {
    /// Stays `actionDuration` seconds, with the countdown ring on its button.
    static func appUpdate(open: @escaping @MainActor () -> Void = { UIApplication.shared.open(AppStoreLinks.app) }) -> Toast {
        Toast(
            style: .info,
            message: String(localized: "A new version of Loam is available."),
            action: Action(title: String(localized: "Update"), feedbackSymbol: "arrow.up.right.circle.fill", perform: open),
            duration: actionDuration,
            // Nothing to commit; a toast with an expiry is what draws the ring.
            onExpire: {}
        )
    }
}
