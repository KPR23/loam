import Foundation
import PostHog
import Sentry

/// The PostHog SDK sends usage events for opted-in App Store accounts. RevenueCat
/// subscription events are a separate server integration outside this SDK switch, and `send` counts
/// demo visits without the SDK or its IDs.
/// Sentry can attach a per-install ID. Loam does not supply the account ID to Sentry.
/// See docs/data-collection.md.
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
        DemoReport.shared.sendWaiting()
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

    /// Posts a count straight to PostHog, since the SDK adds its device and account IDs to every event.
    /// The project drops IP addresses. Returns false when it is worth trying again later.
    static func send(_ count: DemoCount) async -> Bool {
        guard postHogStarted, let token = infoString("POSTHOG_PROJECT_TOKEN"), let host = infoString("POSTHOG_HOST"),
              let url = URL(string: host)?.appending(path: DemoCount.path),
              let body = try? JSONSerialization.data(withJSONObject: count.body(projectToken: token)) else { return true }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The system's own says which iOS and device model this is.
        request.setValue("Loam", forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        // Anything else it refuses, it would refuse again.
        return status < 500 && status != 429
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
            // Otherwise every request carries this launch's trace ID, which would tie the demo counts together.
            options.tracePropagationTargets = []
            options.sessionReplay.sessionSampleRate = 0
            options.sessionReplay.onErrorSampleRate = 0
            options.beforeBreadcrumb = SentryScrubber.scrub(_:)
            options.beforeSend = SentryScrubber.scrub(_:)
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
        // Do not enrich app events with location inferred from the request IP.
        config.setBeforeSend { event in
            event.properties["$geoip_disable"] = true
            return event
        }

        PostHogSDK.shared.setup(config)
        postHogStarted = true
    }

    private static func applyAnalyticsConsent() {
        guard postHogStarted else { return }
        let postHog = PostHogSDK.shared

        guard let userId, hasAnalyticsConsent(forNormalizedId: userId) else {
            // Drop the previous user's identity before capture stops.
            if postHog.getDistinctId() != postHog.getAnonymousId() { postHog.reset() }
            postHog.optOut()
            return
        }

        postHog.optIn()
        identify(userId)
        OnboardingProgress.reportIfNeeded()
        if let demo = DemoReport.shared.takeSummary() { capture(demo) }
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
    /// The person tried the demo before this account. Kept on the device and sent once, after opt-in.
    /// `tourStep` is the last step of the tour they saw, counted from 1.
    case demoTried(tourStep: Int, addedExpense: Bool)
    /// The account's first expense on a fresh install, once per account.
    case firstExpenseCreated(shared: Bool, source: ExpenseSource, hoursSinceInstall: Int)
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
        case .demoTried: "demo tried"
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
        case let .demoTried(tourStep, addedExpense):
            ["tour_step": tourStep, "added_expense": addedExpense]
        case let .firstExpenseCreated(shared, source, hoursSinceInstall):
            ["shared": shared, "source": source.rawValue, "hours_since_install": hoursSinceInstall]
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

/// The Sentry SDK records every request's address and every screen's title on its own. Addresses hold
/// account IDs, and a friend's balance page is titled with their name, so both are cleaned before they
/// are stored. What was requested stays: the path, method and status.
enum SentryScrubber {
    private static let accountId = try? NSRegularExpression(
        pattern: #"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|(\$|%24)RCAnonymousID(:|%3A)[0-9a-f]+"#,
        options: .caseInsensitive
    )

    static func scrub(_ crumb: Breadcrumb) -> Breadcrumb? {
        if isDemoCount(crumb.data?["url"] as? String) { return nil }
        crumb.data = crumb.data.map(scrubbed)
        return crumb
    }

    /// Failed requests become events of their own, with the address in `request`.
    static func scrub(_ event: Event) -> Event? {
        guard let request = event.request else { return event }
        if isDemoCount(request.url) { return nil }
        request.url = request.url.map(withoutIds)
        request.queryString = nil
        request.fragment = nil
        return event
    }

    /// Sentry knows the installation, which the demo counts leave out on purpose.
    private static func isDemoCount(_ url: String?) -> Bool { url?.contains(DemoCount.path) == true }

    static func scrubbed(_ data: [String: Any]) -> [String: Any] {
        var data = data
        for key in ["http.query", "http.fragment", "title"] { data[key] = nil }
        if let url = data["url"] as? String { data["url"] = withoutIds(url) }
        return data
    }

    static func withoutIds(_ url: String) -> String {
        // Without the pattern nothing can be cleaned, so nothing is kept.
        guard let accountId else { return "" }
        return accountId.stringByReplacingMatches(in: url, range: NSRange(url.startIndex..., in: url), withTemplate: "<id>")
    }
}
