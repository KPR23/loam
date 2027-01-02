import Supabase
import XCTest
import UIKit
@testable import Loam

/// Changes made offline stay on the device, show at once, and reach storage once back online.
@MainActor
final class OfflineSyncTests: LocalStorageTestCase { // swiftlint:disable:this type_body_length - Older than the limit.
    let me = TestUser.alice
    let partner = TestUser.bob

    private var online = true
    private var sync: OfflineSync!
    private var cacheDirectory: URL!
    private var savedCacheDirectory: URL!
    private let repository = LocalExpenseRepository()

    // The base class's setUp and tearDown aren't main-actor isolated, but XCTest calls them on the main thread.
    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            savedCacheDirectory = OfflineCache.directory
            cacheDirectory = FileManager.default.temporaryDirectory.appending(path: "OfflineSyncTests-\(UUID().uuidString)")
            OfflineCache.directory = cacheDirectory
            online = true
            sync = OfflineSync()
            sync.isEnabled = { true }
            sync.isOnline = { [unowned self] in self.online }
            sync.makeExpenseRepository = { LocalExpenseRepository() }
            sync.makeBalanceRepository = { LocalBalanceRepository() }
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            try? FileManager.default.removeItem(at: cacheDirectory)
            OfflineCache.directory = savedCacheDirectory
            sync = nil
        }
        super.tearDown()
    }

    private func makeStore() -> ExpenseStore {
        let store = ExpenseStore()
        store.sync = sync
        return store
    }

    // MARK: Store

    func testAnExpenseAddedOfflineShowsAtOnceAndSyncsWhenBackOnline() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        online = false

        try await store.addPersonal(amountMinor: 1250, category: .groceries, title: "Bread", note: nil, spentAt: Date(), userId: me)

        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)
        XCTAssertEqual(sync.changes.count, 1)
        XCTAssertEqual(sync.notice?.kind, .savedOffline)
        let stored = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(stored.isEmpty, "Nothing reaches storage while offline")

        online = true
        await store.refresh(userId: me)

        XCTAssertTrue(sync.changes.isEmpty)
        XCTAssertEqual(sync.notice?.kind, .synced)
        let synced = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(synced.map(\.title), ["Bread"])
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
    }

    func testAnExpenseAddedOfflineForLastMonthCountsInTheComparisonAtOnce() async throws {
        let calendar = AppPreferences.calendar
        let lastMonth = try XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: DatePeriod.currentMonth.anchorDate))
        let lastMonthFirst = try XCTUnwrap(calendar.date(byAdding: .hour, value: 12, to: lastMonth))
        let store = makeStore()
        await store.refresh(userId: me)
        try await store.addPersonal(amountMinor: 1000, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        try await store.addPersonal(amountMinor: 2000, category: .groceries, title: "Earlier shop", note: nil, spentAt: lastMonthFirst, userId: me)
        XCTAssertEqual(store.spendComparison?.previous.amountMinor, 2000)

        online = false
        try await store.addPersonal(amountMinor: 500, category: .dining, title: "Coffee", note: nil, spentAt: lastMonthFirst, userId: me)

        XCTAssertEqual(store.spendComparison?.previous.amountMinor, 2500, "Counted before any refresh")
        XCTAssertEqual(store.spendComparison?.current.amountMinor, 1000)
    }

    func testUndoingAnExpenseSavedOfflineInTheBackgroundDropsItFromTheQueue() async throws {
        // A Wallet automation saves without loading the list; Undo comes from a fresh launch.
        let store = makeStore()
        online = false
        let id = try await store.addPersonal(amountMinor: 900, category: .groceries, title: "Lidl", note: nil, spentAt: Date(), userId: me, reloads: false)
        XCTAssertEqual(sync.changes.count, 1)

        let relaunched = makeStore()
        let undone = await relaunched.deleteSaved(id: id, userId: me)

        XCTAssertTrue(undone)
        XCTAssertTrue(sync.changes.isEmpty, "The create never reaches the server")
        online = true
        await relaunched.refresh(userId: me)
        let stored = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(stored.isEmpty)
    }

    func testUndoingAnOfflineExpenseInALoadedMonthKeepsItOutOfTheSavedCopy() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        online = false
        let id = try await store.addPersonal(amountMinor: 900, category: .groceries, title: "Lidl", note: nil, spentAt: Date(), userId: me, reloads: false)
        XCTAssertEqual(store.expenses.map(\.title), ["Lidl"])

        let undone = await store.deleteSaved(id: id, userId: me)

        XCTAssertTrue(undone)
        XCTAssertTrue(store.expenses.isEmpty)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 0)
        let relaunched = makeStore()
        await relaunched.refresh(userId: me)
        XCTAssertTrue(relaunched.expenses.isEmpty, "The undone expense isn't shown again offline")
    }

    func testAnExpenseSavedInTheBackgroundShowsOnceLoamIsOpen() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        try await store.addPersonal(amountMinor: 900, category: .groceries, title: "Lidl", note: nil, spentAt: Date(), userId: me, reloads: false)
        // A Shortcut that runs while Loam is on screen shows the expense at once; in the background it waits.
        let isActive = UIApplication.shared.applicationState == .active
        XCTAssertEqual(store.expenses.map(\.title), isActive ? ["Lidl"] : [])
        // Only a reload can show this one, so the check below holds whether or not the test host is active.
        _ = try await repository.create(personalExpense(100, by: me))

        await store.refreshIfChangedInBackground(userId: me)

        XCTAssertEqual(store.expenses.count, 2)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1000)
    }

    func testReturningToLoamFetchesTheRecurringRulesOnce() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        try await store.addPersonal(amountMinor: 900, category: .groceries, title: "Lidl", note: nil, spentAt: Date(), userId: me, reloads: false)
        var fetches = 0
        var failsNext = false
        let slow = SlowExpenseRepository()
        await slow.answer(rules: {
            fetches += 1
            guard failsNext else { return [] }
            failsNext = false
            throw ExpenseRepositoryError.notFound
        })
        sync.makeExpenseRepository = { slow }

        await store.refreshOnForeground(userId: me) { me }
        XCTAssertEqual(fetches, 1, "The reload of a changed month also covers the reminders")

        fetches = 0
        await store.refreshOnForeground(userId: me) { me }
        XCTAssertEqual(fetches, 1, "Without a reload the reminders are still rescheduled")

        try await store.addPersonal(amountMinor: 500, category: .dining, title: "Coffee", note: nil, spentAt: Date(), userId: me, reloads: false)
        fetches = 0
        failsNext = true
        await store.refreshOnForeground(userId: me) { me }
        XCTAssertEqual(fetches, 2, "Rules that failed to load with the month are fetched again")
    }

    func testUndoingAnExpenseThatAlreadySyncedDeletesIt() async throws {
        let store = makeStore()
        let id = try await store.addPersonal(amountMinor: 900, category: .groceries, title: "Lidl", note: nil, spentAt: Date(), userId: me, reloads: false)

        let relaunched = makeStore()
        let undone = await relaunched.deleteSaved(id: id, userId: me)

        XCTAssertTrue(undone)
        let stored = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(stored.isEmpty)
    }

    func testOfflineChangesSurviveAnAppRestart() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        online = false
        try await store.addPersonal(amountMinor: 500, category: .dining, title: "Coffee", note: nil, spentAt: Date(), userId: me)

        // A new launch: fresh store and queue, same device.
        let relaunchedSync = OfflineSync()
        relaunchedSync.isEnabled = { true }
        relaunchedSync.isOnline = { [unowned self] in self.online }
        relaunchedSync.makeExpenseRepository = { LocalExpenseRepository() }
        let relaunched = ExpenseStore()
        relaunched.sync = relaunchedSync
        await relaunched.refresh(userId: me)

        XCTAssertEqual(relaunched.expenses.map(\.title), ["Coffee"])
        XCTAssertEqual(relaunchedSync.pendingChanges(for: me).count, 1)
    }

    func testTheHistoryKeepsAChangeTheServerCertainlyLacks() async {
        let expense = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500), ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        func previews() -> [ExpenseHistoryWrites.Preview.Kind] {
            sync.historyWrites(for: expense.id, userId: me, staged: nil).previews.map(\.kind)
        }
        let server = SlowExpenseRepository()
        await server.configure(failing: [.create], failure: .cannotConnectToHost)
        sync.makeExpenseRepository = { server }

        _ = try? await sync.submit(.saveExpense(expense, isNew: true, rule: nil), userId: me, failureEvent: "test")
        XCTAssertEqual(previews(), [.shared], "The first attempt never left the device")
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [.shared], "Nor did the retry")
        XCTAssertEqual(sync.changes.first?.mayHaveBeenSent, true)

        await server.configure(failing: [.create], failure: .networkConnectionLost)
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [], "The server may have saved it")
        await server.configure(failing: [.create], failure: .cannotConnectToHost)
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [], "A later failure doesn't settle the earlier one")

        // The write goes through and only the version read after it fails.
        await server.configure(failing: [.fetchByIds], failure: .cannotConnectToHost)
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [], "Saved, so the history itself lists it")
    }

    func testTheHistoryKeepsAnEditWhoseCreateHadAlreadyArrived() async throws {
        var expense = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500), ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        func previews() -> [ExpenseHistoryWrites.Preview.Kind] {
            sync.historyWrites(for: expense.id, userId: me, staged: nil).previews.map(\.kind)
        }
        let server = SlowExpenseRepository()
        sync.makeExpenseRepository = { server }
        await server.configure(droppingAnswer: [.create])
        _ = try await sync.submit(.saveExpense(expense, isNew: true, rule: nil), userId: me, failureEvent: "test")
        expense.title = "Dinner"
        sync.enqueue(.saveExpense(expense, isNew: false, rule: nil), userId: me)
        XCTAssertEqual(previews(), [.edited])

        // The create is refused as a repeat, then the edit that follows can't connect.
        await server.configure(failing: [.update], failure: .cannotConnectToHost)
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [.edited])
        // Here the edit isn't even tried.
        await server.configure(failing: [.fetchByIds])
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [.edited])

        await server.configure(droppingAnswer: [.update])
        await sync.flush(userId: me)
        XCTAssertEqual(previews(), [], "The server may have saved the edit")
    }

    func testTheDemoStartingMidSyncLeavesTheRestInTheQueue() async throws {
        let store = makeStore()
        online = false
        for title in ["Bread", "Milk"] {
            try await store.addPersonal(amountMinor: 900, category: .groceries, title: title, note: nil, spentAt: Date(), userId: me)
        }
        var demoStarted = false
        sync.isEnabled = { !demoStarted }
        sync.makeExpenseRepository = {
            demoStarted = true
            return LocalExpenseRepository()
        }
        online = true

        await sync.flush(userId: me)

        XCTAssertEqual(sync.changes.count, 1, "The second change waits for its own account")
    }

    func testDeletingAnExpenseAddedOfflineLeavesNothingToSync() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        online = false
        try await store.addPersonal(amountMinor: 900, category: .transport, title: "Taxi", note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)

        await store.delete(id: id, userId: me)

        XCTAssertTrue(store.expenses.isEmpty)
        XCTAssertTrue(sync.changes.isEmpty)
    }

    func testAnEditMadeOfflineSyncs() async throws {
        let store = makeStore()
        try await store.addPersonal(amountMinor: 1000, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)
        online = false

        try await store.update(expenseId: id, amountMinor: 1500, category: .groceries, title: "Big shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        XCTAssertEqual(store.expenses.first?.amountMinor, 1500)
        XCTAssertEqual(sync.pendingExpenseIds, [id])

        online = true
        await store.refresh(userId: me)

        let stored = try await repository.fetchExpenses(ids: [id])
        XCTAssertEqual(stored.first?.amountMinor, 1500)
        XCTAssertEqual(stored.first?.title, "Big shop")
        XCTAssertTrue(sync.changes.isEmpty)
    }

    func testAnEditCanChangeTheCurrencyAndOtherwiseKeepsIt() async throws {
        let store = makeStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)

        try await store.update(expenseId: id, amountMinor: 1000, currency: "USD", category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        var stored = try await repository.fetchExpenses(ids: [id])
        XCTAssertEqual(stored.first?.money, Money(amountMinor: 1000, currencyCode: "USD"))

        try await store.update(expenseId: id, amountMinor: 1200, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        stored = try await repository.fetchExpenses(ids: [id])
        XCTAssertEqual(stored.first?.money, Money(amountMinor: 1200, currencyCode: "USD"))
    }

    func testASecondOfflineEditAfterAnOnlineEditStartsFromTheCurrentVersion() async throws {
        let store = makeStore()
        try await store.addPersonal(amountMinor: 1000, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)

        online = false
        try await store.update(expenseId: id, amountMinor: 1500, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        online = true
        await store.refresh(userId: me)

        try await store.update(expenseId: id, amountMinor: 1600, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        online = false
        try await store.update(expenseId: id, amountMinor: 1700, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])
        online = true
        await store.refresh(userId: me)

        let stored = try await repository.fetchExpenses(ids: [id])
        XCTAssertEqual(stored.first?.amountMinor, 1700)
        XCTAssertTrue(sync.changes.isEmpty)
        XCTAssertNotEqual(sync.notice?.kind, .failed)
    }

    func testAnOfflineEditOfAnExpenseChangedElsewhereIsDroppedWithAMessage() async throws {
        let store = makeStore()
        try await store.addPersonal(amountMinor: 1000, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        var original = try XCTUnwrap(store.expenses.first)
        online = false
        try await store.update(expenseId: original.id, amountMinor: 1500, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])

        // Another device saves a different change first.
        original.amountMinor = 3000
        original.shares = [ExpenseShareRecord(userId: me, amountMinor: 3000)]
        _ = try await repository.update(original)

        online = true
        await store.refresh(userId: me)

        XCTAssertEqual(sync.notice?.kind, .failed)
        XCTAssertTrue(sync.notice?.message.contains("changed on another device") ?? false)
        XCTAssertTrue(sync.changes.isEmpty)
        XCTAssertEqual(store.expenses.first?.amountMinor, 3000)
    }

    func testAnEditWhoseFirstAttemptAlreadySavedCountsAsSynced() async throws {
        let store = makeStore()
        try await store.addPersonal(amountMinor: 1000, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)
        online = false
        try await store.update(expenseId: id, amountMinor: 1500, category: .groceries, title: "Shop", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [])

        // The earlier attempt reached storage, but its answer never came back.
        guard case let .saveExpense(edited, _, _) = try XCTUnwrap(sync.changes.first).change else { return XCTFail("Expected a save") }
        _ = try await repository.update(edited)

        online = true
        await store.refresh(userId: me)

        XCTAssertEqual(sync.notice?.kind, .synced)
        XCTAssertEqual(store.expenses.first?.amountMinor, 1500)
    }

    func testAnAnswerGivenOfflineIsNotSentWhenTheShareChangedMeanwhile() async throws {
        var expense = sharedExpense(1000, createdBy: partner, shares: [
            ExpenseShareRecord(userId: partner, amountMinor: 500),
            ExpenseShareRecord(userId: me, amountMinor: 500, status: .pending)
        ])
        expense = try await repository.creating(expense)
        let store = makeStore()
        await store.refresh(userId: me)
        online = false

        await store.respondToShare(expenseId: expense.id, userId: me, action: .accept)
        XCTAssertEqual(store.expenses.first?.shareStatus(for: me), .accepted)
        XCTAssertEqual(store.historyWrites(for: expense.id, userId: me).previews.map(\.kind), [.accepted])

        // The creator changes the amounts before the answer syncs.
        expense.amountMinor = 2000
        expense.shares = [
            ExpenseShareRecord(userId: partner, amountMinor: 1000),
            ExpenseShareRecord(userId: me, amountMinor: 1000, status: .pending)
        ]
        _ = try await repository.update(expense)

        online = true
        await store.refresh(userId: me)

        XCTAssertEqual(sync.notice?.kind, .failed)
        XCTAssertTrue(store.historyWrites(for: expense.id, userId: me).previews.isEmpty)
        let stored = try await repository.fetchExpenses(ids: [expense.id])
        XCTAssertEqual(stored.first?.shareStatus(for: me), .pending)
    }

    func testAnAnswerGivenOfflineIsNotSentWhenTheCurrencyChangedMeanwhile() async throws {
        var expense = sharedExpense(1000, createdBy: partner, shares: [
            ExpenseShareRecord(userId: partner, amountMinor: 500),
            ExpenseShareRecord(userId: me, amountMinor: 500, status: .pending)
        ])
        expense = try await repository.creating(expense)
        let store = makeStore()
        await store.refresh(userId: me)
        online = false
        await store.respondToShare(expenseId: expense.id, userId: me, action: .accept)

        // The same number, in another currency.
        expense.currency = expense.currency == "USD" ? "EUR" : "USD"
        _ = try await repository.update(expense)
        online = true
        await store.refresh(userId: me)

        XCTAssertEqual(sync.notice?.kind, .failed)
        let stored = try await repository.fetchExpenses(ids: [expense.id])
        XCTAssertEqual(stored.first?.shareStatus(for: me), .pending)
    }

    func testSuggestingAnEditNeedsAConnection() async throws {
        let store = makeStore()
        let expense = sharedExpense(1000, createdBy: partner, shares: [
            ExpenseShareRecord(userId: partner, amountMinor: 500),
            ExpenseShareRecord(userId: me, amountMinor: 500)
        ])
        online = false

        do {
            try await store.proposeEdit(ExpenseEditProposal(
                expenseId: expense.id, proposedBy: me, amountMinor: 1200, category: .dining, spentAt: Date(), paidBy: partner, shares: expense.shares
            ), for: expense, userId: me)
            XCTFail("Expected an offline error")
        } catch {
            XCTAssertEqual(error.localizedDescription, OfflineError.requiresConnection.localizedDescription)
        }
    }

    func testASettlementRecordedOfflineKeepsTheBalancesItWasBasedOn() async throws {
        let store = BalanceStore()
        store.sync = sync
        online = false
        let settlement = Settlement(netMinor: -39_350, balances: [Money(amountMinor: -10_000, currencyCode: "EUR"), Money(amountMinor: 5_000)])

        try await store.record(PendingRepayment(
                personId: partner, isReceived: false, amountMinor: 39_400, currencyCode: "PLN", paidAt: Date(), settlement: settlement
            ), userId: me)

        guard case let .repayment(repayment) = try XCTUnwrap(sync.changes.first).change else { return XCTFail("Expected a repayment") }
        XCTAssertEqual(repayment.settlement, settlement)
        XCTAssertEqual(try JSONDecoder().decode(PendingRepayment.self, from: JSONEncoder().encode(repayment)), repayment)

        do {
            try await store.record(PendingRepayment(
                personId: partner, isReceived: false, amountMinor: 100, currencyCode: "PLN", paidAt: Date(), settlement: settlement
            ), userId: me)
            XCTFail("A second settlement of the same balances would be refused once online")
        } catch BalanceRepositoryError.earlierRepaymentWaiting {}
        XCTAssertEqual(sync.changes.count, 1)
    }

    func testAPaymentTheServerWouldRefuseAsTooSmallIsNotQueued() async throws {
        let store = BalanceStore()
        store.sync = sync
        online = false
        let settlement = Settlement(netMinor: -40_000, balances: [Money(amountMinor: -10_000, currencyCode: "EUR")])

        do {
            try await store.record(PendingRepayment(
                personId: partner, isReceived: false, amountMinor: 1, currencyCode: "PLN", paidAt: Date(), settlement: settlement
            ), userId: me)
            XCTFail("One grosz changes nothing in euros")
        } catch BalanceRepositoryError.paymentTooSmall {}
        XCTAssertTrue(sync.changes.isEmpty)
    }

    func testARepaymentRecordedOfflineWaitsOnTheDevice() async throws {
        let store = BalanceStore()
        store.sync = sync
        online = false

        try await store.record(PendingRepayment(
            personId: partner, isReceived: false, amountMinor: 500, currencyCode: "PLN", note: "Pizza", paidAt: Date()
        ), userId: me)

        guard case let .repayment(repayment) = try XCTUnwrap(sync.changes.first).change else { return XCTFail("Expected a repayment") }
        XCTAssertEqual(repayment.personId, partner)
        XCTAssertEqual(repayment.amountMinor, 500)
        XCTAssertFalse(repayment.isReceived)
        XCTAssertEqual(sync.notice?.kind, .savedOffline)
    }

    // MARK: Leaving the app mid-save

    func testAChangeBeingSentIsKeptOnTheDeviceUntilTheServerAnswers() async throws {
        let store = makeStore()
        await store.refresh(userId: me)
        var keptWhileSending: Int?
        let change = PendingChange.saveExpense(personalExpense(700), isNew: true, rule: nil)

        try await sync.perform(change, userId: me) {
            keptWhileSending = OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.inFlightKey, userId: me)?.count
        }

        XCTAssertEqual(keptWhileSending, 1)
        XCTAssertNil(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.inFlightKey, userId: me), "An answered change leaves nothing behind")
        XCTAssertTrue(sync.changes.isEmpty)
    }

    func testASaveCutOffByTheAppEndingIsSentOnTheNextLaunch() async throws {
        // iOS ended Loam while this save was on its way: only the copy on the device is left.
        let expense = personalExpense(1800)
        OfflineCache.save([PendingChangeEntry(change: .saveExpense(expense, isNew: true, rule: nil))], key: OfflineCache.inFlightKey, userId: me)

        let relaunched = makeStore()
        await relaunched.refresh(userId: me)

        let stored = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(stored.map(\.id), [expense.id])
        XCTAssertEqual(relaunched.expenses.map(\.id), [expense.id])
        XCTAssertTrue(sync.changes.isEmpty)
        XCTAssertNil(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.inFlightKey, userId: me))
    }

    func testACutOffSaveJoinsTheQueueInTheOrderItWasMade() async throws {
        online = false
        let first = personalExpense(100)
        var cutOff = PendingChangeEntry(change: .saveExpense(first, isNew: true, rule: nil))
        cutOff.queuedAt = Date(timeIntervalSinceNow: -60)
        OfflineCache.save([cutOff], key: OfflineCache.inFlightKey, userId: me)
        let second = personalExpense(200)
        OfflineCache.save([PendingChangeEntry(change: .saveExpense(second, isNew: true, rule: nil))], key: OfflineCache.pendingChangesKey, userId: me)

        let ids = sync.pendingChanges(for: me).compactMap(\.expenseId)

        XCTAssertEqual(ids, [first.id, second.id])
    }

    func testACutOffSaveThatIsAlreadyQueuedIsNotQueuedTwice() {
        // iOS ended Loam between queueing the change and clearing its in-flight copy.
        let entry = PendingChangeEntry(change: .saveExpense(personalExpense(300), isNew: true, rule: nil))
        OfflineCache.save([entry], key: OfflineCache.pendingChangesKey, userId: me)
        OfflineCache.save([PendingChangeEntry(change: entry.change)], key: OfflineCache.inFlightKey, userId: me)

        XCTAssertEqual(sync.pendingChanges(for: me).count, 1)
        XCTAssertNil(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.inFlightKey, userId: me))
    }

    func testAServerHiccupKeepsTheChangeForLater() {
        func http(_ status: Int) -> HTTPError {
            HTTPError(data: Data(), response: HTTPURLResponse(url: URL(string: "https://loam.test")!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertTrue(OfflineSync.shouldRetryLater(URLError(.networkConnectionLost)))
        XCTAssertTrue(OfflineSync.shouldRetryLater(http(503)))
        XCTAssertTrue(OfflineSync.shouldRetryLater(http(429)))
        XCTAssertTrue(OfflineSync.shouldRetryLater(http(401)))
        XCTAssertTrue(OfflineSync.shouldRetryLater(PostgrestError(code: "57014", message: "canceling statement due to statement timeout")))
        XCTAssertTrue(OfflineSync.shouldRetryLater(PostgrestError(code: "PGRST002", message: "Could not query the database")))
        XCTAssertTrue(OfflineSync.shouldRetryLater(PostgrestError(message: "Too many requests")), "A gateway or rate limit sends no database code")
        XCTAssertFalse(OfflineSync.shouldRetryLater(http(400)))
        XCTAssertFalse(OfflineSync.shouldRetryLater(PostgrestError(code: "P0001", message: "Expense not found")))
        XCTAssertFalse(OfflineSync.shouldRetryLater(ExpenseRepositoryError.conflict))
    }

    // MARK: Queue

    func testEditsToAQueuedExpenseFoldIntoOneChange() {
        var expense = personalExpense(1000)
        var queue = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: [])
        expense.amountMinor = 2000
        queue = PendingChange.enqueue(.saveExpense(expense, isNew: false, rule: nil), into: queue)

        XCTAssertEqual(queue.count, 1)
        guard case let .saveExpense(saved, isNew, _) = queue[0].change else { return XCTFail("Expected a save") }
        XCTAssertTrue(isNew, "Still a new expense to the server")
        XCTAssertEqual(saved.amountMinor, 2000)
    }

    func testARetriedSendGoesAheadOfALaterEditInsteadOfOverwritingIt() {
        var expense = personalExpense(1000)
        expense.amountMinor = 3000
        let later = PendingChange.saveExpense(expense, isNew: false, rule: nil)
        expense.amountMinor = 2000
        let earlier = PendingChange.saveExpense(expense, isNew: false, rule: nil)

        let queue = PendingChange.enqueue(earlier, into: PendingChange.enqueue(later, into: []), retrying: true)

        XCTAssertEqual(queue.map(\.change), [earlier, later], "The newer edit is sent last, so it wins")
    }

    func testALateSaveForASignedOutAccountWaitsInItsOwnQueue() {
        _ = sync.pendingChanges(for: me)
        sync.reset()
        _ = sync.pendingChanges(for: partner)

        sync.enqueue(.saveExpense(personalExpense(400), isNew: true, rule: nil), userId: me)

        XCTAssertTrue(sync.changes.isEmpty, "The signed-in account's queue is untouched")
        XCTAssertEqual(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.pendingChangesKey, userId: me)?.count, 1)
    }

    func testDeletingAnEditedExpenseSendsOnlyTheDeletion() {
        let expense = personalExpense(1000)
        var queue = PendingChange.enqueue(.saveExpense(expense, isNew: false, rule: nil), into: [])
        queue = PendingChange.enqueue(.deleteExpense(expense, recurringMode: nil), into: queue)

        XCTAssertEqual(queue.map(\.change), [.deleteExpense(expense, recurringMode: nil)])
    }

    func testDeletingANewExpenseDropsAQueuedRefundToo() {
        let expense = personalExpense(1000)
        var queue = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: [])
        var refunded = expense
        refunded.refundedAt = Date()
        queue = PendingChange.enqueue(.markRefunded(refunded, refunded: true), into: queue)
        XCTAssertEqual(queue.count, 2)

        queue = PendingChange.enqueue(.deleteExpense(expense, recurringMode: nil), into: queue)
        XCTAssertTrue(queue.isEmpty, "Create never reached the server, so refund must not sync either")
    }

    func testDeletingANewExpenseTheServerMayHaveSendsTheDelete() {
        let expense = personalExpense(1000)
        let queue = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: [], retrying: true)

        let updated = PendingChange.enqueue(.deleteExpense(expense, recurringMode: nil), into: queue)

        XCTAssertEqual(updated.map(\.change), [
            .saveExpense(expense, isNew: true, rule: nil),
            .deleteExpense(expense, recurringMode: nil),
        ])
    }

    func testAnExpenseWhoseSyncWasCutOffIsStillDeletedOnTheServer() async throws {
        let repository = SlowExpenseRepository()
        await repository.configure(latency: .milliseconds(500))
        sync.makeExpenseRepository = { repository }
        let expense = personalExpense(1000)
        sync.enqueue(.saveExpense(expense, isNew: true, rule: nil), userId: me)
        let flush = Task { await sync.flush(userId: me) }
        while await repository.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        // A new launch while the create is unanswered, as after iOS ends the app mid-send.
        let relaunched = OfflineSync()
        relaunched.isEnabled = { true }
        relaunched.isOnline = { false }
        _ = relaunched.pendingChanges(for: me)
        relaunched.enqueue(.deleteExpense(expense, recurringMode: nil), userId: me)

        XCTAssertEqual(relaunched.pendingChanges(for: me), [
            .saveExpense(expense, isNew: true, rule: nil),
            .deleteExpense(expense, recurringMode: nil),
        ])
        _ = await flush.value
    }

    func testAnEditAfterTheCreateBeingSentIsQueuedAsAnEdit() {
        var expense = personalExpense(1000)
        let queue = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: [])
        expense.amountMinor = 2000

        let updated = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: queue, sending: queue[0].id)

        XCTAssertEqual(updated.count, 2)
        guard case let .saveExpense(_, isNew, _) = updated[1].change else { return XCTFail("Expected a save") }
        XCTAssertFalse(isNew)
    }

    func testQueuedChangesShowOnTopOfTheLoadedMonth() {
        let kept = personalExpense(100, spentAt: Date())
        let deleted = personalExpense(200, spentAt: Date())
        var moved = personalExpense(300, spentAt: Date())
        let added = personalExpense(400, spentAt: Date())
        let declined = sharedExpense(1000, createdBy: partner, shares: [
            ExpenseShareRecord(userId: partner, amountMinor: 500),
            ExpenseShareRecord(userId: me, amountMinor: 500, status: .pending)
        ])
        let loaded = [kept, deleted, moved, declined]
        moved.spentAt = AppPreferences.calendar.date(byAdding: .month, value: -2, to: Date())!

        let changes: [PendingChange] = [
            .deleteExpense(deleted, recurringMode: nil),
            .saveExpense(moved, isNew: false, rule: nil),
            .saveExpense(added, isNew: true, rule: nil),
            .respondToShare(declined, action: .reject)
        ]
        let shown = PendingChange.apply(changes, to: loaded, userId: me, period: .currentMonth)

        XCTAssertEqual(Set(shown.map(\.id)), [kept.id, added.id])
        XCTAssertEqual(PendingChange.apply(changes, to: shown, userId: me, period: .currentMonth).map(\.id), shown.map(\.id), "Applying twice changes nothing")
    }

    // MARK: Saved copies

    func testSavedCopiesRoundTripAndSignOutKeepsUnsyncedChanges() throws {
        let expense = personalExpense(1234)
        OfflineCache.save([expense], key: "expenses-test", userId: me)
        XCTAssertEqual(OfflineCache.load([ExpenseRecord].self, key: "expenses-test", userId: me), [expense])

        sync.enqueue(.saveExpense(expense, isNew: true, rule: nil), userId: me)
        OfflineCache.removeSnapshots(for: me)

        XCTAssertNil(OfflineCache.load([ExpenseRecord].self, key: "expenses-test", userId: me))
        XCTAssertEqual(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.pendingChangesKey, userId: me)?.count, 1)

        OfflineCache.removeAll(for: me)
        XCTAssertNil(OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.pendingChangesKey, userId: me))
    }

    func testOnlyConnectionFailuresCountAsOffline() {
        XCTAssertTrue(Connectivity.isOfflineError(URLError(.notConnectedToInternet)))
        XCTAssertTrue(Connectivity.isOfflineError(URLError(.timedOut)))
        XCTAssertTrue(Connectivity.isOfflineError(NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)])))
        XCTAssertFalse(Connectivity.isOfflineError(URLError(.cancelled)))
        XCTAssertFalse(Connectivity.isOfflineError(ExpenseRepositoryError.conflict))
    }
}
