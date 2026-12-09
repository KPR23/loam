import XCTest
@testable import Loam

final class OnboardingTrackingTests: XCTestCase {
    private let domain = "app.loam.tests.first-steps"
    private var defaults: UserDefaults!
    private let account = UUID()

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: domain)
        defaults.removePersistentDomain(forName: domain)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    func testFirstStepsStartOpenAndTickOffPerAccount() {
        var progress = FirstStepsProgress(accountId: account, defaults: defaults)
        XCTAssertFalse(progress.isDone(.addExpense))
        XCTAssertFalse(progress.isComplete)

        progress.complete(.addExpense, for: account, defaults: defaults)

        XCTAssertTrue(FirstStepsProgress(accountId: account, defaults: defaults).isDone(.addExpense))
        XCTAssertFalse(FirstStepsProgress(accountId: UUID(), defaults: defaults).isDone(.addExpense))
    }

    func testFirstStepsCompleteWhenEveryStepIsDone() {
        var progress = FirstStepsProgress(accountId: account, defaults: defaults)
        for step in FirstStepsProgress.Step.allCases { progress.complete(step, for: account, defaults: defaults) }
        XCTAssertTrue(progress.isComplete)
    }

    func testDismissingSticksForTheAccount() {
        var progress = FirstStepsProgress(accountId: account, defaults: defaults)
        progress.dismiss(for: account, defaults: defaults)
        XCTAssertTrue(FirstStepsProgress(accountId: account, defaults: defaults).isDismissed)
        XCTAssertFalse(FirstStepsProgress(accountId: UUID(), defaults: defaults).isDismissed)
    }

    func testEventsCarryOnlyTheDocumentedProperties() {
        XCTAssertEqual(ProductEvent.onboardingPageViewed(page: "month", position: 2, secondsIn: 7).name, "onboarding page viewed")
        XCTAssertEqual(ProductEvent.onboardingPageViewed(page: "month", position: 2, secondsIn: 7).properties?.keys.sorted(), ["page", "position", "seconds_in"])
        XCTAssertEqual(ProductEvent.onboardingSkipped(fromPage: "welcome").properties?.keys.sorted(), ["from_page"])
        XCTAssertEqual(ProductEvent.paywallViewed(source: "profile_upgrade").properties?.keys.sorted(), ["source"])
        XCTAssertEqual(ProductEvent.paywallDismissed(source: "profile_upgrade").name, "paywall dismissed")
        XCTAssertNil(ProductEvent.inviteCreated.properties)
    }

    func testFirstExpenseOmitsHoursForInstallsWithoutATimer() {
        let without = ProductEvent.firstExpenseCreated(shared: false, source: .app, hoursSinceInstall: nil).properties
        XCTAssertNil(without?["hours_since_install"])
        let with = ProductEvent.firstExpenseCreated(shared: true, source: .siri, hoursSinceInstall: 5).properties
        XCTAssertEqual(with?["hours_since_install"] as? Int, 5)
        XCTAssertEqual(with?["source"] as? String, "siri")
    }
}
