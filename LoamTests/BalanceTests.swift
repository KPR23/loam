import XCTest
@testable import Loam

/// Refuses every repayment, after whatever happens while it is being sent.
private struct RefusingBalanceRepository: BalanceRepository {
    let meanwhile: @MainActor @Sendable () async -> Void

    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot { try await LocalBalanceRepository().fetchBalances(for: userId) }

    func fetchHistory(for _: UUID, personId _: UUID) async throws -> [BalanceHistoryEntry] { [] }

    func record(_: PendingRepayment, userId _: UUID) async throws {
        await meanwhile()
        throw BalanceRepositoryError.balanceChanged
    }
}

final class LocalBalanceRepositoryTests: LocalStorageTestCase {
    let me = TestUser.alice
    let friend = TestUser.bob

    private func store(_ expenses: ExpenseRecord...) async throws {
        let repository = LocalExpenseRepository()
        for expense in expenses { _ = try await repository.create(expense) }
    }

    private func dinner(paidBy payer: UUID, owed: Int, status: ExpenseShareStatus = .accepted, currency: String = "PLN") -> ExpenseRecord {
        let debtor = payer == me ? friend : me
        return ExpenseRecord(
            amountMinor: owed * 2,
            currency: currency,
            category: .dining,
            paidBy: payer,
            createdBy: payer,
            shares: [
                ExpenseShareRecord(userId: payer, amountMinor: owed),
                ExpenseShareRecord(userId: debtor, amountMinor: owed, status: status),
            ]
        )
    }

    private func balance(for userId: UUID, with person: UUID, currency: String = "PLN") async throws -> Int? {
        try await LocalBalanceRepository().fetchBalances(for: userId).balances
            .first { $0.personId == person && $0.currencyCode == currency }?.amountMinor
    }

    @MainActor
    func testARefusedRepaymentDoesNotBringBackAnAccountLeftMeanwhile() async throws {
        try await store(dinner(paidBy: friend, owed: 1500))
        let balances = BalanceStore()
        balances.sync = OfflineSync()
        balances.sync.isEnabled = { false }
        let stranger = UUID()
        balances.sync.makeBalanceRepository = { RefusingBalanceRepository { await balances.refresh(userId: stranger) } }
        await balances.refresh(userId: me)
        XCTAssertEqual(balances.snapshot.balances.count, 1)

        do {
            try await balances.record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 500, currencyCode: "PLN", paidAt: Date()
            ), userId: me)
            XCTFail("The repayment should have been refused")
        } catch BalanceRepositoryError.balanceChanged {}

        XCTAssertTrue(balances.snapshot.balances.isEmpty)
    }

    func testAcceptedSharesOweThePayerFromBothSides() async throws {
        try await store(dinner(paidBy: me, owed: 1500))
        let mine = try await balance(for: me, with: friend)
        let theirs = try await balance(for: friend, with: me)
        XCTAssertEqual(mine, 1500)
        XCTAssertEqual(theirs, -1500)
    }

    func testUnacceptedSharesCreateNoDebt() async throws {
        try await store(dinner(paidBy: me, owed: 1500, status: .pending), dinner(paidBy: me, owed: 700, status: .rejected))
        let snapshot = try await LocalBalanceRepository().fetchBalances(for: me)
        XCTAssertTrue(snapshot.balances.isEmpty)
    }

    func testUnacceptedSharesTheViewerPaidAreAwaitingAcceptance() async throws {
        try await store(
            dinner(paidBy: me, owed: 1500, status: .pending),
            dinner(paidBy: me, owed: 500, status: .pending),
            dinner(paidBy: me, owed: 700, status: .rejected),
            dinner(paidBy: friend, owed: 900, status: .pending)
        )
        let mine = try await LocalBalanceRepository().fetchBalances(for: me)
        XCTAssertEqual(mine.awaiting, [AwaitingBalance(personId: friend, amountMinor: 2000, currencyCode: "PLN", expenseCount: 2)])
        let theirs = try await LocalBalanceRepository().fetchBalances(for: friend)
        XCTAssertEqual(theirs.awaiting, [AwaitingBalance(personId: me, amountMinor: 900, currencyCode: "PLN", expenseCount: 1)], "Only the payer waits for an answer")
    }

    func testOpposingDebtsNetOutPerCurrency() async throws {
        try await store(
            dinner(paidBy: me, owed: 1500),
            dinner(paidBy: friend, owed: 500),
            dinner(paidBy: friend, owed: 900, currency: "EUR")
        )
        let pln = try await balance(for: me, with: friend)
        let eur = try await balance(for: me, with: friend, currency: "EUR")
        XCTAssertEqual(pln, 1000)
        XCTAssertEqual(eur, -900)
    }

    func testRepaymentReducesTheDebtUnlessItWasReversed() async throws {
        try await store(dinner(paidBy: friend, owed: 2000))
        let repository = LocalBalanceRepository()
        let operation = UUID()

        try await repository.record(PendingRepayment(
                operationId: operation, personId: friend, isReceived: false, amountMinor: 1200, currencyCode: "pln", note: nil, paidAt: Date()
            ), userId: me)
        let afterPayment = try await balance(for: me, with: friend)
        let creditorView = try await balance(for: friend, with: me)
        XCTAssertEqual(afterPayment, -800)
        XCTAssertEqual(creditorView, 800)

        // The app no longer reverses repayments, but stored ones can already be reversed.
        let reversed = RepaymentRecord(id: operation, fromUserId: me, toUserId: friend, amountMinor: 1200, currencyCode: "PLN", note: nil, paidAt: Date(), createdAt: Date(), reversedAt: Date())
        UserDefaults.standard.set(try JSONEncoder().encode([reversed]), forKey: "loam.local.repayments")
        let afterReversal = try await balance(for: me, with: friend)
        XCTAssertEqual(afterReversal, -2000)
        let history = try await repository.fetchHistory(for: me, personId: friend)
        XCTAssertTrue(history.contains { $0.id == operation && $0.kind == .reversal })
    }

    func testHistoryListsSharesAndRepaymentsSignedForTheViewer() async throws {
        try await store(dinner(paidBy: friend, owed: 2000, currency: "EUR"))
        let repository = LocalBalanceRepository()
        try await repository.record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 500, currencyCode: "EUR", note: "Cash", paidAt: Date().addingTimeInterval(60)
            ), userId: me)

        let mine = try await repository.fetchHistory(for: me, personId: friend)
        XCTAssertEqual(mine.map(\.kind), [.repayment, .purchase])
        XCTAssertEqual(mine.map(\.amountMinor), [500, -2000])
        XCTAssertEqual(mine.map(\.currencyCode), ["EUR", "EUR"])
        XCTAssertEqual(mine.last?.displayTitle, "Dining")

        let theirs = try await repository.fetchHistory(for: friend, personId: me)
        XCTAssertEqual(theirs.map(\.amountMinor), [-500, 2000])
    }

    func testRepaymentsCannotExceedTheDebtOrBeEmpty() async throws {
        try await store(dinner(paidBy: friend, owed: 1000))
        let repository = LocalBalanceRepository()

        do {
            try await repository.record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 1001, currencyCode: "PLN", note: nil, paidAt: Date()
            ), userId: me)
            XCTFail("Recorded a repayment larger than the debt")
        } catch BalanceRepositoryError.exceedsDebt {}
        do {
            try await repository.record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 0, currencyCode: "PLN", note: nil, paidAt: Date()
            ), userId: me)
            XCTFail("Recorded an empty repayment")
        } catch BalanceRepositoryError.invalidAmount {}
        do {
            try await repository.record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 100, currencyCode: "EUR", note: nil, paidAt: Date()
            ), userId: me)
            XCTFail("Repaid a debt in the wrong currency")
        } catch BalanceRepositoryError.exceedsDebt {}
    }

    private func settle(_ settlement: Settlement, paying amountMinor: Int, _ currency: String, isReceived: Bool = false, by user: UUID? = nil, operationId: UUID = UUID()) async throws {
        let user = user ?? me
        let repayment = PendingRepayment(
            operationId: operationId, personId: user == me ? friend : me, isReceived: isReceived,
            amountMinor: amountMinor, currencyCode: currency, note: "Transfer", paidAt: Date(), settlement: settlement
        )
        try await LocalBalanceRepository().record(repayment, userId: user)
    }

    func testOnePaymentSettlesDebtsInBothCurrenciesAndTheRestIsOwedBack() async throws {
        try await store(dinner(paidBy: friend, owed: 10_000, currency: "EUR"), dinner(paidBy: me, owed: 5_000))
        let settlement = Settlement(netMinor: -39_350, balances: [Money(amountMinor: 5_000), Money(amountMinor: -10_000, currencyCode: "EUR")])
        let operation = UUID()
        try await settle(settlement, paying: 39_400, "PLN", operationId: operation)
        try await settle(settlement, paying: 39_400, "PLN", operationId: operation)

        let mine = try await LocalBalanceRepository().fetchBalances(for: me).balances
        XCTAssertEqual(mine.map(\.amountMinor), [50])
        XCTAssertEqual(mine.map(\.currencyCode), ["PLN"])
        let theirs = try await balance(for: friend, with: me)
        XCTAssertEqual(theirs, -50)

        let repayments = try await LocalBalanceRepository().fetchHistory(for: me, personId: friend).filter { $0.kind == .repayment }
        XCTAssertEqual(repayments.map(\.amountMinor), [39_400], "One payment is one entry")
        XCTAssertEqual(repayments.map(\.currencyCode), ["PLN"])

        do {
            try await settle(Settlement(netMinor: 39_350, balances: [Money(amountMinor: -5_000), Money(amountMinor: 10_000, currencyCode: "EUR")]), paying: 39_400, "PLN", isReceived: true, by: friend)
            XCTFail("The same payment counted twice")
        } catch BalanceRepositoryError.balanceChanged {}
    }

    func testAShortSettlementLowersEachDebtByTheSameShare() async throws {
        try await store(dinner(paidBy: friend, owed: 10_000, currency: "EUR"), dinner(paidBy: me, owed: 5_000))
        let settlement = Settlement(netMinor: 8_873, balances: [Money(amountMinor: -5_000), Money(amountMinor: 10_000, currencyCode: "EUR")])
        try await settle(settlement, paying: 8_000, "EUR", isReceived: true, by: friend)
        let left = try await LocalBalanceRepository().fetchBalances(for: friend).balances
        XCTAssertEqual(Set(left.map(\.amountMinor)), [984, -492])
        XCTAssertEqual(left.first { $0.currencyCode == "EUR" }?.amountMinor, 984)
    }

    func testCreditorCannotRecordARepaymentToTheDebtor() async throws {
        try await store(dinner(paidBy: me, owed: 1000))
        do {
            try await LocalBalanceRepository().record(PendingRepayment(
                personId: friend, isReceived: false, amountMinor: 100, currencyCode: "PLN", note: nil, paidAt: Date()
            ), userId: me)
            XCTFail("Paid someone who owes me")
        } catch BalanceRepositoryError.exceedsDebt {}
    }

    func testRefundedOpenSplitClearsTheDebt() async throws {
        let expense = dinner(paidBy: me, owed: 1500)
        try await store(expense)
        let before = try await balance(for: me, with: friend)
        XCTAssertEqual(before, 1500)

        _ = try await LocalExpenseRepository().markRefunded(id: expense.id, refunded: true, expectedVersion: expense.version ?? 1)

        let after = try await balance(for: me, with: friend)
        XCTAssertNil(after)
        let history = try await LocalBalanceRepository().fetchHistory(for: me, personId: friend)
        XCTAssertEqual(history.first?.isRefunded, true)
        XCTAssertFalse(history.first?.countsTowardBalance ?? true)
    }

    func testRefundAfterSettlementMakesTheBuyerOweTheShareBack() async throws {
        let expense = dinner(paidBy: me, owed: 2000)
        try await store(expense)
        let balances = LocalBalanceRepository()
        try await balances.record(PendingRepayment(
            personId: friend, isReceived: true, amountMinor: 2000, currencyCode: "PLN", paidAt: Date()
        ), userId: me)
        let settled = try await balance(for: me, with: friend)
        XCTAssertNil(settled)

        _ = try await LocalExpenseRepository().markRefunded(id: expense.id, refunded: true, expectedVersion: expense.version ?? 1)
        let mine = try await balance(for: me, with: friend)
        let theirs = try await balance(for: friend, with: me)
        XCTAssertEqual(mine, -2000)
        XCTAssertEqual(theirs, 2000)
    }

    func testRefundedPendingShareLeavesAwaiting() async throws {
        let expense = dinner(paidBy: me, owed: 900, status: .pending)
        try await store(expense)
        let before = try await LocalBalanceRepository().fetchBalances(for: me)
        XCTAssertEqual(before.awaiting.first?.amountMinor, 900)

        _ = try await LocalExpenseRepository().markRefunded(id: expense.id, refunded: true, expectedVersion: expense.version ?? 1)
        let after = try await LocalBalanceRepository().fetchBalances(for: me)
        XCTAssertTrue(after.awaiting.isEmpty)
        XCTAssertTrue(after.balances.isEmpty)
    }

    func testPartialSettleThenRefundLeavesBuyerOwingWhatWasRepaid() async throws {
        let expense = dinner(paidBy: me, owed: 5000)
        try await store(expense)
        let balances = LocalBalanceRepository()
        try await balances.record(PendingRepayment(
            personId: friend, isReceived: true, amountMinor: 2000, currencyCode: "PLN", paidAt: Date()
        ), userId: me)
        let remaining = try await balance(for: me, with: friend)
        XCTAssertEqual(remaining, 3000)

        _ = try await LocalExpenseRepository().markRefunded(id: expense.id, refunded: true, expectedVersion: expense.version ?? 1)
        let mine = try await balance(for: me, with: friend)
        let theirs = try await balance(for: friend, with: me)
        XCTAssertEqual(mine, -2000)
        XCTAssertEqual(theirs, 2000)
    }
}

final class BalanceSnapshotTests: XCTestCase {
    func testTotalsAreSeparatedByDirectionAndCurrency() {
        let snapshot = BalanceSnapshot(balances: [
            PersonBalance(personId: TestUser.alice, displayName: "A", amountMinor: 1000, currencyCode: "PLN"),
            PersonBalance(personId: TestUser.bob, displayName: "B", amountMinor: 500, currencyCode: "pln"),
            PersonBalance(personId: TestUser.carol, displayName: "C", amountMinor: -300, currencyCode: "EUR"),
        ])
        XCTAssertEqual(snapshot.owedToYou, [Money(amountMinor: 1500, currencyCode: "PLN")])
        XCTAssertEqual(snapshot.youOwe, [Money(amountMinor: 300, currencyCode: "EUR")])
    }

    func testPersonBalanceShowsAPositiveAmountWithADirection() {
        let owing = PersonBalance(personId: TestUser.bob, displayName: "B", amountMinor: -300, currencyCode: "PLN")
        XCTAssertEqual(owing.money.amountMinor, 300)
        XCTAssertEqual(owing.direction, "You owe")
        XCTAssertNotEqual(owing.id, PersonBalance(personId: TestUser.bob, displayName: "B", amountMinor: 1, currencyCode: "EUR").id)
    }

    func testEveryoneWhoStillHasToAcceptIsListedEvenWhenTheyAreNotAFriend() throws {
        let removed = UUID()
        func awaiting(_ id: UUID, _ name: String, _ currency: String) -> AwaitingBalance {
            AwaitingBalance(personId: id, displayName: name, amountMinor: 500, currencyCode: currency, expenseCount: 2)
        }
        let friends = [
            SplitPartnerOption(userId: TestUser.alice, displayName: "Alice"),
            SplitPartnerOption(userId: TestUser.bob, displayName: "Bob"),
        ]
        let snapshot = BalanceSnapshot(
            balances: [balance(TestUser.bob, 1_000, "PLN"), balance(TestUser.carol, -1_000, "PLN")],
            awaiting: [
                awaiting(TestUser.bob, "Bob", "PLN"), awaiting(TestUser.carol, "Carol", "PLN"),
                awaiting(removed, "Removed", "PLN"), awaiting(removed, "Removed", "EUR"),
            ]
        )
        let withoutBalance = snapshot.peopleWithoutBalance(friends: friends)
        XCTAssertEqual(withoutBalance.map(\.displayName), ["Alice", "Removed"], "One row per person, and none twice")
        XCTAssertEqual(snapshot.awaitingPeople.count, 3, "People are counted, not currencies or expenses")
        let listed = Set(snapshot.balances.map(\.personId)).union(withoutBalance.map(\.userId))
        XCTAssertTrue(snapshot.awaitingPeople.isSubset(of: listed))

        let saved = try JSONDecoder().decode(BalanceSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(saved, snapshot, "The name is kept for offline")
        let older = Data(#"{"personId":"\#(removed.uuidString)","amountMinor":500,"currencyCode":"PLN","expenseCount":2}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AwaitingBalance.self, from: older).amountMinor, 500)
    }

    private let rateDay = AppPreferences.calendar.date(from: DateComponents(year: 2026, month: 10, day: 5))!
    private let rates = ExchangeRates(days: ["2026-10-05": ["PLN": 4.0, "USD": 1.25]], fetchedAt: ["2026-10": Date()])

    private func balance(_ personId: UUID, _ amountMinor: Int, _ currency: String) -> PersonBalance {
        PersonBalance(personId: personId, displayName: "Name", amountMinor: amountMinor, currencyCode: currency)
    }

    func testMutualDebtsBecomeOneLineInTheChosenCurrency() {
        // 100 € (400 zł) owed to the viewer against 50 zł (12.50 €) the other way.
        let owedMore = [balance(TestUser.bob, -5_000, "PLN"), balance(TestUser.bob, 10_000, "EUR")]
        let snapshot = BalanceSnapshot(balances: owedMore)
        let net = snapshot.netBalances(in: "PLN", rates: rates, on: rateDay)
        XCTAssertEqual(net, [NetBalance(balance: balance(TestUser.bob, 35_000, "PLN"), parts: owedMore)])
        XCTAssertTrue(net[0].isConverted)
        XCTAssertEqual(snapshot.netBalances(in: "EUR", rates: rates, on: rateDay).map(\.balance), [balance(TestUser.bob, 8_750, "EUR")])
        XCTAssertEqual(
            snapshot.netBalances(in: "USD", rates: rates, on: rateDay).map(\.balance), [balance(TestUser.bob, 10_937, "USD")],
            "The chosen currency doesn't have to be one of the debts'"
        )

        // The larger number isn't the larger debt: 60 zł is 15 €, less than the 20 € the viewer owes.
        let owesMore = [balance(TestUser.bob, 6_000, "PLN"), balance(TestUser.bob, -2_000, "EUR")]
        XCTAssertEqual(BalanceSnapshot(balances: owesMore).netBalances(in: "PLN", rates: rates, on: rateDay).map(\.balance), [balance(TestUser.bob, -2_000, "PLN")])

        let three = owedMore + [balance(TestUser.bob, -1_250, "USD")]
        XCTAssertEqual(BalanceSnapshot(balances: three).netBalances(in: "PLN", rates: rates, on: rateDay).map(\.balance), [balance(TestUser.bob, 31_000, "PLN")])
    }

    func testOnlyDebtsInBothDirectionsWithOnePersonAreOffset() {
        let balances = [
            balance(TestUser.bob, 1_000, "PLN"), balance(TestUser.bob, 1_000, "EUR"),
            balance(TestUser.carol, -1_000, "EUR"),
        ]
        let snapshot = BalanceSnapshot(balances: balances)
        XCTAssertEqual(snapshot.netBalances(in: "PLN", rates: rates, on: rateDay), balances.map { NetBalance(balance: $0) })
    }

    func testMutualDebtsStaySeparateWithoutARateOrWhenTheyCancelOut() {
        let mutual = BalanceSnapshot(balances: [balance(TestUser.bob, 10_000, "EUR"), balance(TestUser.bob, -5_000, "PLN")])
        XCTAssertEqual(mutual.netBalances(in: "PLN", rates: .empty, on: rateDay).map(\.balance), mutual.balances)

        let even = BalanceSnapshot(balances: [balance(TestUser.bob, 1_000, "EUR"), balance(TestUser.bob, -4_000, "PLN")])
        XCTAssertEqual(even.netBalances(in: "PLN", rates: rates, on: rateDay).map(\.balance), even.balances)
    }

    private func options(_ balances: [PersonBalance], rates: ExchangeRates? = nil) -> [RepaymentOption] {
        RepaymentOption.options(for: balances, defaultCurrency: "PLN", rates: rates ?? self.rates, on: rateDay)
    }

    func testMutualDebtsAreRepaidTogetherInTheDefaultCurrencyOrTheirOwn() throws {
        let debts = [balance(TestUser.bob, -10_000, "EUR"), balance(TestUser.bob, 5_000, "PLN")]
        let options = self.options(debts)
        XCTAssertEqual(options.map(\.owed.money), [Money(amountMinor: 35_000), Money(amountMinor: 8_750, currencyCode: "EUR")])
        let first = try XCTUnwrap(options.first)
        XCTAssertFalse(first.isReceiving)
        XCTAssertEqual(first.remainder(afterPaying: 35_050), 50, "Paying more than is owed turns the debt around")
        XCTAssertEqual(first.remainder(afterPaying: 20_000), -15_000)
        XCTAssertEqual(first.settlement(paying: 35_000)?.netMinor, -35_000)
        XCTAssertEqual(first.settlement(paying: 35_000)?.balances, [Money(amountMinor: -10_000, currencyCode: "EUR"), Money(amountMinor: 5_000)])

        let withoutRates = self.options(debts, rates: .empty)
        XCTAssertEqual(withoutRates.map(\.owed), debts)
        XCTAssertEqual(withoutRates.map(\.maximumMinor), [10_000, 5_000])
    }

    func testADebtInOneCurrencyIsRepaidAsItIsOrInTheDefaultCurrency() throws {
        let euro = options([balance(TestUser.bob, 10_000, "EUR")])
        XCTAssertEqual(euro.map(\.owed.money), [Money(amountMinor: 10_000, currencyCode: "EUR"), Money(amountMinor: 40_000)])
        XCTAssertEqual(euro.map(\.isConverted), [false, true])
        XCTAssertNil(euro[0].settlement(paying: 10_000), "A plain repayment in one currency")
        XCTAssertNotNil(euro[1].settlement(paying: 40_000))

        let zloty = options([balance(TestUser.bob, -39_350, "PLN")])
        XCTAssertEqual(zloty.count, 1)
        XCTAssertNil(zloty[0].settlement(paying: 39_350))
        XCTAssertNotNil(zloty[0].settlement(paying: 39_400), "Rounding up needs a settlement")
        XCTAssertEqual(zloty[0].maximumMinor, 49_350)
        XCTAssertEqual(options([balance(TestUser.bob, -30, "PLN")])[0].maximumMinor, 10_030)
    }

    func testAConvertedPaymentThatRoundsToNothingIsTooSmall() throws {
        let inZloty = try XCTUnwrap(options([balance(TestUser.bob, -10_000, "EUR")]).last)
        XCTAssertTrue(inZloty.isConverted)
        XCTAssertTrue(inZloty.isTooSmall(1))
        XCTAssertFalse(inZloty.isTooSmall(3), "Rounds to one cent")
        XCTAssertEqual(
            inZloty.settlement(paying: 3)?.changes(paying: Money(amountMinor: 3), isReceived: false),
            [Money(amountMinor: 1, currencyCode: "EUR")]
        )
        XCTAssertFalse(options([balance(TestUser.bob, -10_000, "PLN")])[0].isTooSmall(1), "A plain repayment has no rounding")
    }

    func testDebtsInOneDirectionAreRepaidOneByOneOrTogether() {
        let options = self.options([balance(TestUser.bob, 1_000, "PLN"), balance(TestUser.bob, 1_000, "EUR")])
        XCTAssertEqual(options.map(\.owed.amountMinor), [5_000, 1_000, 1_000])
        XCTAssertEqual(options.map(\.settlesEverything), [true, false, false])
        XCTAssertEqual(options[1].maximumMinor, 1_000, "The other debt would be left out of what is owed back")
    }

    func testDebtsBetweenOthersStayOutOfTotalsAndOlderSavedCopiesStillLoad() throws {
        let debt = ManagedBalance(fromUserId: TestUser.carol, fromName: "Zosia", toUserId: TestUser.bob, toName: "Ben", amountMinor: 3000, currencyCode: "PLN")
        let snapshot = BalanceSnapshot(balances: [], managed: [debt])
        XCTAssertTrue(snapshot.owedToYou.isEmpty)
        XCTAssertTrue(snapshot.youOwe.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(BalanceSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)

        let older = Data(#"{"balances":[],"awaiting":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(BalanceSnapshot.self, from: older).managed)
    }
}

final class ActivityTests: LocalStorageTestCase {
    /// Carol acts, so Alice and Bob see her events as unread.
    private func event(_ kind: ActivityEventKind, at seconds: TimeInterval, by actor: UUID = TestUser.carol, expenseId: UUID? = nil, recipient: String? = nil, share: Int = 0) -> ActivityEvent {
        ActivityEvent(
            occurredAt: Date(timeIntervalSince1970: seconds),
            kind: kind,
            actorId: actor,
            actorName: "Carol",
            recipientName: recipient,
            recipientNames: recipient.map { [$0] } ?? [],
            expenseId: expenseId,
            expenseTitle: "Dinner",
            category: .dining,
            affectedShareMinor: share,
            expenseTotalMinor: 900,
            currency: "PLN"
        )
    }

    func testEventsAreVisibleOnlyToTheirAudienceNewestFirst() async throws {
        let repository = LocalActivityRepository()
        let first = event(.edited, at: 100)
        let second = event(.deleted, at: 200)
        try await repository.record(first, audience: [TestUser.alice, TestUser.bob])
        try await repository.record(second, audience: [TestUser.alice])

        let alicePage = try await repository.fetchUnreadEvents(for: TestUser.alice, before: nil)
        let bobPage = try await repository.fetchUnreadEvents(for: TestUser.bob, before: nil)
        XCTAssertEqual(alicePage.events.map(\.id), [second.id, first.id])
        XCTAssertEqual(bobPage.events.map(\.id), [first.id])
    }

    func testPagesContinueAfterTheLastEvent() async throws {
        let repository = LocalActivityRepository()
        for second in 0..<55 {
            try await repository.record(event(.edited, at: TimeInterval(second)), audience: [TestUser.alice])
        }

        let firstPage = try await repository.fetchUnreadEvents(for: TestUser.alice, before: nil)
        let secondPage = try await repository.fetchUnreadEvents(for: TestUser.alice, before: firstPage.nextCursor)

        XCTAssertEqual(firstPage.events.count, 50)
        XCTAssertTrue(firstPage.hasMore)
        XCTAssertEqual(secondPage.events.count, 5)
        XCTAssertFalse(secondPage.hasMore)
        XCTAssertTrue(Set(firstPage.events.map(\.id)).isDisjoint(with: secondPage.events.map(\.id)))
    }

    @MainActor
    func testSharingWithSeveralPeopleShowsAsOneHistoryEvent() async throws {
        let expenseId = UUID()
        let repository = LocalActivityRepository()
        try await repository.record(event(.shared, at: 100, expenseId: expenseId, recipient: "Bob", share: 300), audience: [TestUser.alice])
        try await repository.record(event(.shared, at: 100, expenseId: expenseId, recipient: "Carol", share: 300), audience: [TestUser.alice])

        let history = try await ActivityStore().history(forExpense: expenseId, userId: TestUser.alice)

        XCTAssertEqual(history.count, 1)
        // Both rows share a timestamp, so the name order is not defined.
        XCTAssertEqual(Set(history.first?.recipientNames ?? []), ["Bob", "Carol"])
        XCTAssertEqual(history.first?.affectedShareMinor, 600)
        XCTAssertNil(history.first?.recipientName)
    }

    func testOwnActionsAreNeverUnread() async throws {
        let repository = LocalActivityRepository()
        try await repository.record(event(.shared, at: 100, by: TestUser.alice, expenseId: UUID()), audience: [TestUser.alice, TestUser.bob])

        let alicePage = try await repository.fetchUnreadEvents(for: TestUser.alice, before: nil)
        let bobPage = try await repository.fetchUnreadEvents(for: TestUser.bob, before: nil)
        let aliceCount = try await repository.unseenCount(for: TestUser.alice)
        XCTAssertTrue(alicePage.events.isEmpty)
        XCTAssertEqual(aliceCount, 0)
        XCTAssertEqual(bobPage.events.count, 1)
    }

    func testANewerEventAboutTheSameExpenseReadsOlderOnes() async throws {
        let expenseId = UUID()
        let repository = LocalActivityRepository()
        let shared = event(.shared, at: 100, expenseId: expenseId)
        try await repository.record(shared, audience: [TestUser.alice, TestUser.carol])
        try await repository.record(event(.accepted, at: 200, by: TestUser.alice, expenseId: expenseId), audience: [TestUser.alice, TestUser.carol])

        let alicePage = try await repository.fetchUnreadEvents(for: TestUser.alice, before: nil)
        let history = try await repository.fetchExpenseEvents(expenseId: expenseId, userId: TestUser.alice)
        XCTAssertTrue(alicePage.events.isEmpty, "Answering reads the request")
        XCTAssertEqual(history.count, 2, "Read events stay in the expense's history")
        let carolPage = try await repository.fetchUnreadEvents(for: TestUser.carol, before: nil)
        XCTAssertEqual(carolPage.events.map(\.kind), [.accepted])
    }

    @MainActor
    func testMarkingReadRemovesTheEventOnlyForThatPerson() async throws {
        let repository = LocalActivityRepository()
        let edited = event(.edited, at: 100, expenseId: UUID())
        try await repository.record(edited, audience: [TestUser.alice, TestUser.bob])

        let store = ActivityStore()
        await store.refresh(userId: TestUser.alice)
        XCTAssertEqual(store.badgeCount, 1)
        await store.markRead(store.events, userId: TestUser.alice)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.badgeCount, 0)

        await store.refresh(userId: TestUser.alice)
        XCTAssertTrue(store.events.isEmpty)
        let bobCount = try await repository.unseenCount(for: TestUser.bob)
        XCTAssertEqual(bobCount, 1)
    }

    @MainActor
    func testABadgeCountFinishingAfterSignOutIsIgnored() async throws {
        try await LocalActivityRepository().record(event(.edited, at: 100, expenseId: UUID()), audience: [TestUser.alice, TestUser.bob])
        let store = ActivityStore()
        await store.refresh(userId: TestUser.alice)
        XCTAssertEqual(store.badgeCount, 1)

        let count = Task { await store.refreshBadgeCount(userId: TestUser.alice) }
        await Task.yield()
        await store.refresh(userId: nil)
        await count.value
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.badgeCount, 0)
    }

    @MainActor
    func testOpeningActivityClearsTheBadgeButKeepsEventsUnread() async throws {
        let repository = LocalActivityRepository()
        try await repository.record(event(.edited, at: 100, expenseId: UUID()), audience: [TestUser.alice, TestUser.bob])

        let store = ActivityStore()
        await store.refresh(userId: TestUser.alice)
        XCTAssertEqual(store.badgeCount, 1)
        store.isInboxVisible = true
        await store.refresh(userId: TestUser.alice)
        XCTAssertEqual(store.badgeCount, 0)
        XCTAssertEqual(store.events.count, 1, "Seen events stay in the inbox until read")

        // Something newer than what was on screen still counts.
        store.isInboxVisible = false
        try await repository.record(event(.edited, at: 200, expenseId: UUID()), audience: [TestUser.alice, TestUser.bob])
        await store.refreshBadgeCount(userId: TestUser.alice)
        XCTAssertEqual(store.badgeCount, 1)
        let bobCount = try await repository.unseenCount(for: TestUser.bob)
        XCTAssertEqual(bobCount, 2, "Seeing is per person")
    }
}
