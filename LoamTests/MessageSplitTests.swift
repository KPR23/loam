import XCTest
@testable import Loam

final class MessageSplitTests: XCTestCase {
    private let me = UUID()
    private let friend = UUID()
    private let other = UUID()

    private func split(_ minor: Int, _ friends: Set<UUID>, currency: String = "PLN") -> MessageSplit? {
        MessageSplit(id: UUID(), owner: me, friends: friends, money: Money(amountMinor: minor, currencyCode: currency),
                     title: " Dinner ", category: .dining, date: Date())
    }

    func testEqualSplitSendsExactSharesAndNoConsent() throws {
        let bill = try XCTUnwrap(split(1001, [friend, other]))
        XCTAssertEqual(bill.shares.first { $0.userId == me }?.amountMinor, 335)
        XCTAssertEqual(bill.shares.first { $0.userId == friend }?.amountMinor, 333)
        XCTAssertEqual(bill.shares.reduce(0) { $0 + $1.amountMinor }, 1001)
        let data = try JSONEncoder().encode(bill)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(row["paid_by"] as? String, me.uuidString)
        XCTAssertEqual(row["title"] as? String, "Dinner")
        XCTAssertEqual(row["category"] as? String, "dining")
        XCTAssertEqual(row["amount_minor"] as? Int, 1001)
        let shares = try XCTUnwrap(row["shares"] as? [[String: Any]])
        XCTAssertTrue(shares.allSatisfy { Set($0.keys) == ["user_id", "amount_minor"] })
    }

    func testSplitRespectsDatabaseBoundsAndRequiresPositiveShares() {
        XCTAssertNil(split(100, []))
        XCTAssertNil(split(100, [me]))
        XCTAssertNil(split(2, [friend, other]))
        XCTAssertNil(split(100, [friend], currency: "GBP"))
        XCTAssertNil(split(Int(Int32.max) + 1, [friend]))
        XCTAssertNil(split(100, Set((0..<9).map { _ in UUID() })))
        XCTAssertNotNil(split(100, Set((0..<8).map { _ in UUID() })))
    }

    func testRetryConfirmsOnlyTheOriginalSplitEvenWhenSomeoneAlreadyAnswered() throws {
        let bill = try XCTUnwrap(split(1001, [friend, other]))
        var saved = SharedExpenseSummary(
            id: bill.id, title: bill.title, amountMinor: bill.amountMinor, currency: bill.currency,
            spentAt: bill.spentAt, paidBy: me, createdBy: me, isRefunded: false,
            shares: bill.shares.reversed().map { .init(userId: $0.userId, amountMinor: $0.amountMinor, status: .accepted) },
            category: .dining
        )
        XCTAssertEqual(bill.saveResult(for: saved), .confirmed)
        saved.amountMinor += 1
        XCTAssertEqual(bill.saveResult(for: saved), .alreadySaved(saved))
        saved.amountMinor = bill.amountMinor
        saved.shares[0].userId = UUID()
        XCTAssertEqual(bill.saveResult(for: saved), .alreadySaved(saved))
    }

    func testRetryCannotRecoverAnotherDraftOrSomeoneElsesOrRefundedExpense() throws {
        let bill = try XCTUnwrap(split(1001, [friend]))
        var saved = SharedExpenseSummary(
            id: UUID(), title: bill.title, amountMinor: bill.amountMinor, currency: bill.currency,
            spentAt: bill.spentAt, paidBy: me, createdBy: me, isRefunded: false, shares: []
        )
        XCTAssertNil(bill.saveResult(for: saved))
        saved.id = bill.id
        saved.createdBy = friend
        XCTAssertNil(bill.saveResult(for: saved))
        saved.createdBy = me
        saved.isRefunded = true
        XCTAssertNil(bill.saveResult(for: saved))
    }

    func testPendingSplitSurvivesReopeningOnlyForTheSameAccountAndChat() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID()
        let next = UUID()
        PendingMessageSplit(owner: me, participants: [friend, other]).begin(first, defaults: defaults)
        let reopened = PendingMessageSplit(owner: me, participants: [other, friend])
        XCTAssertEqual(reopened.id(defaults: defaults), first)
        XCTAssertNil(PendingMessageSplit(owner: me, participants: [friend]).id(defaults: defaults))
        XCTAssertNil(PendingMessageSplit(owner: other, participants: [friend, other]).id(defaults: defaults))
        reopened.begin(next, defaults: defaults)
        reopened.finish(first, defaults: defaults)
        XCTAssertEqual(reopened.id(defaults: defaults), next)
        reopened.finish(next, defaults: defaults)
        XCTAssertNil(reopened.id(defaults: defaults))
    }

    func testConversationSuggestionRequiresSameAccountSingleChatAndCurrentFriend() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let people = [MessageFriend(id: friend, name: "Anna")]
        let participant = UUID()
        let chat = try XCTUnwrap(ConversationFriend(owner: me, participants: [participant]))
        chat.remember(friend, defaults: defaults)
        XCTAssertEqual(chat.suggestion(in: people, defaults: defaults), friend)
        XCTAssertNil(chat.suggestion(in: [], defaults: defaults))
        XCTAssertNil(ConversationFriend(owner: other, participants: [participant])?.suggestion(in: people, defaults: defaults))
        XCTAssertNil(ConversationFriend(owner: me, participants: [UUID()])?.suggestion(in: people, defaults: defaults))
        XCTAssertNil(ConversationFriend(owner: me, participants: [participant, UUID()]))
        XCTAssertNil(ConversationFriend(owner: me, participants: []))
        chat.remember(nil, defaults: defaults)
        XCTAssertNil(chat.suggestion(in: people, defaults: defaults))
    }

    func testReminderOnlyMatchesTheTwoSidesInOneDirectionAndCurrency() throws {
        func balance(_ id: UUID, _ amount: Int, _ currency: String = "PLN") -> MessageBalance {
            MessageBalance(personId: id, name: "Anna", currency: currency, amountMinor: amount)
        }
        let row = balance(friend, 12345)
        let url = try XCTUnwrap(PaymentReminder(owner: me, balance: row)?.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.map(\.name), ["reminder", "match"])
        let nonce = try XCTUnwrap(UUID(uuidString: items[0].value ?? ""))
        XCTAssertNotEqual(nonce, me)
        XCTAssertNotEqual(nonce, friend)
        XCTAssertEqual(Data(base64Encoded: items[1].value ?? "")?.count, 32)
        XCTAssertNotEqual(PaymentReminder(owner: me, balance: row)?.url, url)
        let reminder = try XCTUnwrap(PaymentReminder(url: url))
        XCTAssertTrue(reminder.matches(owner: me, balance: row))
        XCTAssertTrue(reminder.matches(owner: friend, balance: balance(me, -500)))
        XCTAssertFalse(reminder.matches(owner: friend, balance: balance(me, 500)))
        XCTAssertFalse(reminder.matches(owner: friend, balance: balance(me, 0)))
        XCTAssertFalse(reminder.matches(owner: friend, balance: balance(me, -500, "EUR")))
        XCTAssertFalse(reminder.matches(owner: other, balance: balance(me, -12345)))
        XCTAssertNil(PaymentReminder(owner: me, balance: balance(friend, -100)))
        XCTAssertNil(PaymentReminder(url: RepaymentMessageLink.url(repaymentId: UUID())))
        XCTAssertNil(RepaymentMessageLink.repaymentId(from: url))
    }
}
