// swiftlint:disable file_length - Older than the limit.
import XCTest
@testable import Loam

/// Drives the store the way the screens do, against demo (local) storage.
@MainActor
final class ExpenseStoreTests: LocalStorageTestCase { // swiftlint:disable:this type_body_length - Older than the limit.
    let me = TestUser.alice
    let partner = TestUser.bob
    let calendar = AppPreferences.calendar

    private var today: Date { calendar.startOfDay(for: Date()) }

    private func daysAgo(_ count: Int) -> Date {
        calendar.date(byAdding: .day, value: -count, to: today)!
    }

    private func dailyRule(startingDaysAgo count: Int) -> RecurringRuleRecord {
        RecurringRuleRecord(ownerUserId: me, amountMinor: 1000, category: .transport, intervalUnit: .day, startDate: daysAgo(count))
    }

    func testLoadIfNeededLoadsOnceAndRefreshStillReloads() async throws {
        let store = ExpenseStore()
        XCTAssertFalse(store.hasLoadedPeriod)
        await store.loadIfNeeded(userId: me)
        XCTAssertTrue(store.hasLoadedPeriod)

        // Written behind the store's back, so only a real load can show it.
        _ = try await LocalExpenseRepository().create(ExpenseRecord(amountMinor: 700, currency: "PLN", category: .dining, paidBy: me, createdBy: me, shares: [ExpenseShareRecord(userId: me, amountMinor: 700)]))
        await store.loadIfNeeded(userId: me)
        XCTAssertTrue(store.expenses.isEmpty)

        await store.refresh(userId: me)
        XCTAssertEqual(store.expenses.count, 1)
    }

    /// A store over a repository whose answers the test gives.
    private func makeStore(_ repository: SlowExpenseRepository) -> ExpenseStore {
        let store = ExpenseStore()
        store.sync = OfflineSync()
        store.sync.isEnabled = { false }
        store.sync.makeExpenseRepository = { repository }
        return store
    }

    /// Lets the fetch running alongside the generation happen first; it never would if the two ran in turn.
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition())
    }

    func testRefreshFetchesTheMonthOnceWhenNothingIsDue() async throws {
        let repository = SlowExpenseRepository()
        let store = makeStore(repository)
        var fetches = 0
        let month: @MainActor () async throws -> [ExpenseRecord] = {
            fetches += 1
            return [personalExpense(700)]
        }
        let generation: @MainActor () async throws -> Int = {
            await self.waitFor { fetches == 1 }
            return 0
        }

        await repository.answer(month: month, generation: generation)
        await store.refresh(userId: me)

        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(store.expenses.map(\.amountMinor), [700])
        XCTAssertNil(store.lastError)
    }

    func testRefreshFetchesAgainWhenARecurringExpenseWasCreated() async throws {
        let repository = SlowExpenseRepository()
        let store = makeStore(repository)
        var fetches = 0
        let month: @MainActor () async throws -> [ExpenseRecord] = {
            fetches += 1
            return fetches == 1 ? [] : [personalExpense(700)]
        }
        let generation: @MainActor () async throws -> Int = {
            await self.waitFor { fetches == 1 }
            return 1
        }

        await repository.answer(month: month, generation: generation)
        await store.refresh(userId: me)

        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(store.expenses.map(\.amountMinor), [700])
    }

    func testRefreshFetchesAgainWhenAnotherGenerationOverlaps() async throws {
        let repository = SlowExpenseRepository()
        let store = makeStore(repository)
        var fetches = 0
        var committed = false
        let month: @MainActor () async throws -> [ExpenseRecord] = {
            fetches += 1
            return committed ? [personalExpense(700)] : []
        }
        var generations = 0
        var finishFirst: CheckedContinuation<Void, Never>?
        let generation: @MainActor () async throws -> Int = {
            generations += 1
            if generations == 1 {
                await withCheckedContinuation { finishFirst = $0 }
                committed = true
                return 1
            }
            await self.waitFor { fetches == 1 }
            // Like the server, which locks each due rule, this one returns only once the first has committed.
            finishFirst?.resume()
            finishFirst = nil
            await self.waitFor { committed }
            return 0
        }
        await repository.answer(month: month, generation: generation)
        let first = Task { try await store.materializeDueRecurring(userId: self.me) }
        await waitFor { finishFirst != nil }

        await store.refresh(userId: me)
        try await first.value

        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(store.expenses.map(\.amountMinor), [700])
    }

    func testRefreshReportsAFailedGenerationEvenThoughTheFetchSucceeded() async throws {
        let repository = SlowExpenseRepository()
        let store = makeStore(repository)
        var fetches = 0
        let month: @MainActor () async throws -> [ExpenseRecord] = {
            fetches += 1
            return [personalExpense(700)]
        }
        let generation: @MainActor () async throws -> Int = {
            await self.waitFor { fetches == 1 }
            throw ExpenseRepositoryError.conflict
        }

        await repository.answer(month: month, generation: generation)
        await store.refresh(userId: me)

        XCTAssertEqual(store.lastError, UserFacingError.message(for: ExpenseRepositoryError.conflict))
        XCTAssertTrue(store.expenses.isEmpty)
    }

    func testAddingAPersonalExpenseTrimsTextAndUpdatesTheSummary() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1250, currency: "PLN", category: .groceries, title: "  Weekly shop ", note: "   ", spentAt: Date(), userId: me)

        let expense = try XCTUnwrap(store.expenses.first)
        XCTAssertEqual(expense.title, "Weekly shop")
        XCTAssertNil(expense.note)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)
        XCTAssertEqual(store.summary.categoryBreakdown, [CategorySpendSlice(category: .groceries, amountMinor: 1250)])
        XCTAssertNil(store.lastError)
    }

    func testSplitCountsOnlyMyShareUntilThePartnerAccepts() async throws {
        let store = ExpenseStore()
        try await store.addSplit(amountMinor: 1001, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])

        let expense = try XCTUnwrap(store.expenses.first)
        XCTAssertEqual(expense.shareRecord(for: me)?.amountMinor, 501)
        XCTAssertEqual(expense.shareStatus(for: partner), .pending)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 501)
        XCTAssertEqual(store.summary.sharedShare.amountMinor, 501)
        XCTAssertEqual(RecentSplitPartners.loadIDs(for: me), [partner])

        await store.refresh(userId: partner)
        XCTAssertEqual(store.pendingAcceptanceExpenses.map(\.id), [expense.id])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 0)
    }

    func testSplitWithSomeoneWhoTrustsMeIsAcceptedAutomatically() async throws {
        try await LocalExpenseRepository().addTrust(for: partner, trustedUserId: me)
        let store = ExpenseStore()
        try await store.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])
        // Storage applies the trust, as the server does.
        await store.refresh(userId: me)

        let share = try XCTUnwrap(store.expenses.first?.shareRecord(for: partner))
        XCTAssertEqual(share.status, .accepted)
        XCTAssertTrue(share.acceptedViaTrust)
    }

    func testMarkingARefundDropsSpendAndBlocksEdits() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1250, currency: "PLN", category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)

        await store.markRefunded(id: expense.id, refunded: true, userId: me)
        let refunded = try XCTUnwrap(store.expenses.first)
        XCTAssertTrue(refunded.isRefunded)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 0)

        // A confirmation opened before another device refunded the expense may still arrive.
        await store.markRefunded(id: expense.id, refunded: true, userId: me)
        XCTAssertEqual(try XCTUnwrap(store.expenses.first).refundedAt, refunded.refundedAt)
        XCTAssertEqual(store.expenses.first?.version, refunded.version)

        do {
            try await store.update(
                expenseId: expense.id,
                amountMinor: 500,
                category: .groceries,
                title: "Shop",
                note: nil,
                spentAt: Date(),
                userId: me,
                paidBy: me,
                partnerUserIds: []
            )
            XCTFail("Edited a refunded expense")
        } catch ExpenseRepositoryError.isRefunded {}

        await store.markRefunded(id: expense.id, refunded: false, userId: me)
        XCTAssertFalse(try XCTUnwrap(store.expenses.first).isRefunded)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)
    }

    func testApplySplitIsBlockedWhileRefunded() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, title: "Lunch", note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)
        await store.markRefunded(id: expense.id, refunded: true, userId: me)

        do {
            try await store.applySplit(
                to: expense.id,
                userId: me,
                paidBy: me,
                partnerUserIds: [partner]
            )
            XCTFail("Split a refunded expense")
        } catch ExpenseRepositoryError.isRefunded {}
    }

    func testPayerWhoDidNotCreateCanMarkRefund() async throws {
        let store = ExpenseStore()
        try await store.addSplit(
            amountMinor: 2000,
            currency: "PLN",
            category: .dining,
            note: nil,
            spentAt: Date(),
            userId: me,
            paidBy: partner,
            partnerUserIds: [partner]
        )
        let expense = try XCTUnwrap(store.expenses.first)
        XCTAssertEqual(expense.createdBy, me)
        XCTAssertEqual(expense.paidBy, partner)
        XCTAssertTrue(expense.canMarkRefund(by: partner))

        let payerStore = ExpenseStore()
        await payerStore.refresh(userId: partner)
        await payerStore.markRefunded(id: expense.id, refunded: true, userId: partner)
        XCTAssertTrue(try XCTUnwrap(payerStore.expenses.first { $0.id == expense.id }).isRefunded)
    }

    func testAcceptingWithTrustTrustsEachCreatorOnce() async throws {
        let creatorStore = ExpenseStore()
        for amount in [1000, 2000] {
            try await creatorStore.addSplit(amountMinor: amount, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])
        }

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        await partnerStore.respondToShares(expenseIds: partnerStore.pendingAcceptanceExpenses.map(\.id), userId: partner, action: .acceptWithTrust)

        XCTAssertTrue(partnerStore.pendingAcceptanceExpenses.isEmpty)
        XCTAssertEqual(partnerStore.summary.totalMine.amountMinor, 1500)
        let trusted = try await LocalExpenseRepository().fetchTrustedUserIds(for: partner)
        XCTAssertEqual(trusted, [me])
        XCTAssertNil(partnerStore.lastError)
    }

    func testAcceptingOneExpenseWithTrustAcceptsTheCreatorsOtherPendingExpenses() async throws {
        let creatorStore = ExpenseStore()
        for amount in [1000, 2000, 3000] {
            try await creatorStore.addSplit(amountMinor: amount, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])
        }
        // Another creator's request must stay pending, and that creator must not become trusted.
        try await ExpenseStore().addSplit(amountMinor: 4000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: TestUser.carol, paidBy: TestUser.carol, partnerUserIds: [partner])

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        let first = try XCTUnwrap(partnerStore.pendingAcceptanceExpenses.first { $0.createdBy == me })
        await partnerStore.respondToShare(expenseId: first.id, userId: partner, action: .acceptWithTrust)

        XCTAssertEqual(partnerStore.pendingAcceptanceExpenses.map(\.createdBy), [TestUser.carol])
        XCTAssertEqual(partnerStore.summary.totalMine.amountMinor, 3000)
        let trusted = try await LocalExpenseRepository().fetchTrustedUserIds(for: partner)
        XCTAssertEqual(trusted, [me])
        XCTAssertNil(partnerStore.lastError)
    }

    func testTrustingACreatorAlsoAcceptsTheirPendingExpensesFromOtherMonths() async throws {
        let creatorStore = ExpenseStore()
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: today)!
        for date in [Date(), lastMonth] {
            try await creatorStore.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: date, userId: me, paidBy: me, partnerUserIds: [partner])
        }

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        let shown = try XCTUnwrap(partnerStore.pendingAcceptanceExpenses.first)
        XCTAssertEqual(partnerStore.pendingAcceptanceExpenses.count, 1, "Only this month is loaded")
        await partnerStore.respondToShare(expenseId: shown.id, userId: partner, action: .acceptWithTrust)

        let stillPending = try await LocalExpenseRepository().fetchPendingAcceptance(for: partner)
        XCTAssertTrue(stillPending.isEmpty)
    }

    func testTrustingKeepsTheWarningWhenOlderRequestsCouldNotBeLookedUp() async throws {
        let creatorStore = ExpenseStore()
        try await creatorStore.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        let failing = SlowExpenseRepository()
        await failing.configure(failing: [.fetchPendingAcceptance])
        partnerStore.sync = OfflineSync()
        partnerStore.sync.isEnabled = { false }
        partnerStore.sync.makeExpenseRepository = { failing }
        let shown = try XCTUnwrap(partnerStore.pendingAcceptanceExpenses.first)
        await partnerStore.respondToShare(expenseId: shown.id, userId: partner, action: .acceptWithTrust)

        XCTAssertTrue(partnerStore.pendingAcceptanceExpenses.isEmpty, "The chosen expense is still accepted")
        XCTAssertEqual(partnerStore.lastError, "Couldn't check for older requests from this person. They are still waiting for your answer.")
    }

    func testEditingTheSplitOfAnAcceptedExpenseFindsIt() async throws {
        let creatorStore = ExpenseStore()
        try await creatorStore.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])
        let expenseId = try XCTUnwrap(creatorStore.expenses.first?.id)

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        await partnerStore.respondToShare(expenseId: expenseId, userId: partner, action: .accept)

        await creatorStore.refresh(userId: me)
        let accepted = try XCTUnwrap(creatorStore.expenses.first)
        XCTAssertEqual(accepted.shareStatus(for: partner), .accepted)
        try await creatorStore.applySplit(to: expenseId, userId: me, paidBy: me, partnerUserIds: [partner], calculatedShares: [
            SplitCalculator.Share(userId: me, amountMinor: 0),
            SplitCalculator.Share(userId: partner, amountMinor: 1000),
        ])

        let updated = try XCTUnwrap(creatorStore.expenses.first)
        XCTAssertEqual(updated.shareRecord(for: me)?.amountMinor, 0)
        XCTAssertEqual(updated.shareRecord(for: partner)?.amountMinor, 1000)
    }

    func testRejectedSplitDisappearsForThePartner() async throws {
        try await ExpenseStore().addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        await partnerStore.respondToShare(expenseId: try XCTUnwrap(partnerStore.expenses.first?.id), userId: partner, action: .reject)

        XCTAssertTrue(partnerStore.expenses.isEmpty)
    }

    func testEditingASplitBackToPersonalGivesMeTheWholeAmount() async throws {
        let store = ExpenseStore()
        try await store.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: partner, partnerUserIds: [partner])
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.update(expenseId: expense.id, amountMinor: 1200, category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: partner, partnerUserIds: [])

        let updated = try XCTUnwrap(store.expenses.first)
        XCTAssertFalse(updated.isShared)
        XCTAssertEqual(updated.paidBy, me)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1200)
    }

    func testSplittingKeepsWhatChangedWhileTheSheetWasOpen() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .other, merchant: "ZABKA Z123", note: nil, spentAt: Date(), userId: me)
        let opened = try XCTUnwrap(store.expenses.first)
        let shares = SplitCalculator.equal(totalMinor: opened.amountMinor, participants: [me, partner], paidByUserId: me)
        try await store.update(expenseId: opened.id, amountMinor: 1000, category: .groceries, merchant: "Żabka", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])

        try await store.update(opened.id, .split(.shared(paidBy: me, shares: shares), items: []), userId: me)

        let split = try XCTUnwrap(store.expenses.first)
        XCTAssertTrue(split.isShared)
        XCTAssertEqual(split.merchant, "Żabka")
        XCTAssertEqual(split.category, .groceries)
    }

    func testASplitOfAnAmountThatHasSinceChangedIsRefused() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first).id
        let shares = SplitCalculator.equal(totalMinor: 1000, participants: [me, partner], paidByUserId: me)
        try await store.update(expenseId: id, amountMinor: 1500, category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])

        do {
            try await store.update(id, .split(.shared(paidBy: me, shares: shares), items: []), userId: me, undoable: true)
            XCTFail("The split brought back the old amount")
        } catch ExpenseRepositoryError.invalidShares {}

        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertEqual(store.expenses.first?.amountMinor, 1500)
        XCTAssertEqual(store.expenses.first?.isShared, false)
    }

    func testOnlyTheCreatorCanEditDirectly() async throws {
        let store = ExpenseStore()
        try await store.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])
        let expense = try XCTUnwrap(store.expenses.first)

        do {
            try await store.update(expenseId: expense.id, amountMinor: 1, category: .dining, note: nil, spentAt: Date(), userId: partner, paidBy: partner, partnerUserIds: [me])
            XCTFail("A participant rewrote someone else's expense")
        } catch ExpenseRepositoryError.notFound {}
    }

    func testRecurringExpenseBackfillsMissedDaysOnce() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .transport, note: nil, spentAt: daysAgo(3), userId: me, recurring: dailyRule(startingDaysAgo: 3))
        await store.refresh(userId: me)

        let repository = LocalExpenseRepository()
        let rule = try await repository.fetchActiveRecurringRules(for: me).first
        let ruleId = try XCTUnwrap(rule?.id)
        for offset in 0...3 {
            let exists = try await repository.hasExpense(recurringId: ruleId, spentAt: daysAgo(offset))
            XCTAssertTrue(exists, "Missing the occurrence from \(offset) days ago")
        }
        XCTAssertEqual(rule?.nextOccurrence, calendar.date(byAdding: .day, value: 1, to: today))
        let thisMonth = try await repository.fetchExpenses(for: me, in: DatePeriod(from: today))
        XCTAssertEqual(thisMonth.filter { $0.spentAt == today }.count, 1, "A refresh generated today twice")
    }

    func testDeletingOneOccurrenceSkipsItForGood() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .transport, note: nil, spentAt: daysAgo(2), userId: me, recurring: dailyRule(startingDaysAgo: 2))
        await store.setPeriod(DatePeriod(from: daysAgo(1)), userId: me)
        let occurrence = try XCTUnwrap(store.expenses.first { $0.spentAt == daysAgo(1) })

        await store.delete(id: occurrence.id, userId: me, recurringMode: .occurrenceOnly)
        await store.refresh(userId: me)

        let repository = LocalExpenseRepository()
        let rule = try await repository.fetchRecurringRule(id: try XCTUnwrap(occurrence.recurringId))
        XCTAssertEqual(rule?.isActive, true)
        XCTAssertEqual(rule?.skippedDates, [daysAgo(1)])
        let recreated = try await repository.hasExpense(recurringId: occurrence.recurringId!, spentAt: daysAgo(1))
        XCTAssertFalse(recreated)
        XCTAssertNil(store.lastError)
    }

    func testStoppingASeriesEndsItAndRemovesLaterOccurrences() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .transport, note: nil, spentAt: daysAgo(2), userId: me, recurring: dailyRule(startingDaysAgo: 2))
        await store.setPeriod(DatePeriod(from: daysAgo(1)), userId: me)
        let occurrence = try XCTUnwrap(store.expenses.first { $0.spentAt == daysAgo(1) })
        let ruleId = try XCTUnwrap(occurrence.recurringId)

        await store.delete(id: occurrence.id, userId: me, recurringMode: .stopRecurring)
        await store.refresh(userId: me)

        let repository = LocalExpenseRepository()
        let rule = try await repository.fetchRecurringRule(id: ruleId)
        XCTAssertEqual(rule?.isActive, false)
        XCTAssertEqual(rule?.endDate, daysAgo(1))
        let seedKept = try await repository.hasExpense(recurringId: ruleId, spentAt: daysAgo(2))
        let laterKept = try await repository.hasExpense(recurringId: ruleId, spentAt: today)
        XCTAssertTrue(seedKept)
        XCTAssertFalse(laterKept)
    }

    func testProposalFlowBetweenParticipantAndCreator() async throws {
        let creatorStore = ExpenseStore()
        try await creatorStore.addSplit(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [partner])

        let partnerStore = ExpenseStore()
        await partnerStore.refresh(userId: partner)
        let expense = try XCTUnwrap(partnerStore.expenses.first)
        try await partnerStore.proposeEdit(ExpenseEditProposal(
            expenseId: expense.id, proposedBy: partner, baseVersion: expense.version ?? 1,
            amountMinor: 800, category: .dining, spentAt: expense.spentAt, paidBy: me,
            shares: [ExpenseShareRecord(userId: me, amountMinor: 400), ExpenseShareRecord(userId: partner, amountMinor: 400)],
            message: "Wrong total"
        ), for: expense, userId: partner)

        await creatorStore.refresh(userId: me)
        let proposal = try XCTUnwrap(creatorStore.incomingProposals(for: me).first)
        XCTAssertEqual(creatorStore.visibleProposals(forExpense: expense.id, userId: me).map(\.id), [proposal.id])
        await creatorStore.respondToProposal(proposalId: proposal.id, userId: me, accept: true)

        XCTAssertTrue(creatorStore.incomingProposals(for: me).isEmpty)
        XCTAssertEqual(creatorStore.expenses.first?.amountMinor, 800)
        XCTAssertEqual(creatorStore.expenses.first?.shareStatus(for: partner), .accepted, "The proposer agreed to their own change")
    }

    func testSignedOutStoreIsEmpty() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .other, note: nil, spentAt: Date(), userId: me)

        await store.refresh(userId: nil)

        XCTAssertTrue(store.expenses.isEmpty)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 0)
    }

    func testSwitchingMonthsShowsThatMonthOnly() async throws {
        let store = ExpenseStore()
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: today)!
        try await store.addPersonal(amountMinor: 700, currency: "PLN", category: .other, note: nil, spentAt: lastMonth, userId: me)
        XCTAssertTrue(store.expenses.isEmpty)

        await store.setPeriod(DatePeriod(from: lastMonth), userId: me)

        XCTAssertEqual(store.expenses.map(\.amountMinor), [700])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 700)
    }

    func testRevealMonthMovesHomeToTheExpenseMonth() async throws {
        let store = ExpenseStore()
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: today)!
        try await store.addPersonal(amountMinor: 700, currency: "PLN", category: .other, note: nil, spentAt: lastMonth, userId: me)
        XCTAssertEqual(store.period, .currentMonth)
        XCTAssertTrue(store.expenses.isEmpty)

        await store.revealMonth(containing: lastMonth, userId: me)

        XCTAssertEqual(store.period, DatePeriod(from: lastMonth))
        XCTAssertEqual(store.expenses.map(\.amountMinor), [700])
    }

    func testRevealMonthIsANoOpWhenAlreadyThere() async throws {
        let store = ExpenseStore()
        await store.loadIfNeeded(userId: me)
        let period = store.period
        XCTAssertFalse(store.isLoading)

        await store.revealMonth(containing: today, userId: me)

        XCTAssertEqual(store.period, period)
        XCTAssertTrue(store.hasLoadedPeriod)
        XCTAssertFalse(store.isLoading)
    }

    func testApplyPeriodMarksLoadingBeforeRefresh() async throws {
        let store = ExpenseStore()
        await store.loadIfNeeded(userId: me)
        XCTAssertTrue(store.hasLoadedPeriod)
        XCTAssertFalse(store.isLoading)

        let changed = store.applyPeriod(.month(year: 2020, month: 1))

        XCTAssertTrue(changed)
        XCTAssertEqual(store.period, .month(year: 2020, month: 1))
        XCTAssertFalse(store.hasLoadedPeriod)
        XCTAssertTrue(store.isLoading)
        XCTAssertEqual(store.lastPeriodChangeDirection, -1)
    }

    func testEditingAnExpenseIntoAnotherMonthRevealsThatMonth() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 500, currency: "PLN", category: .other, note: nil, spentAt: today, userId: me)
        let expense = try XCTUnwrap(store.expenses.first)
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: today)!

        try await store.update(
            expenseId: expense.id,
            amountMinor: 500,
            category: .other,
            note: nil,
            spentAt: lastMonth,
            userId: me,
            paidBy: me,
            partnerUserIds: [],
            undoable: true
        )

        XCTAssertEqual(store.period, DatePeriod(from: lastMonth))
        XCTAssertEqual(store.expenses.map(\.id), [expense.id])
        XCTAssertEqual(store.expenses.first?.spentAt, calendar.startOfDay(for: lastMonth))
        XCTAssertFalse(store.hasUnsavedChanges, "Cross-month edits persist immediately instead of staging Undo")
    }

    func testEditingOutsideTheLoadedMonthWithoutChangingDateKeepsUndoAndPeriod() async throws {
        let store = ExpenseStore()
        await store.loadIfNeeded(userId: me)
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: today)!
        let created = try await LocalExpenseRepository().creating(
            ExpenseRecord(
                amountMinor: 400,
                currency: "PLN",
                category: .other,
                note: "Old note",
                spentAt: lastMonth,
                paidBy: me,
                createdBy: me,
                shares: [ExpenseShareRecord(userId: me, amountMinor: 400)]
            )
        )
        let fetched = await store.fetchExpense(id: created.id, userId: me)
        let opened = try XCTUnwrap(fetched)
        XCTAssertEqual(store.period, .currentMonth)
        XCTAssertTrue(store.expenses.isEmpty)

        try await store.update(
            expenseId: opened.id,
            amountMinor: 400,
            category: .other,
            note: "New note",
            spentAt: lastMonth,
            userId: me,
            paidBy: me,
            partnerUserIds: [],
            undoable: true
        )

        XCTAssertEqual(store.period, .currentMonth)
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertEqual(store.knownExpense(id: opened.id)?.note, "New note")
        ToastCenter.shared.expireCurrent()
        await store.settleStagedChanges()
    }

    func testSameMonthUndoableEditStaysStaged() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 500, currency: "PLN", category: .other, note: "Before", spentAt: today, userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.update(
            expenseId: expense.id,
            amountMinor: 500,
            category: .other,
            note: "After",
            spentAt: today,
            userId: me,
            paidBy: me,
            partnerUserIds: [],
            undoable: true
        )

        XCTAssertEqual(store.period, .currentMonth)
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertEqual(store.expenses.first?.note, "After")
        ToastCenter.shared.expireCurrent()
        await store.settleStagedChanges()
    }

    func testChangingTimeZoneKeepsThisMonthSelected() async throws {
        // 20:00 UTC on Sep 30 is still September in Honolulu but October in Kiritimati.
        let now = ISO8601DateFormatter().date(from: "2026-09-30T20:00:00Z")!
        setTimeZonePreference("Pacific/Honolulu")
        let store = ExpenseStore()
        await store.setPeriod(.month(year: 2026, month: 9), userId: me)

        setTimeZonePreference("Pacific/Kiritimati")
        await store.timeZoneDidChange(from: TimeZone(identifier: "Pacific/Honolulu")!, userId: me, now: now)

        XCTAssertEqual(store.period, .month(year: 2026, month: 10))
    }

    func testChangingTimeZoneKeepsAMonthTheUserBrowsedTo() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-09-30T20:00:00Z")!
        setTimeZonePreference("Pacific/Honolulu")
        let store = ExpenseStore()
        await store.setPeriod(.month(year: 2026, month: 5), userId: me)

        setTimeZonePreference("Pacific/Kiritimati")
        await store.timeZoneDidChange(from: TimeZone(identifier: "Pacific/Honolulu")!, userId: me, now: now)

        XCTAssertEqual(store.period, .month(year: 2026, month: 5))
    }

    func testChangingTimeZoneRefetchesWithTheNewDayEdges() async throws {
        setTimeZonePreference("Pacific/Honolulu")
        let store = ExpenseStore()
        await store.refresh(userId: me)
        _ = try await LocalExpenseRepository().create(personalExpense(900))

        await store.timeZoneDidChange(from: TimeZone(identifier: "Pacific/Honolulu")!, userId: me)

        XCTAssertEqual(store.summary.totalMine.amountMinor, 900)
    }
}

final class ActivitySentenceTests: XCTestCase {
    let me = TestUser.alice
    let julia = TestUser.bob
    let philip = TestUser.carol

    private func event(
        _ kind: ActivityEventKind,
        actor: UUID,
        actorName: String,
        recipient: UUID? = nil,
        recipientName: String? = nil,
        recipientIds: [UUID] = [],
        recipientNames: [String] = []
    ) -> ActivityEvent {
        ActivityEvent(
            kind: kind,
            actorId: actor,
            actorName: actorName,
            recipientId: recipient,
            recipientName: recipientName,
            recipientNames: recipientNames,
            recipientIds: recipientIds,
            expenseTitle: "Dinner",
            category: .dining,
            affectedShareMinor: 500,
            expenseTotalMinor: 1500,
            currency: "PLN"
        )
    }

    func testSharedExpenseCallsTheViewerYou() {
        let shared = event(.shared, actor: julia, actorName: "Julia", recipientIds: [philip, me], recipientNames: ["Philip", "Kacper Z"])
        XCTAssertEqual(shared.sentence(viewerId: me), "Julia shared an expense with you and Philip")
        XCTAssertEqual(shared.sentence(viewerId: philip), "Julia shared an expense with you and Kacper Z")
    }

    /// The actor's own copy of a "shared" event should read "You", not their own name.
    func testSharedExpenseCallsTheActingViewerYouToo() {
        let shared = event(.shared, actor: julia, actorName: "Julia", recipientIds: [philip], recipientNames: ["Philip"])
        XCTAssertEqual(shared.sentence(viewerId: julia), "You shared an expense with Philip")
    }

    func testResponsesUsePossessiveYou() {
        let accepted = event(.accepted, actor: julia, actorName: "Julia", recipient: me, recipientName: "Kacper Z")
        XCTAssertEqual(accepted.sentence(viewerId: me), "Julia accepted your expense")
    }

    func testAcceptedProposalNamesTheProposer() {
        let accepted = event(.proposalAccepted, actor: me, actorName: "Kacper Z", recipient: julia, recipientName: "Julia")
        XCTAssertEqual(accepted.sentence(viewerId: me), "You accepted Julia's suggested changes")
        XCTAssertEqual(accepted.sentence(viewerId: julia), "Kacper Z accepted your suggested changes")
    }

    func testHeadlinesNameTheExpense() {
        let shared = event(.shared, actor: julia, actorName: "Julia", recipientIds: [me], recipientNames: ["Kacper Z"])
        XCTAssertEqual(String(shared.headline(viewerId: me).characters), "Julia shared Dinner with you")
        let accepted = event(.proposalAccepted, actor: me, actorName: "Kacper Z", recipient: julia, recipientName: "Julia")
        XCTAssertEqual(String(accepted.headline(viewerId: julia).characters), "Kacper Z accepted your changes to Dinner")
        let deleted = event(.deleted, actor: me, actorName: "Kacper Z")
        XCTAssertEqual(String(deleted.headline(viewerId: me).characters), "You deleted Dinner")
    }

    func testHeadlineEmphasizesOnlyTheTitle() {
        let edited = event(.edited, actor: julia, actorName: "Julia")
        let bold = edited.headline(viewerId: me).runs
            .filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(edited.headline(viewerId: me)[$0.range].characters) }
        XCTAssertEqual(bold, ["Dinner"])
    }

    func testRepaymentsReadFromEachSide() {
        let repayment = event(.repaymentRecorded, actor: julia, actorName: "Julia", recipient: me, recipientName: "Kacper Z")
        XCTAssertEqual(repayment.sentence(viewerId: me), "Julia recorded a repayment to you")
        XCTAssertEqual(repayment.sentence(viewerId: julia), "You recorded a repayment to Kacper Z")
    }

    func testRepaymentsOfPeopleTheViewerAddedNameBothInPaymentOrder() {
        let zosia = UUID()
        let received = event(.managedRepaymentReceived, actor: philip, actorName: "Philip", recipient: zosia, recipientName: "Zosia")
        XCTAssertEqual(received.sentence(viewerId: me), "Zosia paid Philip back")
        let recorded = event(.managedRepaymentRecorded, actor: philip, actorName: "Philip", recipient: zosia, recipientName: "Zosia")
        XCTAssertEqual(String(recorded.headline(viewerId: me).characters), "Philip paid Zosia back")
    }

    func testRemovedParticipantIsToldDirectly() {
        let removed = event(.participantRemoved, actor: julia, actorName: "Julia", recipientIds: [me], recipientNames: ["Kacper Z"])
        XCTAssertEqual(removed.sentence(viewerId: me), "Julia removed you from an expense")
    }

    func testShareCategoryChangeNamesBothCategories() {
        let first = ActivityEvent(kind: .shareCategoryChanged, actorId: me, actorName: "Kacper Z", expenseTitle: "Hostel", categoryLabel: "housing", category: .housing, affectedShareMinor: 7000, expenseTotalMinor: 21000, currency: "EUR")
        XCTAssertEqual(first.sentence(viewerId: me), "You set your share’s category to “Housing”")
        let changed = ActivityEvent(kind: .shareCategoryChanged, actorId: me, actorName: "Kacper Z", expenseTitle: "Hostel", previousCategoryLabel: "housing", categoryLabel: "Trip", category: .other, affectedShareMinor: 7000, expenseTotalMinor: 21000, currency: "EUR")
        XCTAssertEqual(changed.sentence(viewerId: me), "You changed your share’s category from “Housing” to “Trip”")
    }
}
