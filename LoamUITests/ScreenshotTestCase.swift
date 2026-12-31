import UIKit
import XCTest

/// Base class for the PR screenshot flows. They run only in the screenshots workflow, which points the
/// app at a throwaway local backend filled by scripts/screenshots/seed.sql; every other run skips them.
/// A PR that needs another screen adds an entry to `RequestedScreens.steps` in RequestedScreenshots.swift. The
/// workflow runs only the classes screenshots.yml names, so a new subclass has to be listed there too.
class ScreenshotTestCase: XCTestCase {
    private(set) var app: XCUIApplication!
    /// What the app shows now. Every flow launches in light, and `capture` leaves it in light.
    private var shownAppearance = XCUIDevice.Appearance.light

    /// The app's language and region for this flow. A subclass overrides it to capture a translation.
    class var languageArguments: [String] { ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(Self.outputDirectory != nil, "Screenshot flows only run in the screenshots workflow")
        continueAfterFailure = false
        XCUIDevice.shared.appearance = .light
        // Every flow starts upright, whatever the last one left the simulator in.
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-resetLocalData", "-keepToastsLonger"] + Self.languageArguments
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
    func signIn(buttonTitle: String = "Continue as Julia", firstTabTitle: String = "Expenses") {
        app.launch()
        let button = app.buttons[buttonTitle]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "No test account button; is the app pointed at the local backend?")
        button.tap()
        XCTAssertTrue(app.waitForMainTabs(firstTabTitle: firstTabTitle, timeout: 20), "No main tabs after signing in:\n\(app.debugDescription)")
    }

    func tab(_ name: String) -> XCUIElement {
        app.mainTab(name)
    }

    /// Opens the Profile tab at its top and lets it settle.
    func openProfile() {
        tab("Profile").tap()
        settle(1.5)
        scrollToTop(showing: app.buttons["Personal details"].firstMatch)
    }

    /// Scrolls back up until `first`, from the top of the screen, is in view. A tab stays where the last step left it.
    func scrollToTop(showing first: XCUIElement) {
        for _ in 0..<4 where !first.exists || first.frame.minY < app.frame.height * 0.08 {
            app.swipeDown()
            settle(1)
        }
    }

    /// Everything with a label, on one line: the workflow's log shows only the first line of a failure.
    var labelsOnScreen: String {
        app.debugDescription.split(separator: "\n").filter { $0.contains("label: '") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
    }

    /// Dismisses the open form: "Cancel" before iOS 26, the system close button (×, labelled "Close") from iOS 26.
    func closeForm() {
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch.tap()
    }

    /// Lets lists and loading states settle before a capture.
    func settle(_ seconds: TimeInterval = 1.5) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Saves the current screen as `<name>-light.png` and `<name>-dark.png`, switching the app's appearance
    /// in place so one run covers both. SCREENSHOT_APPEARANCE (`light` or `dark`) limits it to one.
    /// SCREENSHOT_ORIENTATION (`landscape` or `both`, for an iPad) also rotates the simulator and adds
    /// `-landscape` to those files; portrait files keep their names.
    /// `isBrief` is for something that leaves by itself, such as a toast: it skips the wait for a still screen,
    /// which would outlast it.
    func capture(_ name: String, isBrief: Bool = false) throws {
        let directory = try XCTUnwrap(Self.outputDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for orientation in Self.orientations {
            let isLandscape = orientation == "landscape"
            if XCUIDevice.shared.orientation.isLandscape != isLandscape {
                XCUIDevice.shared.orientation = isLandscape ? .landscapeLeft : .portrait
                settle(1)
            }
            for appearance in Self.appearances {
                try showAppearance(appearance == "dark" ? .dark : .light, isBrief: isBrief)
                let data = XCUIScreen.main.screenshot().pngRepresentation
                let fileName = [name, Self.scenario, isLandscape ? "landscape" : nil, appearance]
                    .compactMap { $0 }.joined(separator: "-")
                try data.write(to: directory.appending(path: "\(fileName).png"))
            }
        }
        // Back to portrait and light, so the next screen's setup always starts from the same state.
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
            settle(1)
        }
        if Self.appearances.last != "light" {
            try showAppearance(.light)
        }
    }

    /// Switches the appearance and waits until the screen really changed. On a busy runner the app can take
    /// longer than one settle to restyle, and the Dark file then held a second light screenshot.
    private func showAppearance(_ appearance: XCUIDevice.Appearance, isBrief: Bool = false) throws {
        guard appearance != shownAppearance else {
            settle(0.8)
            return
        }
        let before = screenBrightness()
        for _ in 0..<10 {
            setAppearance(appearance)
            settle(0.8)
            guard abs(screenBrightness() - before) > 0.1 else { continue }
            if !isBrief { waitUntilScreenIsStill() }
            shownAppearance = appearance
            return
        }
        throw AppearanceDidNotChange(appState: app.state)
    }

    /// The switch can be caught halfway: a sheet's navigation bar restyles after its content, which left a light
    /// bar on a dark form. The bar is a small part of the screen, so even a slight change means it isn't done.
    private func waitUntilScreenIsStill() {
        settle(1.5)
        var last = screenBrightness()
        for _ in 0..<6 {
            settle(0.8)
            let current = screenBrightness()
            if abs(current - last) < 0.002 { return }
            last = current
        }
    }

    /// The screen's average brightness, from 0 (black) to 1 (white).
    private func screenBrightness() -> Double {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count * 255)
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

    private static var orientations: [String] {
        switch ProcessInfo.processInfo.environment["SCREENSHOT_ORIENTATION"] {
        case "landscape": ["landscape"]
        case "both": ["portrait", "landscape"]
        default: ["portrait"]
        }
    }

    private static var appearances: [String] {
        switch ProcessInfo.processInfo.environment["SCREENSHOT_APPEARANCE"] {
        case "light": ["light"]
        case "dark": ["dark"]
        default: ["light", "dark"]
        }
    }
}

private struct AppearanceDidNotChange: Error, CustomStringConvertible {
    /// Tells an app that crashed (`notRunning`, 1) from one that hangs or ignores the switch (`runningForeground`, 4).
    let appState: XCUIApplication.State

    var description: String {
        "The app never switched between light and dark, so the screenshot would show the wrong one (app state \(appState.rawValue))"
    }
}
