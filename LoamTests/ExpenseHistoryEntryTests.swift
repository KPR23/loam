import XCTest
@testable import Loam

final class ExpenseHistoryEntryTests: XCTestCase {
    private let owner = TestUser.alice
    private let friend = TestUser.bob
    private let shareId = UUID()
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func expense(
        status: ExpenseShareStatus = .accepted, viaTrust: Bool = true, respondedAt: TimeInterval = 0
    ) -> ExpenseRecord {
        ExpenseRecord(
            amountMinor: 1000,
            category: .dining,
            paidBy: owner,
            createdBy: owner,
            shares: [
                ExpenseShareRecord(userId: owner, amountMinor: 500),
                ExpenseShareRecord(
                    id: shareId, userId: friend, amountMinor: 500, status: status,
                    respondedAt: start.addingTimeInterval(respondedAt), acceptedViaTrust: viaTrust
                ),
            ]
        )
    }

    private func event(_ kind: ActivityEventKind, at offset: TimeInterval, actor: UUID? = nil) -> ActivityEvent {
        ActivityEvent(
            occurredAt: start.addingTimeInterval(offset), kind: kind, actorId: actor ?? owner, actorName: "A",
            expenseTitle: "Dinner", category: .dining, affectedShareMinor: 500, expenseTotalMinor: 1000, currency: "PLN"
        )
    }

    private func entries(_ events: [ActivityEvent], _ expense: ExpenseRecord) -> [ExpenseHistoryEntry] {
        ExpenseHistoryEntry.entries(events: events, expense: expense)
    }

    private var derived: ExpenseHistoryEntry { .automaticAccept(shareId: shareId, userId: friend, at: start) }

    func testAutomaticAcceptFollowsTheSaveThatCausedIt() {
        let shared = event(.shared, at: 0)
        let edited = event(.edited, at: 60)
        XCTAssertEqual(entries([shared, edited], expense()), [.event(shared), derived, .event(edited)])
    }

    func testAmountChangeMovesTheRowToThatEdit() {
        let shared = event(.shared, at: 0)
        let edited = event(.edited, at: 60)
        XCTAssertEqual(
            entries([shared, edited], expense(respondedAt: 60)),
            [.event(shared), .event(edited), .automaticAccept(shareId: shareId, userId: friend, at: start.addingTimeInterval(60))]
        )
    }

    func testOnlyAcceptedThroughTrustSharesGetARow() {
        let events = [event(.shared, at: 0)]
        XCTAssertEqual(entries(events, expense(viaTrust: false)).count, 1)
        XCTAssertEqual(entries(events, expense(status: .rejected)).count, 1)
    }

    func testRecordedAcceptIsNotRepeated() {
        let events = [event(.shared, at: -60), event(.accepted, at: 0, actor: friend)]
        XCTAssertEqual(entries(events, expense()).count, 2)
    }

    func testAcceptRecordedBeforeAnAmountChangeDoesNotHideTheNewRow() {
        let events = [event(.shared, at: -120), event(.accepted, at: -60, actor: friend), event(.edited, at: 0)]
        XCTAssertEqual(entries(events, expense()).last, derived)
    }

    func testNoRowWithoutHistoryOrBeforeIt() {
        XCTAssertTrue(entries([], expense()).isEmpty)
        XCTAssertEqual(entries([event(.edited, at: 60)], expense()).count, 1)
    }
}
