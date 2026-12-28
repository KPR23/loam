import Foundation

/// Decides when Loam asks for an App Store rating. iOS shows the system dialog at most three
/// times a year and may skip it, so Loam only asks after something went well, never in the
/// middle of a task, and at most once per app version.
///
/// Everything stays on the device; nothing here is sent anywhere.
struct ReviewPrompt {
    /// Something that went well, which is when a person is most likely to rate.
    enum Moment {
        case expenseSaved
        case repaymentRecorded
    }

    static let standard = ReviewPrompt()

    /// Days after the first launch before Loam asks.
    static let minimumDaysSinceInstall = 3
    /// Saved expenses before a person who hasn't settled up yet is asked.
    static let expensesBeforeAsking = 10
    /// How long after an error Loam stays quiet.
    static let quietAfterError: TimeInterval = 60 * 60

    private static let firstSeenKey = "loam.review.firstSeenAt"
    private static let expenseCountKey = "loam.review.expensesSaved"
    private static let hasRepaidKey = "loam.review.hasRecordedRepayment"
    private static let lastErrorKey = "loam.review.lastErrorAt"
    private static let lastVersionKey = "loam.review.lastPromptedVersion"

    var defaults: UserDefaults = .standard

    /// Remembers when Loam first ran, so a new install isn't asked in its first days.
    func recordLaunch(now: Date = Date()) {
        guard defaults.object(forKey: Self.firstSeenKey) == nil else { return }
        defaults.set(now, forKey: Self.firstSeenKey)
    }

    func record(_ moment: Moment) {
        switch moment {
        case .expenseSaved:
            defaults.set(defaults.integer(forKey: Self.expenseCountKey) + 1, forKey: Self.expenseCountKey)
        case .repaymentRecorded:
            defaults.set(true, forKey: Self.hasRepaidKey)
        }
    }

    func recordError(now: Date = Date()) {
        defaults.set(now, forKey: Self.lastErrorKey)
    }

    /// True when it is a good time to ask for this version of the app.
    func shouldAsk(version: String, now: Date = Date()) -> Bool {
        guard defaults.string(forKey: Self.lastVersionKey) != version else { return false }
        guard let firstSeen = defaults.object(forKey: Self.firstSeenKey) as? Date,
              now.timeIntervalSince(firstSeen) >= Double(Self.minimumDaysSinceInstall) * 86_400
        else { return false }
        if let lastError = defaults.object(forKey: Self.lastErrorKey) as? Date,
           now.timeIntervalSince(lastError) < Self.quietAfterError {
            return false
        }
        return defaults.bool(forKey: Self.hasRepaidKey)
            || defaults.integer(forKey: Self.expenseCountKey) >= Self.expensesBeforeAsking
    }

    /// Call right when the system dialog is requested. iOS decides whether it appears, so
    /// this counts as the one ask for the version either way.
    func markAsked(version: String) {
        defaults.set(version, forKey: Self.lastVersionKey)
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }
}

enum AppStoreLinks {
    static let app = URL(string: "https://apps.apple.com/app/id\(appStoreID)")!
    /// Loam's page in the App Store, opened straight to the review form.
    static let writeReview = URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!
    static let appStoreID = "6809904711"
}
