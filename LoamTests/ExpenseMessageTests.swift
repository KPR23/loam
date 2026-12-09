import XCTest
@testable import Loam

final class ExpenseMessageTests: XCTestCase {
    private let me = UUID()
    private let friend = UUID()
    private let stranger = UUID()

    private func expense(
        createdBy: UUID? = nil,
        paidBy: UUID? = nil,
        refunded: Bool = false,
        shares: [SharedExpenseSummary.Share]? = nil
    ) -> SharedExpenseSummary {
        SharedExpenseSummary(
            id: UUID(), title: "Zakupy", merchant: "Biedronka", amountMinor: 4_000, currency: "PLN",
            spentAt: "2026-12-01", paidBy: paidBy ?? friend, createdBy: createdBy ?? friend, isRefunded: refunded,
            shares: shares ?? [
                .init(userId: friend, amountMinor: 2_000, status: .accepted),
                .init(userId: me, amountMinor: 2_000, status: .pending),
            ]
        )
    }

    // MARK: Link

    func testLinkCarriesOnlyTheExpenseId() throws {
        let id = UUID()
        let url = ExpenseMessageLink.url(expenseId: id)

        XCTAssertEqual(url.absoluteString, "https://kpr23.github.io/loam/expense/?id=\(id.uuidString.lowercased())")
        XCTAssertEqual(ExpenseMessageLink.expenseId(from: url), id)
        XCTAssertLessThan(url.absoluteString.utf8.count, 200)
    }

    func testLinkIgnoresOtherAddresses() {
        let id = UUID().uuidString
        for address in [
            "https://example.com/loam/expense/?id=\(id)",
            "http://kpr23.github.io/loam/expense/?id=\(id)",
            "https://kpr23.github.io/loam/privacy/?id=\(id)",
            "https://kpr23.github.io/loam/expense/?id=not-a-uuid",
            "https://kpr23.github.io/loam/expense/",
        ] {
            XCTAssertNil(ExpenseMessageLink.expenseId(from: URL(string: address)), address)
        }
        XCTAssertNil(ExpenseMessageLink.expenseId(from: nil))
    }

    func testLinkReadsAnyCaseAndExtraParameters() {
        let id = UUID()
        let url = URL(string: "https://kpr23.github.io/loam/expense/?x=1&id=\(id.uuidString)")
        XCTAssertEqual(ExpenseMessageLink.expenseId(from: url), id)
    }

    // MARK: Card state

    func testPendingShareAwaitsAnAnswer() {
        XCTAssertEqual(expense().cardState(for: me), .awaitingAnswer)
    }

    func testAnsweredSharesShowTheAnswer() {
        let accepted = expense(shares: [.init(userId: me, amountMinor: 1_000, status: .accepted)])
        let rejected = expense(shares: [.init(userId: me, amountMinor: 1_000, status: .rejected)])
        XCTAssertEqual(accepted.cardState(for: me), .accepted)
        XCTAssertEqual(rejected.cardState(for: me), .rejected)
    }

    func testPeopleOutsideTheExpenseAreTurnedAway() {
        XCTAssertEqual(expense().cardState(for: stranger), .notForYou)
        XCTAssertEqual(ExpenseCardState.state(of: nil, for: me), .notForYou)
    }

    func testWhoMadeOrPaidItSeesItsOwn() {
        let mine = expense(createdBy: me, paidBy: me, shares: [.init(userId: friend, amountMinor: 1_000, status: .pending)])
        XCTAssertEqual(mine.cardState(for: me), .yours)
        let paidByMe = expense(createdBy: friend, paidBy: me, shares: [.init(userId: friend, amountMinor: 1_000, status: .accepted)])
        XCTAssertEqual(paidByMe.cardState(for: me), .yours)
    }

    func testRefundedExpenseStaysClosedToAnswers() {
        XCTAssertEqual(expense(refunded: true).cardState(for: me), .refunded)
        XCTAssertEqual(expense(refunded: true).cardState(for: stranger), .notForYou)
    }

    // MARK: Sending

    func testOnlyExpensesSharedWithSomeoneCanBeSent() {
        let shared = expense(createdBy: me, paidBy: me)
        let alone = expense(createdBy: me, paidBy: me, shares: [.init(userId: me, amountMinor: 4_000, status: .accepted)])
        let someoneElses = expense()
        XCTAssertTrue(shared.canBeSent(by: me))
        XCTAssertFalse(alone.canBeSent(by: me))
        XCTAssertFalse(someoneElses.canBeSent(by: stranger))
        XCTAssertFalse(expense(createdBy: me, paidBy: me, refunded: true).canBeSent(by: me))
    }

    func testCreatorWithAnAcceptedShareOfTheirOwnSeesTheirExpense() {
        let own = expense(createdBy: me, paidBy: me, shares: [
            .init(userId: me, amountMinor: 4_000, status: .accepted),
            .init(userId: stranger, amountMinor: 4_000, status: .pending),
        ])
        XCTAssertEqual(own.cardState(for: me), .yours)
    }

    func testOlderSplitStaysSendableAmongNewerPersonalExpenses() {
        // The backend filters before it limits; this is the client's own check on what comes back.
        let personal = (0..<40).map { _ in
            expense(createdBy: me, paidBy: me, shares: [.init(userId: me, amountMinor: 4_000, status: .accepted)])
        }
        let split = expense(createdBy: me, paidBy: me)
        let sendable = (personal + [split]).filter { $0.canBeSent(by: me) }
        XCTAssertEqual(sendable.map(\.id), [split.id])
    }

    func testTitleFallsBackToTheMerchant() {
        var summary = expense()
        XCTAssertEqual(summary.displayTitle, "Zakupy")
        summary.title = "  "
        XCTAssertEqual(summary.displayTitle, "Biedronka")
        summary.merchant = nil
        XCTAssertNil(summary.displayTitle)
    }

    // MARK: Bubble

    func testAnswersBecomeBubbleStatuses() {
        XCTAssertEqual(ExpenseBubbleStatus(answer: .accept), .accepted)
        XCTAssertEqual(ExpenseBubbleStatus(answer: .acceptWithTrust), .accepted)
        XCTAssertEqual(ExpenseBubbleStatus(answer: .reject), .rejected)
    }
}
