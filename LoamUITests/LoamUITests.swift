import XCTest

/// End-to-end flows in demo mode: no backend, fresh local storage, English UI.
final class LoamUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-resetLocalData", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        // An empty backend URL forces demo mode even in builds configured for staging.
        app.launchEnvironment = ["SUPABASE_URL": "", "SUPABASE_ANON_KEY": ""]
    }

    // MARK: - Flows

    func testAddButtonsStayDisabledUntilThereIsAnAmount() {
        signInToDemo()
        openAddExpense()

        let quickAdd = app.buttons["Add now"]
        let details = app.buttons["Add details"]
        XCTAssertFalse(quickAdd.isEnabled)
        XCTAssertFalse(details.isEnabled)

        typeAmount("0")
        XCTAssertFalse(quickAdd.isEnabled, "A zero amount can be saved")

        typeAmount("5")
        XCTAssertTrue(quickAdd.isEnabled)
        XCTAssertTrue(details.isEnabled)

        quickAdd.tap()
        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))
        assertMonthlyTotal(containing: "5")
    }

    /// Also covers Cancel saving nothing, which the Add tab test only checks from iOS 26.
    func testAddingWithDetailsUsesTheTitle() {
        signInToDemo()
        openAddExpense()
        typeAmount("40")
        cancelButton.tap()
        XCTAssertTrue(app.staticTexts["No expenses this month yet"].waitForExistence(timeout: 5))

        openAddExpense()
        typeAmount("80")
        app.buttons["Add details"].tap()

        let title = app.textFields["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Concert tickets")
        app.navigationBars.buttons["Save"].tap()

        XCTAssertTrue(expenseRow(containing: "Concert tickets").waitForExistence(timeout: 5))
        assertMonthlyTotal(containing: "80")
    }

    /// From iOS 26 the form is its own tab: Cancel returns to the tab it was opened from, Save goes to Expenses,
    /// and each visit starts empty.
    func testAddTabReturnsToTheRightTabAndStartsEmpty() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Add expense is a sheet before iOS 26") }
        signInToDemo()

        tab("Balances").tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5))
        tab("Add expense").tap()
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        typeAmount("40")
        cancelButton.tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5), "Cancel left Balances")

        tab("Add expense").tap()
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Add now"].isEnabled, "The cancelled amount was kept")
        typeAmount("15")
        app.buttons["Add now"].tap()

        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5), "Save didn't land on Expenses")
        assertMonthlyTotal(containing: "15")
    }

    func testAskLoamBarShowsOnlyOnMainScreens() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Ask Loam bar needs iOS 26") }
        signInToDemo()
        let bar = app.buttons["Ask Loam"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing on Expenses")

        app.buttons["Search expenses"].firstMatch.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown over search")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing after closing search")

        tab("Add expense").tap()
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown on the Add expense form")
        cancelButton.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing after closing the form")

        tab("Profile").tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing on Profile")
        app.tapClearOfAskBar(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown on a page opened from Profile")

        // Leaving and returning keeps the page open, so the bar stays away until going back.
        tab("Balances").tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing on Balances")
        tab("Profile").tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown on returning to the page")
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing after going back to Profile")
    }

    func testDemoExpensesSurviveARelaunchAndCanBeDeleted() {
        signInToDemo()
        addExpense(amount: "45")
        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))

        app.terminate()
        app.launchArguments.removeAll { $0 == "-resetLocalData" }
        signInToDemo()

        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))
        assertMonthlyTotal(containing: "45")

        let row = expenseRow(containing: "Groceries")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.alerts["Delete this expense?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Delete"].tap()

        XCTAssertTrue(app.staticTexts["No expenses this month yet"].waitForExistence(timeout: 5))
    }

    func testEveryTabOpensAndSigningOutReturnsToSignIn() {
        signInToDemo()

        tab("Balances").tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5))

        tab("Activity").tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))

        tab("Profile").tap()

        scrollDown(to: signOutButton).tap()
        let confirm = app.sheets.buttons["Sign out"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.buttons["Continue without account (demo)"].waitForExistence(timeout: 5))
    }

    // MARK: - Steps

    private func signInToDemo() {
        app.launch()
        let demo = app.buttons["Continue without account (demo)"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10), "Demo sign-in is missing; is the app in demo mode?")
        demo.tap()
        XCTAssertTrue(addExpenseButton.waitForExistence(timeout: 10))
    }

    private func openAddExpense() {
        addExpenseButton.tap()
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
    }

    /// The floating button, or the empty month's own button while no expenses exist.
    private var addExpenseButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Add expense", "Add an expense"])).firstMatch
    }

    /// "Cancel" before iOS 26; the system close button (×, labelled "Close") from iOS 26.
    private var cancelButton: XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch
    }

    private var amountField: XCUIElement {
        app.textFields["Amount"]
    }

    private func typeAmount(_ text: String) {
        amountField.tap()
        amountField.typeText(text)
    }

    private func addExpense(amount: String) {
        openAddExpense()
        typeAmount(amount)
        app.buttons["Add now"].tap()
        XCTAssertTrue(addExpenseButton.waitForExistence(timeout: 5))
    }

    private func expenseRow(containing text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// The total can update after the new row appears, so this waits for it.
    private func assertMonthlyTotal(containing amount: String, file: StaticString = #filePath, line: UInt = #line) {
        let total = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'You spent' AND label CONTAINS %@", amount))
            .firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5), "The month's total never showed \(amount)", file: file, line: line)
    }

    /// Sign out is the last row of the Profile list, below the fold.
    private var signOutButton: XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Sign out'")).firstMatch
    }

    /// Lists only create rows near the screen, so scroll until the row exists.
    @discardableResult
    private func scrollDown(to element: XCUIElement, maxSwipes: Int = 8) -> XCUIElement {
        var swipes = 0
        while !(element.exists && element.isHittable), swipes < maxSwipes {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(element.isHittable, "Scrolled \(maxSwipes) times without reaching the element")
        return element
    }

    private func tab(_ name: String) -> XCUIElement {
        app.mainTab(name)
    }
}
