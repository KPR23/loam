import XCTest
@testable import Loam

final class ReviewPromptTests: XCTestCase {
    private let domain = "app.loam.tests.review-prompt"
    private var defaults: UserDefaults!
    private var prompt: ReviewPrompt!
    private let installed = Date(timeIntervalSince1970: 1_800_000_000)
    private var afterWaiting: Date { installed.addingTimeInterval(4 * 86_400) }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: domain)
        defaults.removePersistentDomain(forName: domain)
        prompt = ReviewPrompt(defaults: defaults)
        prompt.recordLaunch(now: installed)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    private func saveExpenses(_ count: Int) {
        for _ in 0..<count { prompt.record(.expenseSaved) }
    }

    func testNothingHappenedYetMeansNoAsk() {
        XCTAssertFalse(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
    }

    func testTenSavedExpensesAsk() {
        saveExpenses(9)
        XCTAssertFalse(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
        saveExpenses(1)
        XCTAssertTrue(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
    }

    func testARepaymentAsksRightAway() {
        prompt.record(.repaymentRecorded)
        XCTAssertTrue(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
    }

    func testNewInstallsWaitAFewDays() {
        prompt.record(.repaymentRecorded)
        XCTAssertFalse(prompt.shouldAsk(version: "1.2.2", now: installed.addingTimeInterval(2 * 86_400)))
        XCTAssertTrue(prompt.shouldAsk(version: "1.2.2", now: installed.addingTimeInterval(3 * 86_400)))
    }

    func testTheFirstLaunchDateIsNotOverwritten() {
        prompt.recordLaunch(now: afterWaiting)
        prompt.record(.repaymentRecorded)
        XCTAssertTrue(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
    }

    func testAsksOncePerVersion() {
        prompt.record(.repaymentRecorded)
        prompt.markAsked(version: "1.2.2")
        XCTAssertFalse(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
        XCTAssertTrue(prompt.shouldAsk(version: "1.3.0", now: afterWaiting))
    }

    func testStaysQuietAfterAnError() {
        prompt.record(.repaymentRecorded)
        prompt.recordError(now: afterWaiting.addingTimeInterval(-60))
        XCTAssertFalse(prompt.shouldAsk(version: "1.2.2", now: afterWaiting))
        XCTAssertTrue(prompt.shouldAsk(version: "1.2.2", now: afterWaiting.addingTimeInterval(ReviewPrompt.quietAfterError)))
    }
}
