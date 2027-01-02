import XCTest

/// Two people against a real backend: one splits an expense, the other accepts it and pays it back. Runs only
/// in the End-to-end workflow, which points the app at a throwaway local Supabase with the two accounts from
/// scripts/screenshots/seed-backend.sh; every other run skips it.
final class EndToEndTests: XCTestCase {
    private var app: XCUIApplication!
    private var backend: (url: String, anonKey: String)!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["E2E_BACKEND_URL"], let anonKey = environment["E2E_BACKEND_ANON_KEY"] else {
            throw XCTSkip("The end-to-end flow only runs in the End-to-end workflow")
        }
        backend = (url, anonKey)
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// CI's log is all that reaches us from a failed run, so each failure also prints what was on screen.
    override func record(_ issue: XCTIssue) {
        if app?.state == .runningForeground {
            print("Screen at failure:\n\(app.debugDescription)")
        }
        super.record(issue)
    }

    func testASplitExpenseIsAcceptedAndRepaid() {
        signIn(as: "Julia")
        addSplitExpense(amount: "90", title: "E2E dinner", with: "Philip")
        openBalances()
        wait(for: element(containing: "awaiting acceptance"), "Julia doesn't see Philip's share as waiting")

        signIn(as: "Philip")
        let accept = app.buttons["Accept"].firstMatch
        wait(for: accept, "The request never reached Philip")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 30), "The request stayed after accepting")

        openBalances()
        wait(for: element(containing: "You owe"), "Accepting created no debt")
        let debt = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Julia")).firstMatch
        // Not a plain "contains 45", which 450 would pass too.
        XCTAssertTrue(debt.label.range(of: "(?<![0-9.,])45(?![0-9.,])", options: .regularExpression) != nil,
                      "Philip's half of 90 is not 45: \(debt.label)")
        debt.tap()
        let record = app.buttons["Record repayment"].firstMatch
        wait(for: record, "Julia's page has no Record repayment button")
        record.tap()
        wait(for: app.navigationBars["Record repayment"], "The repayment sheet never opened")
        confirmRepayment()
        wait(for: element(containing: "All settled up"), "Philip still owes after repaying")

        signIn(as: "Julia")
        openBalances()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Philip")).firstMatch.tap()
        // "All settled up" alone would also show if her balances failed to load, so look for the repayment too.
        wait(for: element(containing: "Paid you"), "Julia doesn't see the repayment")
        wait(for: element(containing: "All settled up"), "Julia still sees a balance")

        // Philip's page stays open under the Balances tab while an expense changes elsewhere.
        addSplitExpense(amount: "20", title: "E2E taxi", with: "Philip")
        openBalances()
        wait(for: element(containing: "Paid you"), "Philip's page didn't stay open")
        wait(for: element(containing: "awaiting acceptance"), "Philip's page kept the old balance")
        checkExpenseDetailsFromBalance()
    }

    // MARK: - Steps

    /// A relaunch always starts signed out, since each test account keeps its own session.
    private func signIn(as name: String) {
        app.terminate()
        app.launchArguments = ["-uiTesting", "-resetLocalData", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        var environment = ["SUPABASE_URL": backend.url, "SUPABASE_ANON_KEY": backend.anonKey, "LOAM_TEST_SUPABASE_URL": backend.url]
        for (persona, suffix) in [("JULIA", "c1"), ("PHILIP", "c2")] {
            environment["LOAM_TEST_\(persona)_USER_ID"] = "00000000-0000-4000-8000-0000000000\(suffix)"
            environment["LOAM_TEST_\(persona)_EMAIL"] = "e2e-\(persona.lowercased())@screenshots.invalid"
            environment["LOAM_TEST_\(persona)_PASSWORD"] = "e2e-\(persona.lowercased())"
        }
        app.launchEnvironment = environment
        app.launch()
        let button = app.buttons["Continue as \(name)"]
        wait(for: button, "No test account button; is the app pointed at the local backend?")
        button.tap()
        XCTAssertTrue(app.waitForMainTabs(firstTabTitle: "Expenses", timeout: 30), "No main tabs after signing in as \(name)")
    }

    private func addSplitExpense(amount: String, title: String, with friend: String) {
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add expense", "Add an expense"])).firstMatch
        wait(for: add, "No way to add an expense")
        add.tap()
        let amountField = app.textFields["Amount"]
        wait(for: amountField, "No amount field")
        amountField.tap()
        amountField.typeText(amount)
        app.buttons["Add details"].tap()
        let titleField = app.textFields["Title"]
        wait(for: titleField, "No title field")
        titleField.tap()
        titleField.typeText(title)

        let people = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "People")).firstMatch
        for _ in 0..<3 where !people.isHittable { app.swipeUp() }
        people.tap()
        let partner = app.buttons[friend].firstMatch
        wait(for: partner, "\(friend) isn't offered to split with")
        partner.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons["Save"].tap()
        wait(for: element(containing: title), "The saved expense never showed")
    }

    private func openBalances() {
        app.mainTab("Balances").tap()
    }

    /// An unanswered purchase in the person's history still opens the owner's regular detail sheet.
    private func checkExpenseDetailsFromBalance() {
        let taxi = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "E2E taxi")).firstMatch
        wait(for: taxi, "The pending expense isn't actionable in Philip's history")
        app.tapClearOfAskBar(taxi)
        let details = app.navigationBars["Details"]
        wait(for: details.buttons["Expense actions"], "The owner's expense actions are missing")
        let share = element(containing: "Your share of")
        wait(for: share, "No share breakdown in the details")
        XCTAssertTrue(share.label.contains("20"), "Opened another expense instead of the 20 taxi ride")
        details.buttons["Close"].tap()
        wait(for: taxi, "Closing details didn't return to Philip's history")
    }

    /// The sheet's button has the same label as the one that opened it, which is now behind the sheet.
    private func confirmRepayment() {
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Record repayment"))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let button = buttons.allElementsBoundByIndex.last(where: { $0.isHittable && $0.isEnabled }) {
                button.tap()
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("The sheet's Record repayment button never became available")
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Generous, since every step goes through a tunnel to the backend on a busy runner.
    private func wait(for element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 30), message, file: file, line: line)
    }
}
