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
            splitMode: .equal, paidBy: me, partnerUserIds: [partner]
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
        await settle(store)
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
    }

    func testTimeForSaveOfASplitToReturn() async throws {
        let store = await loadedStore()
        await repository.configure(latency: latency)
        _ = await time("add split expense, time for Save to return") { try await self.addSplit(to: store) }
        await settle(store)
        XCTAssertEqual(store.expenses.map(\.title), ["Dinner"])
    }

    func testTimeForSaveToReturnInAMonthOf1000Expenses() async throws {
        let month = (1...1000).map { expense($0, title: "Expense \($0)") }
        let store = await loadedStore(fixedMonth: month)
        await repository.configure(latency: latency, fixedMonth: month)
        _ = await time("add to a month of 1000 expenses, time for Save to return") { try await self.add("Bread", to: store) }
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
}
