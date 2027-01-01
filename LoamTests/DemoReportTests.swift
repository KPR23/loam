import XCTest
@testable import Loam

/// Counting people who try the demo: once each, without anything that says who they are.
@MainActor
final class DemoReportTests: XCTestCase {
    private let domain = "app.loam.tests.demo-report"
    private var defaults: UserDefaults!
    private var sent: [DemoCount] = []
    private var isOnline = true
    private let signInDate = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: domain)
        defaults.removePersistentDomain(forName: domain)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: domain)
    }

    /// A new one reads what the last one saved, like a relaunch.
    private func launch() -> DemoReport {
        DemoReport(defaults: defaults) { count in
            guard self.isOnline else { return false }
            self.sent.append(count)
            return true
        }
    }

    func testTheDemoAndTheSignInAfterItCountOnce() async {
        let report = launch()
        report.started()
        report.started()
        await report.sending?.value
        XCTAssertEqual(sent.map(\.event), ["demo started"])

        let relaunched = launch()
        relaunched.started()
        relaunched.signedIn(createdAt: signInDate, at: signInDate.addingTimeInterval(1), fromDemo: false)
        relaunched.signedIn(createdAt: signInDate, at: signInDate.addingTimeInterval(1), fromDemo: false)
        await relaunched.sending?.value
        XCTAssertEqual(sent.map(\.event), ["demo started", "demo converted"])
        XCTAssertEqual(sent.last?.properties, ["new_account": true, "from_demo": false])
    }

    func testSigningInWithoutTheDemoCountsNothing() async {
        let report = launch()
        report.signedIn(createdAt: signInDate, at: signInDate, fromDemo: false)
        await report.sending?.value
        XCTAssertEqual(sent, [])
        XCTAssertNil(report.takeSummary())
    }

    func testReturningToAnOldAccountIsNotANewOne() async {
        let report = launch()
        report.started()
        report.signedIn(createdAt: signInDate.addingTimeInterval(-86_400), at: signInDate, fromDemo: true)
        await report.sending?.value
        XCTAssertEqual(sent.last?.properties, ["new_account": false, "from_demo": true])
    }

    func testACountMadeOfflineIsSentAtTheNextLaunch() async {
        isOnline = false
        let offline = launch()
        offline.started()
        await offline.sending?.value
        XCTAssertEqual(sent, [])

        isOnline = true
        let relaunched = launch()
        relaunched.sendWaiting()
        relaunched.sendWaiting()
        await relaunched.sending?.value
        XCTAssertEqual(sent.map(\.event), ["demo started"])
    }

    func testACountSaysNothingAboutWhoItWas() throws {
        let count = DemoCount(id: UUID(), event: "demo started", properties: [:], date: signInDate)
        let body = count.body(projectToken: "token")
        XCTAssertEqual(body.keys.sorted(), ["api_key", "distinct_id", "event", "properties", "timestamp", "uuid"])
        XCTAssertEqual(body["distinct_id"] as? String, count.id.uuidString.lowercased(), "Not a one-time ID")
        XCTAssertEqual(body["properties"] as? [String: Bool], ["$process_person_profile": false, "$geoip_disable": true])
        XCTAssertEqual(body["timestamp"] as? String, "2027-01-15T00:00:00Z", "The exact time can be matched to a sign-in")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
    }

    func testTheSummaryIsHandedOverOnce() async {
        let report = launch()
        report.started()
        report.reached(.balances)
        report.reached(.month)
        report.addedExpense()
        await report.sending?.value

        let summary = launch().takeSummary()
        XCTAssertEqual(summary?.name, "demo tried")
        XCTAssertEqual(summary?.properties?["tour_step"] as? Int, 3)
        XCTAssertEqual(summary?.properties?["added_expense"] as? Bool, true)
        XCTAssertNil(launch().takeSummary())
    }
}
