import Foundation

/// Where onboarding ended, kept on the device. Onboarding runs before sign-in, when analytics
/// consent can't have been given, so nothing is sent from here: `reportIfNeeded` sends one
/// summary the first time a signed-in user has opted in. Drop-offs before sign-in are never seen.
enum OnboardingProgress {
    private static let furthestKey = "loam.onboarding.furthestPage"
    private static let skippedKey = "loam.onboarding.skipped"
    private static let skippedFromKey = "loam.onboarding.skippedFrom"
    private static let finishedKey = "loam.onboarding.finished"
    private static let startedKey = "loam.onboarding.startedAt"
    private static let pagesKey = "loam.onboarding.pageSeconds"
    private static let reportedKey = "loam.onboarding.reported"

    private static var defaults: UserDefaults { .standard }

    /// A fresh run, such as the next person to sign up after an account deletion, starts clean.
    static func begin(now: Date = Date()) {
        for key in [furthestKey, skippedKey, skippedFromKey, finishedKey, pagesKey, reportedKey] {
            defaults.removeObject(forKey: key)
        }
        defaults.set(now, forKey: startedKey)
    }

    static func reached(_ page: OnboardingPage, now: Date = Date()) {
        // Skip ends onboarding, which says nothing about how far the person read.
        guard !defaults.bool(forKey: skippedKey) else { return }
        let furthest = defaults.object(forKey: furthestKey) as? Int ?? -1
        if page.rawValue > furthest { defaults.set(page.rawValue, forKey: furthestKey) }

        // The first visit to each page counts; swiping back doesn't add another.
        var seconds = defaults.dictionary(forKey: pagesKey) as? [String: Int] ?? [:]
        guard seconds[String(page.rawValue)] == nil else { return }
        let started = defaults.object(forKey: startedKey) as? Date ?? now
        seconds[String(page.rawValue)] = max(0, Int(now.timeIntervalSince(started)))
        defaults.set(seconds, forKey: pagesKey)
    }

    static func skipped(from page: OnboardingPage) {
        reached(page)
        defaults.set(true, forKey: skippedKey)
        defaults.set(page.rawValue, forKey: skippedFromKey)
    }

    static func finished() {
        defaults.set(true, forKey: finishedKey)
    }

    /// Sends the summary once per device, and only if onboarding was finished here.
    @MainActor
    static func reportIfNeeded() {
        guard defaults.bool(forKey: finishedKey), !defaults.bool(forKey: reportedKey) else { return }
        defaults.set(true, forKey: reportedKey)
        let page = OnboardingPage(rawValue: defaults.integer(forKey: furthestKey)) ?? .welcome
        let seconds = defaults.dictionary(forKey: pagesKey) as? [String: Int] ?? [:]
        for page in OnboardingPage.allCases {
            guard let secondsIn = seconds[String(page.rawValue)] else { continue }
            Telemetry.capture(.onboardingPageViewed(page: name(of: page), position: page.rawValue + 1, secondsIn: secondsIn))
        }
        if defaults.bool(forKey: skippedKey) {
            let from = OnboardingPage(rawValue: defaults.integer(forKey: skippedFromKey)) ?? .welcome
            Telemetry.capture(.onboardingSkipped(fromPage: name(of: from)))
        }
        Telemetry.capture(.onboardingFinished(furthestPage: name(of: page), skipped: defaults.bool(forKey: skippedKey)))
    }

    private static func name(of page: OnboardingPage) -> String {
        String(describing: page)
    }
}
