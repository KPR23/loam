import SwiftUI
import Sentry
import CoreSpotlight
import Foundation

@main
struct LoamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("loam.appearance") private var appearance: AppAppearance = .system
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue
    @AppStorage(AppPreferences.timeZoneKey) private var timeZoneIdentifier = ""
    @AppStorage(AppPreferences.defaultCurrencyKey) private var defaultCurrency = AppPreferences.fallbackCurrencyCode
    // Shared with the Siri actions, which can run before any screen exists.
    @StateObject private var authSession = AppServices.shared.authSession
    @StateObject private var expenseStore = AppServices.shared.expenseStore
    @StateObject private var balanceStore = AppServices.shared.balanceStore
    @StateObject private var connectionStore = AppServices.shared.connectionStore
    @StateObject private var navigator = AppServices.shared.navigator
    @StateObject private var appLock = AppServices.shared.appLock
    @StateObject private var activityStore = ActivityStore()
    @StateObject private var subscriptionStore = SubscriptionStore()
    @StateObject private var pushStore = PushNotificationStore.shared
    @StateObject private var connectivity = Connectivity.shared
    @StateObject private var toastCenter = ToastCenter.shared

    init() {
        #if DEBUG
        if LaunchEnvironment.resetsLocalData {
            UITestStorage.setAsideAndClear()
        } else if !LaunchEnvironment.isAutomatedTest {
            UITestStorage.restore()
        }
        if LaunchEnvironment.isUITesting {
            UITestAppearance.startListening()
            HangTrace.start()
            // XCUITest waits for animations before every step, and can stall 60 s on one that never reports finishing.
            UIView.setAnimationsEnabled(false)
        }
        #endif
        // Test runs must never report to Sentry or PostHog, or reach RevenueCat.
        if !LaunchEnvironment.isAutomatedTest {
            Telemetry.start()
            SubscriptionStore.configure()
        }
    }

    var body: some Scene {
        WindowGroup {
            if LaunchEnvironment.isUnitTestHost {
                // Unit tests own every store and UserDefaults key; a live app
                // session would race them and reach the staging backend.
                Color.clear
            } else {
                rootView
            }
        }
    }

    private var rootView: some View {
        RootView()
            .preferredColorScheme(appearance.colorScheme)
            .tint(accentColor.color)
            .environment(\.timeZone, AppPreferences.timeZone(for: timeZoneIdentifier))
            .environmentObject(authSession)
            .environmentObject(expenseStore)
            .environmentObject(balanceStore)
            .environmentObject(activityStore)
            .environmentObject(connectionStore)
            .environmentObject(subscriptionStore)
            .environmentObject(pushStore)
            .environmentObject(appLock)
            .background(
                AppLockWindowInstaller(
                    isLocked: showsAppLock,
                    coversOnBackground: appLock.isEnabled && authSession.state == .signedIn
                ) {
                    AppLockView(isPresented: showsAppLock && scenePhase == .active)
                        .preferredColorScheme(appearance.colorScheme)
                        .tint(accentColor.color)
                        .environmentObject(appLock)
                }
            )
            .modifier(ToastHost(center: toastCenter, colorScheme: appearance.colorScheme, tint: accentColor.color))
            .environmentObject(navigator)
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = ExpenseSpotlight.expenseId(from: activity) else { return }
                navigator.pendingScreen = .expenses
                navigator.pendingExpenseId = id
            }
            .task {
                connectivity.start()
                ExpenseSpotlight.retryPendingCleanup()
                await authSession.bootstrapIfNeeded()
                // Analytics resume at launch as the last account left them; a launch that
                // ends signed out changes no user ID, so settle it here.
                Telemetry.setUser(accountId)
            }
            .task(id: authSession.userId) {
                await connectionStore.refresh(userId: authSession.userId)
            }
            .task(id: authSession.userId) {
                // On a cold launch Loam can be active before the session is restored.
                if scenePhase == .active { await resumeWalletCorrections() }
            }
            .task(id: authSession.userId) {
                await CustomCategoryStore.shared.load(userId: authSession.userId)
            }
            .onChange(of: connectionStore.connections, initial: true) { _, _ in
                // Lets Siri recognize friends' names in phrases like "Settle up with Julia".
                LoamShortcuts.updateAppShortcutParameters()
            }
            .task(id: accountId) {
                await subscriptionStore.identify(userId: accountId)
            }
            .task(id: accountId) {
                await pushStore.activate(userId: accountId)
            }
            .task(id: accountId) {
                await AppIconStore.shared.refresh(userId: accountId)
            }
            .task(id: pushBadge) {
                await pushStore.updateBadge(unreadCount: activityStore.badgeCount)
            }
            .onReceive(NotificationCenter.default.publisher(for: .loamPushReceived)) { _ in
                Task { await activityStore.refresh(userId: authSession.userId) }
            }
            .onChange(of: authSession.userId) { _, _ in
                Telemetry.setUser(accountId)
            }
            .onChange(of: connectivity.isOnline) { _, isOnline in
                guard let userId = accountId, authSession.state == .signedIn else { return }
                if isOnline {
                    Task { await syncAfterReconnecting(userId: userId) }
                } else {
                    OfflineSync.shared.notice = .wentOffline
                }
            }
            .onChange(of: defaultCurrency) { _, _ in
                // Totals follow the new currency; expenses keep the one they were added in.
                expenseStore.recomputeSummary()
            }
            .onChange(of: timeZoneIdentifier) { oldIdentifier, _ in
                Task {
                    await expenseStore.timeZoneDidChange(
                        from: AppPreferences.timeZone(for: oldIdentifier),
                        userId: authSession.userId
                    )
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    // A change still waiting on Undo is saved before iOS can suspend the app.
                    toastCenter.expireCurrent()
                    appLock.appDidEnterBackground()
                    // Sends what's waiting, and keeps trying (and tells the person) if it can't.
                    if let userId = accountId, authSession.state == .signedIn {
                        SyncNotifier.shared.appDidEnterBackground(userId: userId, hasUnsavedChanges: expenseStore.hasUnsavedChanges) { [expenseStore] in
                            await expenseStore.settleStagedChanges()
                        }
                    }
                }
                if phase == .active {
                    appLock.refreshMethod()
                    SyncNotifier.shared.clearWaitingReminder()
                    Task {
                        // A Wallet payment may have been added or undone while Loam was in the background.
                        await expenseStore.refreshOnForeground(userId: authSession.userId) { accountId }
                        // On its own, so a slow model doesn't hold up the refreshes below.
                        Task { await resumeWalletCorrections() }
                        await authSession.refreshDeletionStatus()
                        await connectionStore.refresh(userId: authSession.userId)
                        await subscriptionStore.identify(userId: accountId)
                        await pushStore.refreshPermission()
                        await AppIconStore.shared.refresh(userId: accountId)
                    }
                }
            }
    }

    /// Merchant names and category picks that ran out of lock-screen background time finish here.
    private func resumeWalletCorrections() async {
        guard let userId = authSession.userId else { return }
        await PendingWalletMerchantCorrection.resumePending(userId: userId)
        // The names can take a while; another account's picks aren't this session's to settle.
        guard authSession.userId == userId else { return }
        await PendingWalletCategoryCorrection.resumePending(userId: userId)
    }

    /// Sends what was changed offline, then reloads every screen from the server.
    private func syncAfterReconnecting(userId: UUID) async {
        await OfflineSync.shared.flush(userId: userId)
        guard authSession.userId == userId else { return }
        await expenseStore.refresh(userId: userId)
        await balanceStore.refresh(userId: userId)
        await activityStore.refresh(userId: userId)
        await connectionStore.refresh(userId: userId)
        await CustomCategoryStore.shared.load(userId: userId)
        AppIconStore.shared.refreshSoon()
    }

    /// The badge follows the Activity count once iOS allows it.
    private var pushBadge: String { "\(activityStore.badgeCount)-\(pushStore.permission == .allowed)-\(accountId?.uuidString ?? "")" }

    /// The lock guards a signed-in session; sign-in and onboarding stay reachable.
    private var showsAppLock: Bool { appLock.isLocked && authSession.state == .signedIn }

    /// Demo IDs are not real accounts, so their purchases and telemetry stay anonymous.
    private var accountId: UUID? {
        authSession.usesDemoMode ? nil : authSession.userId
    }
}

enum LaunchEnvironment {
    /// Hosted unit tests load the app binary; XCTest sets this for the host process only.
    static let isUnitTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// UI tests launch the app with this argument so test runs never report to Sentry.
    static let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    /// Screenshot runs pass this to see the What's New screen, which UI tests otherwise skip.
    static let showsWhatsNew = ProcessInfo.processInfo.arguments.contains("-showWhatsNew")

    /// UI tests pass this to start from empty demo storage (Debug builds only).
    static let resetsLocalData = ProcessInfo.processInfo.arguments.contains("-resetLocalData")

    static var isAutomatedTest: Bool { isUnitTestHost || isUITesting }
}

#if DEBUG
/// Lets the PR screenshot flows switch the app between light and dark in place. Setting
/// `XCUIDevice.shared.appearance` no longer reaches the app when UI tests run through xcodebuild on
/// recent iOS simulators, so the test runner posts one of these Darwin notifications instead and the
/// app stores the matching Appearance setting, which every window already follows.
enum UITestAppearance {
    static let lightNotification = "app.loam.uitest.appearance.light"
    static let darkNotification = "app.loam.uitest.appearance.dark"

    static func startListening() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in [lightNotification, darkNotification] {
            CFNotificationCenterAddObserver(center, nil, { _, _, name, _, _ in
                let appearance: AppAppearance = name?.rawValue as String? == UITestAppearance.darkNotification ? .dark : .light
                DispatchQueue.main.async {
                    UserDefaults.standard.set(appearance.rawValue, forKey: "loam.appearance")
                    UITestAppearance.apply(appearance.colorScheme == .dark ? .dark : .light)
                }
            }, name as CFString, nil, .deliverImmediately)
        }
    }

    /// The Appearance setting reaches the root view through `preferredColorScheme`, but a sheet that is
    /// already open keeps the style it was presented with, so it stayed white in the Dark screenshots.
    /// Forcing the style on every window and on each presented view controller restyles it too.
    private static func apply(_ style: UIUserInterfaceStyle) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                let mode = ProcessInfo.processInfo.environment["HANG_APPLY"] ?? ""
                if mode == "none" { continue }
                window.overrideUserInterfaceStyle = style
                if mode == "windows" { continue }
                var presented = window.rootViewController?.presentedViewController
                while let controller = presented {
                    controller.overrideUserInterfaceStyle = style
                    presented = controller.presentedViewController
                }
            }
        }
    }
}

/// Temporary: writes the main thread's stack to /tmp/loam-hang.txt while it is stuck.
enum HangTrace {
    nonisolated(unsafe) static var lastBeat = Date()
    nonisolated(unsafe) static var frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 400)
    nonisolated(unsafe) static var file: Int32 = -1

    static func start() {
        file = open("/tmp/loam-hang.txt", O_WRONLY | O_CREAT | O_TRUNC, 0o666)
        watchRebuilds()
        let main = pthread_self()
        signal(SIGUSR1) { _ in
            let count = backtrace(HangTrace.frames, 400)
            backtrace_symbols_fd(HangTrace.frames, count, HangTrace.file)
            write(HangTrace.file, "=====\n", 6)
        }
        nonisolated(unsafe) let mainThread = main
        Thread.detachNewThread {
            var samples = 0
            while samples < 6 {
                DispatchQueue.main.async { HangTrace.lastBeat = Date() }
                Thread.sleep(forTimeInterval: 1)
                if Date().timeIntervalSince(HangTrace.lastBeat) > 6 {
                    samples += 1
                    pthread_kill(mainThread, SIGUSR1)
                }
            }
        }
    }

    nonisolated(unsafe) static var rebuilds = 0
    nonisolated(unsafe) static var rebuildFile: Int32 = -1

    /// Counts requests to rebuild the main menu and writes who asked once they no longer stop.
    static func watchRebuilds() {
        rebuildFile = open("/tmp/loam-rebuild.txt", O_WRONLY | O_CREAT | O_TRUNC, 0o666)
        DispatchQueue.main.async {
            for name in ["setNeedsRebuild", "_setNeedsRebuild", "setNeedsRevalidate"] {
                let selector = NSSelectorFromString(name)
                guard let method = class_getInstanceMethod(type(of: UIMenuSystem.main), selector) else { continue }
                typealias Original = @convention(c) (AnyObject, Selector) -> Void
                let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
                let block: @convention(block) (AnyObject) -> Void = { target in
                    HangTrace.rebuilds += 1
                    let count = HangTrace.rebuilds
                    if count <= 3 || (count > 60 && count <= 66) || count % 2000 == 0 {
                        let styles = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                            .map { "\($0.traitCollection.userInterfaceStyle.rawValue)/\($0.overrideUserInterfaceStyle.rawValue)" }.joined(separator: " ")
                        let text = "#\(count) \(name) styles \(styles)\n" + Thread.callStackSymbols.prefix(45).joined(separator: "\n") + "\n=====\n"
                        _ = text.withCString { write(HangTrace.rebuildFile, $0, strlen($0)) }
                    }
                    original(target, selector)
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            }
        }
    }

    static let off = Set((ProcessInfo.processInfo.environment["HANG_OFF"] ?? "").split(separator: ",").map(String.init))
}

/// UI tests start from empty demo storage. The simulator's own data is set
/// aside first and put back on the next normal launch, so running the UI
/// tests never costs a developer their demo expenses or preferences.
enum UITestStorage {
    static let defaultBackupURL = URL.applicationSupportDirectory.appending(path: "ui-test-defaults-backup.plist")

    static func setAsideAndClear(
        defaults: UserDefaults = .standard,
        domain: String = Bundle.main.bundleIdentifier ?? "",
        backupURL: URL = defaultBackupURL
    ) {
        // Later launches in the same test run must not replace the real data with test data.
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            let saved = defaults.persistentDomain(forName: domain) ?? [:]
            try? FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0).write(to: backupURL)) != nil else {
                return
            }
        }
        defaults.removePersistentDomain(forName: domain)
    }

    static func restore(
        defaults: UserDefaults = .standard,
        domain: String = Bundle.main.bundleIdentifier ?? "",
        backupURL: URL = defaultBackupURL
    ) {
        guard let data = try? Data(contentsOf: backupURL),
              let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        defaults.setPersistentDomain(saved, forName: domain)
        try? FileManager.default.removeItem(at: backupURL)
    }
}
#endif

/// Sends stable operation labels only; never pass backend errors or user content here.
enum LoamErrorCapture {
    static func capture(_ event: String) {
        let error = NSError(
            domain: "Loam.ManualCapture.\(event)",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: event]
        )
        SentrySDK.capture(error: error)
    }

    @discardableResult
    static func withCapture<Value>(
        _ event: String,
        ignoring isExpected: (Error) -> Bool = { _ in false },
        operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch {
            if !isCancellation(error) && !isExpected(error) {
                capture(event)
            }
            throw error
        }
    }

    /// Cancelled requests, and ones that couldn't reach the server, aren't failures worth reporting.
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Connectivity.isOfflineError(error)
    }
}
