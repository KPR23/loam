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

    func testExpenseSheetReturnsToTheRightTabAndStartsEmpty() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Only the Add tab opens the form from other tabs") }
        signInToDemo()

        tab("Balances").tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5))
        openAddExpense()
        XCTAssertTrue(app.navigationBars.buttons["Scan receipt"].exists)
        typeAmount("40")
        cancelButton.tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5), "Cancel left Balances")

        openAddExpense()
        XCTAssertFalse(app.buttons["Add now"].isEnabled, "The cancelled amount was kept")
        typeAmount("15")
        app.buttons["Add now"].tap()

        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5), "Save didn't land on Expenses")
        XCTAssertTrue(monthlyTotal(containing: "15").exists)
    }

    func testAddMenuRecordsARepaymentFromActivity() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Add tab needs iOS 26") }
        signInToDemo()
        tab("Activity").tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))

        addMenuButton.tap()
        XCTAssertTrue(app.buttons["Scan receipt"].waitForExistence(timeout: 5))
        app.buttons["Record repayment"].tap()
        XCTAssertTrue(app.staticTexts["Nothing left to settle"].waitForExistence(timeout: 5))
        cancelButton.tap()

        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Scan receipt"].exists)
    }

    #if targetEnvironment(simulator)
    func testScanReceiptOpensPhotoPickerFromProfile() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Add tab needs iOS 26") }
        signInToDemo()
        tab("Profile").tap()
        addMenuButton.tap()
        let scanReceipt = app.buttons["Scan receipt"]
        XCTAssertTrue(scanReceipt.waitForExistence(timeout: 5))
        scanReceipt.tap()

        // The simulator has no document camera, so the shortcut should go straight to Photos.
        let photos = app.descendants(matching: .any)["Photos"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 8), app.debugDescription)
    }
    #endif

    /// The menu can be opened again after it was dismissed without a choice.
    func testAddMenuOpensAgainAfterBeingDismissed() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Add tab needs iOS 26") }
        signInToDemo()

        addMenuButton.tap()
        XCTAssertTrue(app.buttons["Record repayment"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["Record repayment"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No expenses this month yet"].exists, "The Add tab was selected")

        openAddExpense()
    }

    /// Before iOS 26 the menu hangs from Home's button, which a past month always shows.
    func testHomeAddMenuBeforeTheAddTab() throws {
        if #available(iOS 26.0, *) { throw XCTSkip("Adding has its own tab from iOS 26") }
        signInToDemo()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Selected month")).firstMatch.tap()
        let year = app.pickerWheels.element(boundBy: 1)
        XCTAssertTrue(year.waitForExistence(timeout: 5))
        year.adjust(toPickerWheelValue: String(Calendar.current.component(.year, from: Date()) - 1))
        app.buttons["Done"].tap()
        XCTAssertTrue(addMenuButton.waitForExistence(timeout: 8))
        // A tap while the month picker is still leaving is lost.
        XCTAssertTrue(year.waitForNonExistence(timeout: 5))

        addMenuButton.tap()
        XCTAssertTrue(app.buttons["Scan receipt"].waitForExistence(timeout: 5))
        app.buttons["Record repayment"].tap()
        XCTAssertTrue(app.staticTexts["Nothing left to settle"].waitForExistence(timeout: 5))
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

    func testEveryTabOpens() {
        signInToDemo()

        tab("Balances").tap()
        XCTAssertTrue(app.staticTexts["No balances yet"].waitForExistence(timeout: 5))

        tab("Activity").tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))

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
        XCTAssertTrue(app.tabBars.buttons.firstMatch.waitForExistence(timeout: 10))
    }

    private func openAddExpense() {
        if addMenuButton.waitForExistence(timeout: 2) {
            addMenuButton.tap()
            let addExpense = app.buttons["Add expense"]
            XCTAssertTrue(addExpense.waitForExistence(timeout: 5))
            addExpense.tap()
        } else {
            // Before iOS 26 an empty month has only its own button.
            app.buttons["Add an expense"].tap()
        }
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
    }

    /// The tab at the end of the tab bar from iOS 26, and Home's button before it.
    private var addMenuButton: XCUIElement {
        if #available(iOS 26.0, *) { return app.tabBars.buttons["Add"] }
        return app.buttons["Add"]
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
        XCTAssertTrue(expenseRow(containing: "Groceries").waitForExistence(timeout: 5))
    }

    private func expenseRow(containing text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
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
        app.tabBars.buttons[name].firstMatch
    }
}
