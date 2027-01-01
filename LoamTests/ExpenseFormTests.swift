import XCTest
@testable import Loam

@MainActor
final class ExpenseFormTests: LocalStorageTestCase {
    private let receipt = ParsedReceipt(
        merchant: "Lidl", totalMinor: 3000, items: [.init(name: "Bread", amountMinor: 1000), .init(name: "Cheese", amountMinor: 2000)]
    )

    func testAReceiptFillsInAnEmptyForm() {
        let now = Date()
        let yesterday = now.addingTimeInterval(-1 * 86_400)
        var form = ExpenseForm(now: now)
        var dated = receipt
        dated.date = yesterday

        XCTAssertEqual(form.fill(from: dated), 0)

        XCTAssertEqual(form.amountMinor, 3000)
        XCTAssertEqual(form.merchant, "Lidl")
        XCTAssertEqual(form.split.items.map(\.name), ["Bread", "Cheese"])
        XCTAssertTrue(AppPreferences.calendar.isDate(form.spentAt, inSameDayAs: yesterday))
        XCTAssertTrue(form.hasScannedReceipt)
    }

    func testAReceiptKeepsWhatWasTyped() {
        let now = Date()
        let lastWeek = now.addingTimeInterval(-7 * 86_400)
        var form = ExpenseForm(now: now)
        form.amountText = "50"
        form.merchant = "Corner shop"
        form.spentAt = lastWeek
        var dated = receipt
        dated.date = now.addingTimeInterval(-1 * 86_400)

        _ = form.fill(from: dated)

        XCTAssertEqual(form.amountMinor, 5000)
        XCTAssertEqual(form.merchant, "Corner shop")
        XCTAssertEqual(form.spentAt, lastWeek)
    }

    func testTheAmountIsNeverLessThanTheItems() {
        var form = ExpenseForm()
        form.amountText = "5"
        _ = form.fill(from: receipt)
        XCTAssertEqual(form.amountMinor, 3000)
    }

    func testAReceiptNeverMovesTheDateOfAnEdit() {
        let expense = personalExpense(1000, currency: "EUR", spentAt: Date())
        var form = ExpenseForm(editing: expense)
        var dated = receipt
        dated.date = Date().addingTimeInterval(-1 * 86_400)

        _ = form.fill(from: dated)

        XCTAssertEqual(form.spentAt, expense.spentAt)
        XCTAssertEqual(form.currencyCode, "EUR")
    }

    func testMovingTheDatePastTheEndOfRepeatingMovesTheEndToo() {
        let now = Date()
        var form = ExpenseForm(now: now)
        form.repeatSchedule.endDate = now
        let later = now.addingTimeInterval(3 * 86_400)

        form.spentAt = later

        XCTAssertEqual(form.repeatSchedule.endDate, later)
    }
}
