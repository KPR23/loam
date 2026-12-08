import XCTest

/// Base class for the PR screenshot flows. They run only in the screenshots workflow, which points the
/// app at a throwaway local backend filled by scripts/screenshots/seed.sql; every other run skips them.
/// A PR that changes a screen adds its own subclass here and calls `capture` for the screens it touches.
class ScreenshotTestCase: XCTestCase {
    private(set) var app: XCUIApplication!

    /// The app's language and region for this flow. A subclass overrides it to capture a translation.
    class var languageArguments: [String] { ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(Self.outputDirectory != nil, "Screenshot flows only run in the screenshots workflow")
        continueAfterFailure = false
        XCUIDevice.shared.appearance = .light
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-resetLocalData"] + Self.languageArguments
        // The backend's address is only known once the workflow's tunnel is up, which is after the app is
        // built, so it reaches the app at launch (TEST_RUNNER_SCREENSHOT_BACKEND_URL / _ANON_KEY).
        let environment = ProcessInfo.processInfo.environment
        if let url = environment["SCREENSHOT_BACKEND_URL"], let anonKey = environment["SCREENSHOT_BACKEND_ANON_KEY"] {
            app.launchEnvironment = ["SUPABASE_URL": url, "SUPABASE_ANON_KEY": anonKey, "LOAM_TEST_SUPABASE_URL": url]
        }
        // A named scenario (scripts/screenshots/scenarios.tsv) signs in to its own account in Julia's place,
        // so every flow captures that scenario's data without knowing about it.
        if let scenario = Self.scenario, let userId = environment["SCREENSHOT_SCENARIO_USER_ID"] {
            app.launchEnvironment["LOAM_TEST_JULIA_USER_ID"] = userId
            app.launchEnvironment["LOAM_TEST_JULIA_EMAIL"] = "\(scenario)@screenshots.invalid"
            app.launchEnvironment["LOAM_TEST_JULIA_PASSWORD"] = "screenshot-\(scenario)"
        }
    }

    /// The sample-data scenario for this run (SCREENSHOT_SCENARIO), or nil for the baseline (Julia).
    /// Its name is added to every file name, for example `home-pending-light.png`.
    static var scenario: String? {
        let name = (ProcessInfo.processInfo.environment["SCREENSHOT_SCENARIO"] ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == "baseline" ? nil : name
    }

    /// The names from the PR's `Screenshots:` line (SCREENSHOT_SCREENS). `standard` is not a screen: it keeps
    /// the standard set when other screens are named.
    static var requestedNames: [String] {
        (ProcessInfo.processInfo.environment["SCREENSHOT_SCREENS"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The workflow sets this through TEST_RUNNER_SCREENSHOT_DIR.
    private static var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["SCREENSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - Steps

    /// Launches the app and signs in as the seeded sample user. `buttonTitle` is the sign-in button's
    /// title in the flow's language.
    func signIn(as name: String = "Julia", buttonTitle: String? = nil) {
        app.launch()
        let button = app.buttons[buttonTitle ?? "Continue as \(name)"]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "No test account button; is the app pointed at the local backend?")
        button.tap()
        XCTAssertTrue(app.tabBars.buttons.firstMatch.waitForExistence(timeout: 20))
    }

    func tab(_ name: String) -> XCUIElement {
        app.tabBars.buttons[name].firstMatch
    }

    func openExpenseForm(actionTitle: String = "Add expense") {
        openAddMenu(buttonTitle: actionTitle == "Add expense" ? "Add" : "Dodaj")
        let addExpense = app.buttons[actionTitle]
        XCTAssertTrue(addExpense.waitForExistence(timeout: 5))
        addExpense.tap()
        XCTAssertTrue(app.textFields["Amount"].waitForExistence(timeout: 5))
    }

    /// Taps the Add tab, or Home's Add button before iOS 26. `buttonTitle` is its title in the flow's language.
    func openAddMenu(buttonTitle: String = "Add") {
        let button: XCUIElement
        if #available(iOS 26.0, *) {
            button = app.tabBars.buttons[buttonTitle]
        } else {
            button = app.buttons[buttonTitle]
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    /// Lets lists and loading states settle before a capture.
    func settle(_ seconds: TimeInterval = 1.5) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Saves the current screen as `<name>-light.png` and `<name>-dark.png`, switching the app's appearance
    /// in place so one run covers both. SCREENSHOT_APPEARANCE (`light` or `dark`) limits it to one.
    func capture(_ name: String) throws {
        let directory = try XCTUnwrap(Self.outputDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for appearance in Self.appearances {
            setAppearance(appearance == "dark" ? .dark : .light)
            settle(0.8)
            let data = XCUIScreen.main.screenshot().pngRepresentation
            let fileName = [name, Self.scenario, appearance].compactMap { $0 }.joined(separator: "-")
            try data.write(to: directory.appending(path: "\(fileName).png"))
        }
        // Back to light, so the next screen's setup always starts from the same state.
        if Self.appearances.last != "light" {
            setAppearance(.light)
            settle(0.5)
        }
    }

    /// `XCUIDevice.shared.appearance` alone no longer reaches the app when tests run through xcodebuild on
    /// recent iOS simulators, so the app is also told through a Darwin notification (UITestAppearance in
    /// LoamApp.swift) to switch its own Appearance setting. The device setting stays for the system's own UI.
    private func setAppearance(_ appearance: XCUIDevice.Appearance) {
        XCUIDevice.shared.appearance = appearance
        let name = appearance == .dark ? "app.loam.uitest.appearance.dark" : "app.loam.uitest.appearance.light"
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }

    private static var appearances: [String] {
        switch ProcessInfo.processInfo.environment["SCREENSHOT_APPEARANCE"] {
        case "light": ["light"]
        case "dark": ["dark"]
        default: ["light", "dark"]
        }
    }
}
