import CoreSpotlight
import XCTest
@testable import Loam

@MainActor
final class ExpenseSpotlightTests: XCTestCase {
    private let me = TestUser.bob
    private let friend = TestUser.alice
    private let polish = Locale(identifier: "pl_PL")

    private func personal(title: String? = nil, merchant: String? = nil, note: String? = nil) -> ExpenseRecord {
        ExpenseRecord(
            amountMinor: 4520,
            category: .groceries,
            title: title,
            merchant: merchant,
            note: note,
            paidBy: me,
            createdBy: me,
            shares: [ExpenseShareRecord(userId: me, amountMinor: 4520)]
        )
    }

    func testItemUsesTheExpenseIdAndTheMonthsDomain() {
        let expense = personal(merchant: "Biedronka")
        let domain = ExpenseSpotlight.domain(userId: me, period: .month(year: 2026, month: 12))
        let item = ExpenseSpotlight.item(for: expense, userId: me, domain: domain)
        XCTAssertEqual(item.uniqueIdentifier, expense.id.uuidString)
        XCTAssertEqual(item.domainIdentifier, domain)
        XCTAssertEqual(item.attributeSet.title, "Biedronka")
        XCTAssertNotEqual(domain, ExpenseSpotlight.domain(userId: me, period: .month(year: 2026, month: 11)))
        XCTAssertNotEqual(domain, ExpenseSpotlight.domain(userId: friend, period: .month(year: 2026, month: 12)))
    }

    func testDetailsShowShopAmountAndCategory() {
        let details = ExpenseSpotlight.details(
            of: personal(title: "Zakupy", merchant: "Biedronka"), userId: me, locale: polish
        )
        XCTAssertTrue(details.hasPrefix("Biedronka · 45,20 zł · "), details)
    }

    func testDetailsShowOnlyThePersonsShareOfASharedExpense() {
        let shared = ExpenseRecord(
            amountMinor: 3000,
            category: .dining,
            title: "Pizza",
            paidBy: friend,
            createdBy: friend,
            shares: [
                ExpenseShareRecord(userId: friend, amountMinor: 1000),
                ExpenseShareRecord(userId: me, amountMinor: 2000),
            ]
        )
        XCTAssertTrue(ExpenseSpotlight.details(of: shared, userId: me, locale: polish).contains("20 zł"))
        XCTAssertTrue(ExpenseSpotlight.details(of: shared, userId: friend, locale: polish).contains("10 zł"))
    }

    func testItemLeavesTheNoteOut() {
        let expense = personal(title: "Kawa", merchant: "Cafe", note: "zielony słoń")
        let item = ExpenseSpotlight.item(for: expense, userId: me, domain: "d")
        XCTAssertNil(item.attributeSet.textContent)
        XCTAssertFalse((item.attributeSet.keywords ?? []).contains { $0.contains("zielony") })
        XCTAssertFalse((item.attributeSet.contentDescription ?? "").contains("zielony"))
    }

    func testKeywordsDropRepeatsAndBlanks() {
        let expense = personal(title: "Biedronka", merchant: " biedronka ", note: "x")
        let keywords = ExpenseSpotlight.keywords(of: expense, userId: me)
        XCTAssertEqual(keywords.filter { $0.lowercased() == "biedronka" }.count, 1)
        XCTAssertFalse(keywords.contains(""))
        XCTAssertEqual(Set(keywords.map { $0.lowercased() }), ["biedronka"], "only title and shop are searchable")
    }

    func testExpensesWaitingOnAnAnswerAreNotIndexed() {
        let pending = ExpenseRecord(
            amountMinor: 1000,
            category: .other,
            title: "Taxi",
            paidBy: friend,
            createdBy: friend,
            shares: [
                ExpenseShareRecord(userId: friend, amountMinor: 500),
                ExpenseShareRecord(userId: me, amountMinor: 500, status: .pending),
            ]
        )
        let own = personal(title: "Kawa")
        let listed = ExpenseSpotlight.indexable([pending, own], userId: me)
        XCTAssertEqual(listed.map(\.id), [own.id])
    }

    func testTappedResultGivesBackTheExpenseId() {
        let id = UUID()
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: id.uuidString]
        XCTAssertEqual(ExpenseSpotlight.expenseId(from: activity), id)

        activity.userInfo = [CSSearchableItemActivityIdentifier: "not an id"]
        XCTAssertNil(ExpenseSpotlight.expenseId(from: activity))
        XCTAssertNil(ExpenseSpotlight.expenseId(from: NSUserActivity(activityType: "other")))
    }
}
