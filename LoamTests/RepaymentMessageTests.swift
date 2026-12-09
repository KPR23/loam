import XCTest
@testable import Loam

final class RepaymentMessageTests: XCTestCase {
    private let payer = UUID()
    private let receiver = UUID()
    private let stranger = UUID()

    private func repayment(reversed: Bool = false) -> RepaymentSummary {
        RepaymentSummary(
            id: UUID(), fromUser: payer, toUser: receiver, amountMinor: 4_210, currency: "PLN",
            paidAt: "2026-12-01", isReversed: reversed
        )
    }

    func testLinkCarriesOnlyTheRepaymentId() throws {
        let id = UUID()
        let url = RepaymentMessageLink.url(repaymentId: id)
        XCTAssertEqual(url.absoluteString, "https://kpr23.github.io/loam/repayment/?id=\(id.uuidString.lowercased())")
        XCTAssertEqual(RepaymentMessageLink.repaymentId(from: url), id)
    }

    func testOtherLinksAreNotRepayments() {
        let id = UUID().uuidString
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: nil))
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: URL(string: "http://kpr23.github.io/loam/repayment/?id=\(id)")))
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: URL(string: "https://example.com/loam/repayment/?id=\(id)")))
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: URL(string: "https://kpr23.github.io/loam/repayment/?id=nope")))
        // An expense bubble is not a repayment bubble, and the other way round.
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: ExpenseMessageLink.url(expenseId: UUID())))
        XCTAssertNil(ExpenseMessageLink.expenseId(from: RepaymentMessageLink.url(repaymentId: UUID())))
    }

    func testBothSidesSeeTheirPartOfIt() {
        XCTAssertEqual(repayment().cardState(for: payer), .paidByYou)
        XCTAssertEqual(repayment().cardState(for: receiver), .paidToYou)
        XCTAssertEqual(repayment().counterparty(of: payer), receiver)
        XCTAssertEqual(repayment().counterparty(of: receiver), payer)
    }

    func testStrangersAndMissingRepaymentsAreNotForYou() {
        XCTAssertEqual(repayment().cardState(for: stranger), .notForYou)
        XCTAssertEqual(RepaymentCardState.state(of: nil, for: payer), .notForYou)
    }

    func testReversedRepaymentSaysSoToBothSides() {
        XCTAssertEqual(repayment(reversed: true).cardState(for: payer), .reversed)
        XCTAssertEqual(repayment(reversed: true).cardState(for: receiver), .reversed)
        XCTAssertEqual(repayment(reversed: true).cardState(for: stranger), .notForYou)
    }
}
