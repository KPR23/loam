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
        XCTAssertTrue(monthlyTotal(containing: "5").exists)
    }

    func testAddingWithDetailsUsesTheTitle() {
        signInToDemo()
        openAddExpense()
        typeAmount("80")
        app.buttons["Add details"].tap()

        let title = app.textFields["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Concert tickets")
        app.navigationBars.buttons["Save"].tap()

        XCTAssertTrue(expenseRow(containing: "Concert tickets").waitForExistence(timeout: 5))
        XCTAssertTrue(monthlyTotal(containing: "80").exists)
    }

    func testCancellingAddSavesNothing() {
        signInToDemo()
        openAddExpense()
        typeAmount("40")
        cancelButton.tap()

        XCTAssertTrue(app.staticTexts["No expenses this month yet"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(monthlyTotal(containing: "15").exists)
    }

    func testDemoExpensesSurviveARelaunchAndCanBeDeleted() {
        signInToDemo()
        addExpense(amount: "45")
        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))

        app.terminate()
        app.launchArguments.removeAll { $0 == "-resetLocalData" }
        signInToDemo()

        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))
        XCTAssertTrue(monthlyTotal(containing: "45").exists)

        let row = expenseRow(containing: "Groceries")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.alerts["Delete this expense?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Delete"].tap()

        XCTAssertTrue(app.staticTexts["No expenses this month yet"].waitForExistence(timeout: 5))
    }

    func testEditingReceiptItemKeepsTheSplitSheetOpen() {
        app.launchArguments.append("-seedItemSplit")
        signInToDemo()

        let lunch = expenseRow(containing: "Lunch at Lido")
        XCTAssertTrue(lunch.waitForExistence(timeout: 5))
        lunch.tap()

        let actions = app.buttons["Expense actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        let editSplit = app.buttons["Edit split"].firstMatch
        XCTAssertTrue(editSplit.waitForExistence(timeout: 5))
        editSplit.tap()

        let split = app.navigationBars["Edit split"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        let water = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Sparkling water")).firstMatch
        scrollDown(to: water).tap()

        let editor = app.navigationBars["Edit item"]
        let sharing = app.staticTexts["Who shared it?"]
        let itemForm = app.scrollViews.containing(.staticText, identifier: "Who shared it?").firstMatch
        let everyone = itemForm.buttons["Everyone"]
        XCTAssertTrue(sharing.waitForExistence(timeout: 5))
        XCTAssertTrue(itemSharePreview("59 zł → 59 zł").exists, app.debugDescription)
        everyone.tap()
        XCTAssertTrue(itemSharePreview("59 zł → 63 zł").waitForExistence(timeout: 5))
        editor.buttons["Close"].tap()

        XCTAssertTrue(split.waitForExistence(timeout: 5))
        scrollDown(to: water).tap()
        XCTAssertTrue(sharing.waitForExistence(timeout: 5))
        XCTAssertTrue(itemSharePreview("59 zł → 59 zł").exists, "Closing the item editor changed the draft")

        everyone.tap()
        editor.buttons["Save"].tap()
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        XCTAssertTrue(scrollDown(to: water).label.contains("Everyone"))

        split.buttons["Save"].tap()
        let details = app.navigationBars["Expense"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["63 zł"].firstMatch.waitForExistence(timeout: 5))
    }

    func testSpendingViewsKeepTheSameTotal() {
        signInToDemo()
        addExpense(amount: "162")
        let lens = app.buttons["spendingLens"]
        XCTAssertTrue(lens.waitForExistence(timeout: 5))
        lens.tap()
        app.buttons["Pace"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Choose a day"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(monthlyTotal(containing: "162").exists)
        lens.tap()
        app.buttons["Simple view"].firstMatch.tap()
        XCTAssertFalse(app.buttons["Choose a day"].firstMatch.exists)
        XCTAssertTrue(monthlyTotal(containing: "162").exists)
    }

    func testPaymentBreakdownFiltersReceiptsWithoutChangingSpending() {
        app.launchArguments.append("-seedItemSplit")
        signInToDemo()
        addExpense(amount: "162")

        let lens = app.buttons["spendingLens"]
        lens.tap()
        app.buttons["Payments"].tap()

        let othersShares = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Others’ shares"))
            .firstMatch
        XCTAssertTrue(scrollDown(to: othersShares).isHittable)
        XCTAssertTrue(othersShares.label.contains("103"))
        othersShares.tap()

        let clearFilter = app.buttons["clearSpendingFilter"]
        XCTAssertTrue(clearFilter.waitForExistence(timeout: 5))
        XCTAssertTrue(clearFilter.label.contains("103"))
        XCTAssertTrue(monthlyTotal(containing: "221").exists)
        XCTAssertTrue(expenseRow(containing: "Lunch at Lido").exists)
        XCTAssertFalse(expenseRow(containing: "Groceries").exists)

        scrollDown(to: clearFilter).tap()
        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))
        XCTAssertTrue(monthlyTotal(containing: "221").exists)
    }

    func testPartialRepaymentReplacesThePrefilledAmountAndKeepsSpending() {
        app.launchArguments.append("-seedItemSplit")
        signInToDemo()
        tab("Balances").tap()

        let balanceRow = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "59 zł")).firstMatch
        XCTAssertTrue(balanceRow.waitForExistence(timeout: 5))
        balanceRow.tap()
        let record = app.buttons["Record repayment"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()

        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(cancelButton.isHittable)
        amountField.typeText("60")
        let overpayment = app.staticTexts["That’s more than they owe you"]
        XCTAssertTrue(overpayment.waitForExistence(timeout: 5))

        let delete = XCUIKeyboardKey.delete.rawValue
        amountField.typeText(delete + delete + "12.5")
        XCTAssertFalse(overpayment.exists)
        let submit = app.buttons["submitRepayment"]
        XCTAssertTrue(submit.isEnabled)
        submit.tap()

        let remaining = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "46.50 zł")).firstMatch
        XCTAssertTrue(remaining.waitForExistence(timeout: 5))
        tab("Home").tap()
        XCTAssertTrue(monthlyTotal(containing: "59").waitForExistence(timeout: 5))
    }

    func testEveryTabOpens() {
        signInToDemo()

        tab("Balances").tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5))

        tab("Activity").tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))

        app.navigationBars.buttons["Close"].firstMatch.tap()
        tab("Profile").tap()
        XCTAssertTrue(scrollDown(to: signOutButton).exists)
    }

    func testSigningOutReturnsToSignIn() {
        signInToDemo()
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

    private func itemSharePreview(_ amounts: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value == %@", amounts, amounts))
            .firstMatch
    }

    private func monthlyTotal(containing amount: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'You spent' AND label CONTAINS %@", amount))
            .firstMatch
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
