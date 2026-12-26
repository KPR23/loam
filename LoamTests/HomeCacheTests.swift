import XCTest
@testable import Loam

/// How long Home takes to show a month over a connection where every request takes 300 ms.
@MainActor
final class HomeCacheTests: SlowStoreTestCase {
    private let latency = Duration.milliseconds(300)

    /// Loads the current month once, so it is saved on the device.
    private func saveCurrentMonth(_ expenses: [ExpenseRecord]? = nil) async throws {
        await repository.configure(fixedMonth: expenses)
        if expenses == nil {
            _ = try await repository.create(expense(700, title: "Bread"))
        }
        await makeStore().refresh(userId: me)
    }

    private func timeToFirstContent(_ label: String, hanging: Set<SlowExpenseRepository.Method> = [], fixedMonth: [ExpenseRecord]? = nil) async {
        await repository.configure(latency: latency, hanging: hanging, fixedMonth: fixedMonth)
        let store = await makeStore()
        let start = ContinuousClock.now
        let load = Task { await store.refresh(userId: me) }
        let time = await milliseconds(since: start, until: { !store.isLoadingMonth && !store.expenses.isEmpty })
        report(label, time, calls: await repository.calls)
        load.cancel()
        await load.value
    }

    func testTimeToFirstContentForASavedMonth() async throws {
        try await saveCurrentMonth()
        await timeToFirstContent("saved month, time to first content")
    }

    func testTimeToFirstContentForAMonthNeverLoaded() async throws {
        _ = try await repository.create(expense(700, title: "Bread"))
        await timeToFirstContent("month never loaded, time to first content")
    }

    func testTimeToFirstContentForASavedMonthOf1000Expenses() async throws {
        let month = (1...1000).map { expense($0, title: "Expense \($0)") }
        try await saveCurrentMonth(month)
        await timeToFirstContent("saved month of 1000 expenses, time to first content", fixedMonth: month)
    }

    func testTimeToFirstContentWhenNoRequestEverReturns() async throws {
        try await saveCurrentMonth()
        await timeToFirstContent("saved month, no request returns, time to first content", hanging: Set(SlowExpenseRepository.Method.allCases))
    }

    func testSwitchingMonthWhileLoadingNeverShowsTheOtherMonth() async throws {
        _ = try await repository.create(expense(700, title: "This month"))
        _ = try await repository.create(expense(900, title: "Last month", spentAt: lastMonth))
        await makeStore().refresh(userId: me)
        await repository.configure(latency: latency)
        let store = await makeStore()

        let first = Task { await store.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(450))
        let second = Task { await store.setPeriod(DatePeriod(from: lastMonth), userId: me) }
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(25))
            if store.period != .currentMonth, !store.isLoadingMonth {
                XCTAssertEqual(store.expenses.map(\.title), ["Last month"])
            }
        }
        await first.value
        await second.value
        XCTAssertEqual(store.expenses.map(\.title), ["Last month"])
    }

    func testSwitchingAccountNeverShowsTheFirstAccountsMonth() async throws {
        try await saveCurrentMonth()
        await repository.configure(latency: latency)
        let store = await makeStore()
        await store.refresh(userId: me)

        let load = Task { await store.refresh(userId: partner) }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertTrue(store.isLoadingMonth || store.expenses.isEmpty)
        }
        await load.value
        XCTAssertTrue(store.expenses.isEmpty)
    }
}
