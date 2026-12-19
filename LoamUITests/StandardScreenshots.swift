import XCTest

/// The screens every UI PR shows: each main tab and the add-expense sheet, with the seeded sample data.
/// A PR that names screens in its `Screenshots:` line gets only those, unless the line also says `standard`.
final class StandardScreenshots: ScreenshotTestCase {
    func testMainScreens() throws {
        let names = Self.requestedNames
        try XCTSkipIf(!names.isEmpty && !names.contains("standard"), "Only the requested screens were asked for")
        signIn()
        settle(3)
        try capture("01-home")

        let addExpense = app.buttons["Add expense"].firstMatch
        XCTAssertTrue(addExpense.waitForExistence(timeout: 5), "The Add expense control is missing")
        addExpense.tap()
        XCTAssertTrue(app.textFields["Amount"].waitForExistence(timeout: 5))
        app.textFields["Amount"].tap()
        app.textFields["Amount"].typeText("42")
        try capture("02-add-expense")
        // "Cancel" before iOS 26; the system close button (×, labelled "Close") from iOS 26.
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch.tap()

        tab("Balances").tap()
        settle(2.5)
        try capture("03-balances")

        tab("Activity").tap()
        settle(2)
        try capture("04-activity")

        app.navigationBars.buttons["Close"].firstMatch.tap()
        tab("Profile").tap()
        settle(1.5)
        try capture("05-profile")
    }
}
