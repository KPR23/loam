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

    /// CI's log is all that reaches us from a failed run, so each failure also prints what was on screen.
    override func record(_ issue: XCTIssue) {
        if app?.state == .runningForeground {
            print("Screen at failure:\n\(app.debugDescription)")
        }
        super.record(issue)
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

    /// The field redraws after each space, which has lost the letters typed next. Digits, so autocorrect stays out.
    func testTypingSpacesInTheTitleKeepsEveryCharacter() {
        signInToDemo()
        openAddExpense()
        typeAmount("5")
        app.buttons["Add details"].tap()

        let title = app.textFields["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        let typed = String(repeating: "1 2 3 4 5 6 7 8 9 0 ", count: 3) + "1"
        title.typeText(typed)

        XCTAssertEqual(title.value as? String, typed)

        // A pause after a space is when the field redraws it, so typing has to carry on cleanly from there.
        title.typeText(" ")
        Thread.sleep(forTimeInterval: 1)
        title.typeText("2")
        XCTAssertEqual(title.value as? String, typed + " 2")

        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(expenseRow(containing: typed + " 2").waitForExistence(timeout: 5))
    }

    /// The edit form shows the field's own text, so a refused digit left in it would show an amount that isn't saved.
    func testEditingStopsAtTheLargestAmount() {
        signInToDemo()
        addExpense(amount: "45")
        let row = expenseRow(containing: "Groceries")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let actions = app.navigationBars["Details"].buttons["Expense actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()

        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        typeAmount(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "12345678")
        XCTAssertEqual(amountField.value as? String, "1234567")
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

    func testAskLoamKeepsTheKeyboardAfterReturn() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Ask Loam bar needs iOS 26") }
        signInToDemo()
        let bar = app.buttons["Ask Loam AI"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let field = app.textFields["Ask about your spending"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The focus was lost only now and then, so one question proves little.
        for question in ["This month vs last month", "By category", "Biggest expenses"] {
            field.typeText(question + "\n")
            XCTAssertTrue(app.staticTexts[question].firstMatch.waitForExistence(timeout: 5), "\(question) wasn't sent")
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "The keyboard went away after \(question)")
        }

        let newChat = app.buttons["New chat"].firstMatch
        newChat.tap()
        XCTAssertTrue(app.staticTexts["This month vs last month"].firstMatch.waitForNonExistence(timeout: 5), "The conversation is still there")
        XCTAssertFalse(newChat.isEnabled, "There is nothing left to clear")
    }

    func testAskLoamBarShowsWithTheTabBar() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The Ask Loam bar needs iOS 26") }
        signInToDemo()
        let bar = app.buttons["Ask Loam AI"].firstMatch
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
        // Debug builds put Developer first, which can leave a row below the screen, where the list hasn't built it yet.
        let settingsRow = app.buttons["Settings"].firstMatch
        if !settingsRow.waitForExistence(timeout: 2) { app.swipeUp() }
        app.tapClearOfAskBar(settingsRow)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Missing on Settings, which keeps the tab bar")
        app.navigationBars["Settings"].buttons.firstMatch.tap()

        // The Apple Pay pages hide the tab bar, so they hide the Ask Loam bar too.
        let applePayRow = app.buttons["Auto-add Apple Pay payments"].firstMatch
        if !applePayRow.waitForExistence(timeout: 2) { app.swipeDown() }
        XCTAssertTrue(applePayRow.waitForExistence(timeout: 5))
        app.tapClearOfAskBar(applePayRow)
        XCTAssertTrue(app.navigationBars["Apple Pay"].waitForExistence(timeout: 5))
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown on the Apple Pay page, which hides the tab bar")
        app.buttons["Next"].firstMatch.tap()
        app.buttons["Set it up"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["How to set it up"].waitForExistence(timeout: 5))
        XCTAssertFalse(bar.waitForExistence(timeout: 1), "Shown on the second Apple Pay page")

        // A back swipe that is let go early stays on the page, and so does what it hides.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let nearEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: nearEdge, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.navigationBars["How to set it up"].waitForExistence(timeout: 5), "The swipe went back")
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "Shown after a cancelled back swipe")

        app.navigationBars["How to set it up"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Apple Pay"].waitForExistence(timeout: 5))
        XCTAssertFalse(bar.waitForExistence(timeout: 1), "Shown on returning to the first Apple Pay page")
        app.navigationBars["Apple Pay"].buttons.firstMatch.tap()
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
        XCTAssertTrue(app.staticTexts["Delete this expense?"].waitForExistence(timeout: 5))
        app.sheets.buttons["Delete"].firstMatch.tap()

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

    func testTryingLoamWithoutAnAccount() {
        app.launch()
        let tryOut = app.buttons["Try without an account"]
        XCTAssertTrue(tryOut.waitForExistence(timeout: 60), "The sign-in screen doesn't offer the demo")
        tryOut.tap()

        for title in ["Your month at a glance", "Add an expense in seconds", "Your balances and history"] {
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), "The tour doesn't reach “\(title)”")
            app.buttons["Next"].tap()
        }
        let explore = app.buttons["Start exploring"]
        XCTAssertTrue(explore.waitForExistence(timeout: 10))
        explore.tap()

        let dinner = expenseRow(containing: "Dinner out")
        XCTAssertTrue(dinner.waitForExistence(timeout: 10), "The sample month is missing")
        // Depending on the day, the row can sit under the bar at the bottom, which would take the press.
        drag(from: 0.6, to: 0.35)
        dinner.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Edit split"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Delete"].exists, "The demo lets people delete its expenses")
        app.buttons["Edit split"].tap()
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 5))
        cancelButton.tap()
        dinner.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 5))
        app.navigationBars["Details"].buttons["Expense actions"].tap()
        XCTAssertTrue(app.buttons["Edit split"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Delete"].exists, "The demo lets people delete an expense from its details")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        cancelButton.tap()
        // Scrolling shrank the tab bar to the open tab, and a tap on that brings the others back.
        tab("Expenses").tap()
        XCTAssertTrue(tab("Balances").waitForExistence(timeout: 5))
        tab("Balances").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Julia")).firstMatch.waitForExistence(timeout: 5))

        tab("Profile").tap()
        let categories = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Categories")).firstMatch
        XCTAssertTrue(categories.waitForExistence(timeout: 5))
        app.tapClearOfAskBar(categories)
        XCTAssertTrue(app.buttons["Add category"].waitForExistence(timeout: 5), "Loam Pro is locked in the demo")

        app.buttons["Create account"].tap()
        let leave = app.buttons["Leave demo"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        leave.tap()
        XCTAssertTrue(tryOut.waitForExistence(timeout: 10), "Leaving the demo doesn't return to sign-in")
    }

    // MARK: - Steps

    private func signInToDemo() {
        app.launch()
        let demo = app.buttons["Continue without account (demo)"]
        // The first launch on a fresh CI simulator can take over a minute to settle.
        XCTAssertTrue(demo.waitForExistence(timeout: 60), "Demo sign-in is missing; is the app in demo mode?")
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

    /// Drags up or down the middle of the screen, between two fractions of its height.
    private func drag(from start: CGFloat, to end: CGFloat) {
        let point = { self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: $0)) }
        point(start).press(forDuration: 0.1, thenDragTo: point(end))
    }

    private func tab(_ name: String) -> XCUIElement {
        app.mainTab(name)
    }
}
