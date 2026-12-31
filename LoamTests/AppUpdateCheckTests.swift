import XCTest
@testable import Loam

final class AppUpdateCheckTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "AppUpdateCheckTests"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func check(current: String, latest: String?, bundleID: String = AppUpdateCheck.appStoreBundleID) -> AppUpdateCheck {
        AppUpdateCheck(defaults: defaults, bundleID: bundleID, currentVersion: current, fetchLatestVersion: { latest })
    }

    func testOtherBuildsAreNeverDue() async {
        let due = await check(current: "1.0", latest: "2.0", bundleID: "app.loam.Loam.rc").isDue()

        XCTAssertFalse(due)
    }

    func testOnlyAnOlderVersionIsDue() async {
        // Older first: finding the app up to date settles the day.
        let older = await check(current: "1.2.4", latest: "1.2.10").isDue()
        let same = await check(current: "1.3", latest: "1.3.0").isDue()
        defaults.removeObject(forKey: AppUpdateCheck.lastSettledKey)
        let newer = await check(current: "1.3.0", latest: "1.2.4").isDue()
        let unknown = await check(current: "1.2.4", latest: nil).isDue()

        XCTAssertTrue(older)
        XCTAssertFalse(same)
        XCTAssertFalse(newer)
        XCTAssertFalse(unknown)
    }

    func testAnUpToDateAnswerIsNotAskedAgainThatDay() async {
        let now = Date()
        _ = await check(current: "2.0", latest: "2.0").isDue(now: now)

        let later = await check(current: "2.0", latest: "3.0").isDue(now: now.addingTimeInterval(60))

        XCTAssertFalse(later)
    }

    func testDueAgainOnlyAfterADay() async {
        let check = check(current: "1.0", latest: "2.0")
        let shown = Date()
        check.markSettled(now: shown)

        let soon = await check.isDue(now: shown.addingTimeInterval(AppUpdateCheck.interval - 1))
        let nextDay = await check.isDue(now: shown.addingTimeInterval(AppUpdateCheck.interval))

        XCTAssertFalse(soon)
        XCTAssertTrue(nextDay)
    }

    func testReadsTheVersionFromTheLookup() {
        let found = Data(#"{"resultCount":1,"results":[{"version":"1.2.4","trackName":"Loam"}]}"#.utf8)
        let missing = Data(#"{"resultCount":0,"results":[]}"#.utf8)

        XCTAssertEqual(AppUpdateCheck.version(fromLookup: found), "1.2.4")
        XCTAssertNil(AppUpdateCheck.version(fromLookup: missing))
    }
}
