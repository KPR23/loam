import Foundation
import PostHog
import Sentry

/// Sentry reports crashes and handled errors for every user of a TestFlight or App Store
/// build. PostHog analytics run only in App Store builds, which alone carry PostHog keys,
/// and only for a signed-in user who opted in, so nothing reaches PostHog without that
/// user's consent. Consent is stored per account: another account signing in on the same
/// device starts opted out. PostHog gets the Supabase user ID, a random identifier and the only
/// identity sent: no email, name or other person properties. Sentry gets no user at all, so
/// crash reports are not linked to an account, and Settings can turn them off. See docs/data-collection.md.
@MainActor
enum Telemetry {
    private static let analyticsConsentKeyPrefix = "loam.analyticsConsent."
    private static let analyticsAnsweredKeyPrefix = "loam.analyticsAnswered."

    private static let firstExpenseKeyPrefix = "loam.firstExpenseReported."
    private static let installedAtKey = "loam.installedAt"

    private static let crashReportsKey = "loam.crashReports.enabled"

    private static var postHogStarted = false
    private static var userId: String?

    static func start() {
        recordInstallDateIfNeeded()
        ReviewPrompt.standard.recordLaunch()
        // Xcode already shows a Debug build's crashes, and its debugger pauses would reach
        // Sentry as app hangs, so only TestFlight and App Store builds report.
        #if !DEBUG
        startSentry()
        #endif
        startPostHog()
    }

    /// False in Debug builds and builds without a Sentry DSN, which never report crashes.
    static var isCrashReportingAvailable: Bool {
        #if DEBUG
        false
        #else
        infoString("SENTRY_DSN") != nil
        #endif
    }

    /// On unless the user turned it off in Settings. Applies to every account on the device.
    static var crashReportsEnabled: Bool {
        UserDefaults.standard.object(forKey: crashReportsKey) as? Bool ?? true
    }

    static func setCrashReportsEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: crashReportsKey)
        #if !DEBUG
        if enabled { startSentry() } else { SentrySDK.close() }
        #endif
    }

    /// False in builds without PostHog keys, which never send analytics.
    static var isAnalyticsAvailable: Bool {
        postHogStarted
    }

    /// Pass `nil` when signed out or in local demo mode, whose IDs are not real accounts.
    static func setUser(_ id: UUID?) {
        // Supabase stores UUIDs in lowercase; match it so IDs can be looked up in the database.
        userId = id.map(normalizedId)
        applyAnalyticsConsent()
    }

    static func hasAnalyticsConsent(for id: UUID) -> Bool {
        UserDefaults.standard.bool(forKey: analyticsConsentKey(for: normalizedId(id)))
    }

    /// True once this account has chosen, in the first-run prompt or the Privacy setting.
    static func hasAnsweredAnalyticsPrompt(for id: UUID) -> Bool {
        let id = normalizedId(id)
        // Accounts that used the Privacy setting before the prompt existed have already chosen.
        return UserDefaults.standard.bool(forKey: analyticsAnsweredKeyPrefix + id)
            || UserDefaults.standard.object(forKey: analyticsConsentKey(for: id)) != nil
    }

    static func setAnalyticsConsent(_ granted: Bool, for id: UUID) {
        let id = normalizedId(id)
        UserDefaults.standard.set(granted, forKey: analyticsConsentKey(for: id))
        UserDefaults.standard.set(true, forKey: analyticsAnsweredKeyPrefix + id)
        applyAnalyticsConsent()
    }

    static func capture(_ event: ProductEvent) {
        recordCrumb(for: event)
        guard postHogStarted else { return }
        PostHogSDK.shared.capture(event.name, properties: event.properties)
    }

    /// Sends `first expense created` the first time this account saves an expense. Nothing is
    /// stored or sent without analytics consent, so the check stays local.
    static func captureExpenseCreated(shared: Bool, source: ExpenseSource) {
        guard postHogStarted, let userId, hasAnalyticsConsent(forNormalizedId: userId) else { return }
        // Only fresh installs carry the install date. Accounts that used Loam before it existed
        // would report an old expense as their first, so they are left out.
        guard let installedAt = UserDefaults.standard.object(forKey: installedAtKey) as? Date else { return }
        let key = firstExpenseKeyPrefix + userId
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let hours = max(0, Int(Date().timeIntervalSince(installedAt) / 3600))
        capture(.firstExpenseCreated(shared: shared, source: source, hoursSinceInstall: hours))
    }

    /// Remembers when a fresh install first opened, for `hours_since_install`. Installs that were
    /// already in use before this existed get no date.
    private static func recordInstallDateIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: installedAtKey) == nil,
              !defaults.bool(forKey: OnboardingView.completedKey),
              !OnboardingHistory.hasUsedLoam() else { return }
        defaults.set(Date(), forKey: installedAtKey)
    }

    private static func hasAnalyticsConsent(forNormalizedId id: String) -> Bool {
        UserDefaults.standard.bool(forKey: analyticsConsentKey(for: id))
    }

    private static func startSentry() {
        guard crashReportsEnabled, let dsn = infoString("SENTRY_DSN") else { return }

        SentrySDK.start { options in
            options.dsn = dsn
            options.environment = environment
            options.sendDefaultPii = false
            options.sessionReplay.sessionSampleRate = 0
            options.sessionReplay.onErrorSampleRate = 0
        }
    }

    private static func startPostHog() {
        guard
            let token = infoString("POSTHOG_PROJECT_TOKEN"),
            let host = infoString("POSTHOG_HOST")
        else {
            return
        }

        let config = PostHogConfig(projectToken: token, host: host)
        // Nothing is sent until a signed-in user opts in. The SDK keeps the last opt-in or
        // opt-out across launches, so a consenting user's app opens are captured from launch.
        config.optOut = true
        config.personProfiles = .identifiedOnly
        config.captureApplicationLifecycleEvents = true
        // SwiftUI screens appear as generic hosting controllers; screens are named by hand.
        config.captureScreenViews = false
        // Autocapture records element text, which can include amounts and names.
        config.captureElementInteractions = false
        // Sentry owns error reporting.
        config.errorTrackingConfig.autoCapture = false

        // Session replay stays off: Loam only counts a few actions, it never watches screens.
        config.sessionReplay = false

        PostHogSDK.shared.setup(config)
        postHogStarted = true
    }

    private static func applyAnalyticsConsent() {
        guard postHogStarted else { return }
        let postHog = PostHogSDK.shared

        guard let userId, UserDefaults.standard.bool(forKey: analyticsConsentKey(for: userId)) else {
            // Drop the previous user's identity before capture stops.
            if postHog.getDistinctId() != postHog.getAnonymousId() { postHog.reset() }
            postHog.optOut()
            return
        }

        postHog.optIn()
        identify(userId)
        OnboardingProgress.reportIfNeeded()
    }

    private static func identify(_ id: String) {
        let postHog = PostHogSDK.shared
        guard postHog.getDistinctId() != id else { return }
        // Another account signed in without signing out first.
        if postHog.getDistinctId() != postHog.getAnonymousId() { postHog.reset() }
        postHog.identify(id)
    }

    private static func analyticsConsentKey(for id: String) -> String {
        analyticsConsentKeyPrefix + id
    }

    private static func normalizedId(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }

    private static var environment: String {
        infoString("LOAM_ENVIRONMENT") ?? "production"
    }

    private static func infoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// Product analytics events. Properties must never carry amounts, currencies, titles, notes,
/// merchants, locations, names or other personal data.
enum ProductEvent {
    case expenseCreated(shared: Bool, recurring: Bool, participantCount: Int, source: ExpenseSource)
    case repaymentRecorded
    case friendConnected
    /// How far onboarding got. Recorded on the device before sign-in and sent once, after opt-in.
    case onboardingFinished(furthestPage: String, skipped: Bool)
    /// One per onboarding page the person reached, sent with the summary. `secondsIn` is how long
    /// after onboarding opened the page appeared, since the events themselves are sent after sign-in.
    case onboardingPageViewed(page: String, position: Int, secondsIn: Int)
    /// Skip was tapped on `page`. Sent with the summary.
    case onboardingSkipped(fromPage: String)
    /// The account's first expense on a fresh install, once per account. `hoursSinceInstall` is nil
    /// only in tests.
    case firstExpenseCreated(shared: Bool, source: ExpenseSource, hoursSinceInstall: Int?)
    /// A friend invitation (code) was created. Not whether it was then sent or used.
    case inviteCreated
    /// The Pro paywall appeared. `source` is the screen that opened it.
    case paywallViewed(source: String)
    /// The paywall was closed without a purchase.
    case paywallDismissed(source: String)
    /// Loam asked for notification permission in context. `trigger` is what led to it.
    case notificationsPromptAnswered(trigger: String, allowed: Bool)
    /// The Apple Pay automation's intro in Profile.
    case applePayIntroViewed
    /// The setup steps. `readyMadeShortcut` is true when this build and iOS offer Loam's shortcut.
    case applePaySetupViewed(readyMadeShortcut: Bool)
    /// Install shortcut / Open Shortcuts. `linkOpened` is only whether iOS opened the link (an
    /// iCloud shortcut link can open in Safari too). iOS doesn't tell Loam whether the user then
    /// added the shortcut or automation; `applePayPaymentReceived` is what shows it runs.
    case applePaySetupButtonTapped(readyMadeShortcut: Bool, linkOpened: Bool)
    /// "Didn't work? Set it up by hand" expanded.
    case applePayManualStepsOpened
    /// The automation passed a payment to Loam. Never carries the payment itself.
    case applePayPaymentReceived(mode: WalletPaymentMode, result: ApplePayPaymentResult, diagnostics: WalletInputDiagnostics? = nil)

    var name: String {
        switch self {
        case .expenseCreated: "expense created"
        case .repaymentRecorded: "repayment recorded"
        case .friendConnected: "friend connected"
        case .onboardingFinished: "onboarding finished"
        case .onboardingPageViewed: "onboarding page viewed"
        case .onboardingSkipped: "onboarding skipped"
        case .firstExpenseCreated: "first expense created"
        case .inviteCreated: "invite created"
        case .paywallViewed: "paywall viewed"
        case .paywallDismissed: "paywall dismissed"
        case .notificationsPromptAnswered: "notifications prompt answered"
        case .applePayIntroViewed: "apple pay intro viewed"
        case .applePaySetupViewed: "apple pay setup viewed"
        case .applePaySetupButtonTapped: "apple pay setup button tapped"
        case .applePayManualStepsOpened: "apple pay manual steps opened"
        case .applePayPaymentReceived: "apple pay payment received"
        }
    }

    var properties: [String: Any]? {
        switch self {
        case let .expenseCreated(shared, recurring, participantCount, source):
            ["shared": shared, "recurring": recurring, "participant_count": participantCount, "source": source.rawValue]
        case let .onboardingFinished(furthestPage, skipped):
            ["furthest_page": furthestPage, "skipped": skipped]
        case let .onboardingPageViewed(page, position, secondsIn):
            ["page": page, "position": position, "seconds_in": secondsIn]
        case let .onboardingSkipped(fromPage):
            ["from_page": fromPage]
        case let .firstExpenseCreated(shared, source, hoursSinceInstall):
            Self.firstExpenseProperties(shared: shared, source: source, hoursSinceInstall: hoursSinceInstall)
        case let .paywallViewed(source), let .paywallDismissed(source):
            ["source": source]
        case let .notificationsPromptAnswered(trigger, allowed):
            ["trigger": trigger, "allowed": allowed]
        case let .applePaySetupViewed(readyMadeShortcut):
            ["ready_made_shortcut": readyMadeShortcut]
        case let .applePaySetupButtonTapped(readyMadeShortcut, linkOpened):
            ["ready_made_shortcut": readyMadeShortcut, "link_opened": linkOpened]
        case let .applePayPaymentReceived(mode, result, diagnostics):
            ["mode": mode.analyticsValue, "result": result.rawValue].merging(diagnostics?.properties ?? [:]) { $1 }
        case .repaymentRecorded, .friendConnected, .inviteCreated, .applePayIntroViewed, .applePayManualStepsOpened:
            nil
        }
    }
}

private extension Telemetry {
    /// Apple Pay runs without Loam on screen, so a breadcrumb trail is what a later Sentry event
    /// (or a crash in the same run) can show about what the automation did.
    static func recordCrumb(for event: ProductEvent) {
        guard case let .applePayPaymentReceived(_, result, diagnostics) = event else { return }
        let crumb = Breadcrumb(level: result == .added || result == .asked ? .info : .warning, category: "apple_pay")
        crumb.message = "payment received: \(result.rawValue)"
        crumb.data = event.properties
        SentrySDK.addBreadcrumb(crumb)
        // A payment Loam can't use is worth a Sentry event of its own, with what it received.
        guard diagnostics != nil, result == .missingAmount || result == .failed else { return }
        SentrySDK.capture(message: "Apple Pay payment \(result.rawValue)") { scope in
            scope.setLevel(.warning)
            scope.setContext(value: event.properties ?? [:], key: "apple_pay_input")
        }
    }
}

private extension ProductEvent {
    static func firstExpenseProperties(shared: Bool, source: ExpenseSource, hoursSinceInstall: Int?) -> [String: Any] {
        var properties: [String: Any] = ["shared": shared, "source": source.rawValue]
        if let hoursSinceInstall { properties["hours_since_install"] = hoursSinceInstall }
        return properties
    }
}

/// Where a new expense came from.
enum ExpenseSource: String {
    /// Added in Loam's own screens.
    case app
    /// Siri or a shortcut using Add Expense.
    case siri
    /// The Apple Pay automation, straight away or from the notification's Add.
    case applePay = "apple_pay"
}

/// What Loam did with a payment the Apple Pay automation passed in.
enum ApplePayPaymentResult: String {
    case added
    /// Asked in a notification first; an Add shows up as `expense created` with `source` apple_pay.
    case asked
    case refundSkipped = "refund_skipped"
    case missingAmount = "missing_amount"
    case unsupportedCurrency = "unsupported_currency"
    /// Couldn't be saved, or the notification asking about it couldn't be posted.
    case failed
}

private extension WalletPaymentMode {
    var analyticsValue: String {
        switch self {
        case .addNow: "add_now"
        case .askFirst: "ask_first"
        }
    }
}
