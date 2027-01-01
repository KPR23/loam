import XCTest
@testable import Loam

/// How long Save takes over a connection where every request takes 300 ms.
@MainActor
final class FasterSaveTests: SlowStoreTestCase {
    private let latency = Duration.milliseconds(300)

    /// A store showing this month, as it is when the member opens the Add tab.
    private func loadedStore(fixedMonth: [ExpenseRecord]? = nil) async -> ExpenseStore {
        await repository.configure(fixedMonth: fixedMonth)
        let store = await makeStore()
        await store.refresh(userId: me)
        return store
    }

    private func add(_ title: String, to store: ExpenseStore, spentAt: Date = Date()) async throws {
        try await store.addPersonal(
            amountMinor: 1250, currency: AppPreferences.defaultCurrencyCode, category: .groceries,
            title: title, note: nil, spentAt: spentAt, userId: me
        )
    }

    private func addSplit(to store: ExpenseStore) async throws {
        try await store.addSplit(
            amountMinor: 1000, currency: AppPreferences.defaultCurrencyCode, category: .dining,
            title: "Dinner", note: nil, spentAt: Date(), userId: me,
            paidBy: me, partnerUserIds: [partner]
        )
    }

    /// Times `save`, giving up after 4 s. Returns the time and the requests made before it returned.
    private func time(_ label: String, _ save: @escaping @MainActor () async throws -> Void) async -> Int? {
        var returned = false
        let start = ContinuousClock.now
        let task = Task {
            try await save()
            returned = true
        }
        let time = await milliseconds(since: start, until: { returned })
        report(label, time, calls: await repository.calls)
        XCTAssertNotNil(time)
        task.cancel()
        _ = await task.result
        return time
    }

    /// Waits for the reload a save starts to finish.
    private func settle(_ store: ExpenseStore) async {
        try? await Task.sleep(for: .milliseconds(100))
        _ = await milliseconds(since: .now, until: { !store.isLoading }, limit: .seconds(10))
    }

    func testTimeForSaveToReturn() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        _ = await time("add expense, time for Save to return") { try await self.add("Bread", to: store) }
        XCTAssertTrue(store.isLoading, "Save must not wait for the reload")
        await settle(store)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
    }

    func testTimeForSaveOfASplitToReturn() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        _ = await time("add split expense, time for Save to return") { try await self.addSplit(to: store) }
        XCTAssertTrue(store.isLoading, "Save must not wait for the reload")
        await settle(store)
        XCTAssertEqual(store.expenses.map(\.title), ["Dinner"])
    }

    func testTimeForSaveToReturnInAMonthOf1000Expenses() async throws {
        let month = (1...1000).map { expense($0, title: "Expense \($0)") }
        let store = await loadedStore(fixedMonth: month)
        await repository.configure(latency: latency, fixedMonth: month)
        _ = await time("add to a month of 1000 expenses, time for Save to return") { try await self.add("Bread", to: store) }
        XCTAssertTrue(store.isLoading, "Save must not wait for the reload")
        // The reload must not outlive the test and its cache folder.
        await settle(store)
    }

    func testTimeForSaveToReturnWhenNoReadEverReturns() async throws {
        let store = await loadedStore()
        let writes: Set<SlowExpenseRepository.Method> = [.create]
        await repository.configure(latency: latency, hanging: Set(SlowExpenseRepository.Method.allCases).subtracting(writes))
        _ = await time("add expense, no read returns, time for Save to return") { try await self.add("Bread", to: store) }
    }

    func testAConnectionDroppingMidSaveNeitherLosesNorDuplicatesTheExpense() async throws {
        let store = await loadedStore()
        await repository.configure(droppingAnswer: [.create])
        try await add("Bread", to: store)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])

        await repository.configure()
        await store.refresh(userId: me)

        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertTrue(store.sync.pendingChanges(for: me).isEmpty)
        let stored = try await repository.fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(stored.map(\.title), ["Bread"])
    }

    func testASlowSaveFinishingAfterSignOutLeavesTheStoreEmpty() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        store.createTimeout = .milliseconds(50)
        try await add("Bread", to: store)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])

        await store.refresh(userId: nil)
        // Long enough for the save to end and a wrong reload to answer.
        try await Task.sleep(for: .seconds(2))

        XCTAssertTrue(store.expenses.isEmpty)
    }

    func testAWriteFinishingAfterSignOutLeavesTheStoreEmpty() async throws {
        let store = await loadedStore()
        try await add("Bread", to: store)
        let bread = try XCTUnwrap(store.expenses.first)
        await repository.configure(latency: latency)
        let refund = Task { await store.markRefunded(id: bread.id, refunded: true, userId: me) }
        try await Task.sleep(for: .milliseconds(50))

        await store.refresh(userId: nil)
        await refund.value

        XCTAssertTrue(store.expenses.isEmpty)
        XCTAssertFalse(store.hasLoadedPeriod)
        let stored = try await repository.fetchExpenses(ids: [bread.id])
        XCTAssertEqual(stored.first?.isRefunded, true)
    }

    func testTheExpenseShowsAsSoonAsSaveReturns() async throws {
        let store = await loadedStore()
        var balancesMarkedStale = 0
        store.onExpensesReloaded = { balancesMarkedStale += 1 }
        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases).subtracting([.create]))

        try await add("Bread", to: store)

        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)
        XCTAssertEqual(balancesMarkedStale, 1)
    }

    func testALoadStartedBeforeTheSaveDoesNotRemoveTheExpense() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        // Reads the month before the expense exists, and answers after Save returns.
        let load = Task { await store.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(350))
        await repository.configure()

        try await add("Bread", to: store)

        for _ in 0..<40 {
            XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
            try await Task.sleep(for: .milliseconds(25))
        }
        await load.value
        await settle(store)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
    }

    func testSwitchingMonthWhileSavingKeepsTheExpenseInItsOwnMonth() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        let save = Task { try await self.add("Bread", to: store) }
        try await Task.sleep(for: .milliseconds(100))
        store.applyPeriod(DatePeriod(from: lastMonth))
        let load = Task { await store.refresh(userId: me) }
        try await save.value
        await load.value
        await settle(store)
        XCTAssertTrue(store.expenses.isEmpty)

        await store.setPeriod(.currentMonth, userId: me)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
    }

    func testSwitchingAccountWhileSavingKeepsTheNewAccountsScreen() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        let save = Task { try await self.add("Bread", to: store) }
        try await Task.sleep(for: .milliseconds(100))
        let load = Task { await store.refresh(userId: partner) }
        try await save.value
        await load.value
        await settle(store)
        XCTAssertTrue(store.expenses.isEmpty)
    }

    func testAnExpenseSavedForAnotherMonthIsInItsSavedCopy() async throws {
        let store = await loadedStore()
        await store.setPeriod(DatePeriod(from: lastMonth), userId: me)
        await store.setPeriod(.currentMonth, userId: me)

        try await add("Last month's", to: store, spentAt: lastMonth)
        await settle(store)
        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases))
        store.applyPeriod(DatePeriod(from: lastMonth))
        let load = Task { await store.refresh(userId: me) }
        _ = await milliseconds(since: .now, until: { !store.isLoadingMonth })

        XCTAssertEqual(store.expenses.map(\.title), ["Last month's"])
        load.cancel()
        await load.value
    }

    func testANewRecurringExpenseIsMarkedAsTheFirstOneAtOnce() async throws {
        let store = await loadedStore()
        let today = AppPreferences.calendar.startOfDay(for: Date())
        let rule = RecurringRuleRecord(ownerUserId: me, amountMinor: 1250, category: .groceries, intervalUnit: .month, startDate: today)
        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases).subtracting([.createRecurring]))

        try await store.addPersonal(amountMinor: 1250, category: .groceries, note: nil, spentAt: today, userId: me, recurring: rule)

        XCTAssertTrue(store.isInitialRecurringOccurrence(try XCTUnwrap(store.expenses.first)))
    }
}
