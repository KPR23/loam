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
        XCTAssertNotNil(time)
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
            XCTAssertTrue(store.expenses.isEmpty)
        }
        await load.value
        XCTAssertTrue(store.expenses.isEmpty)
    }
    func testADeleteStaysDeletedWhenTheReloadAfterItFails() async throws {
        try await saveCurrentMonth()
        let store = await makeStore()
        await store.refresh(userId: me)
        let id = try XCTUnwrap(store.expenses.first?.id)

        await repository.configure(failing: [.fetchMonth])
        await store.delete(id: id, userId: me)

        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases))
        let relaunched = await makeStore()
        let load = Task { await relaunched.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(relaunched.expenses.isEmpty)
        load.cancel()
        await load.value
    }

    /// What a relaunch shows from the device alone.
    private func titlesAfterRelaunchWithNoAnswer() async throws -> [String] {
        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases))
        let store = await makeStore()
        let load = Task { await store.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(200))
        let titles = store.expenses.compactMap(\.title)
        load.cancel()
        await load.value
        return titles
    }

    func testAnEditThatMovesMonthsLeavesTheOldMonthsSavedCopy() async throws {
        try await saveCurrentMonth()
        let store = await makeStore()
        await store.refresh(userId: me)
        let bread = try XCTUnwrap(store.expenses.first)

        try await store.update(
            expenseId: bread.id, amountMinor: bread.amountMinor, category: .groceries, title: "Bread",
            note: nil, spentAt: lastMonth, userId: me, splitMode: .equal, paidBy: me, partnerUserIds: []
        )

        let titles = try await titlesAfterRelaunchWithNoAnswer()
        XCTAssertEqual(titles, [])
    }

    func testAnExpenseAddedOfflineStaysInTheSavedMonthOnceSent() async throws {
        try await saveCurrentMonth()
        // A store that has loaded nothing, as in an Apple Pay or Siri launch.
        let store = await makeStore()
        store.sync.isOnline = { false }
        try await store.addPersonal(
            amountMinor: 1250, currency: AppPreferences.defaultCurrencyCode, category: .groceries,
            title: "Coffee", note: nil, spentAt: Date(), userId: me, reloads: false
        )
        store.sync.isOnline = { true }
        let sent = await store.sync.flush(userId: me)
        XCTAssertEqual(sent, 1)

        let titles = try await titlesAfterRelaunchWithNoAnswer()
        XCTAssertEqual(Set(titles), ["Bread", "Coffee"])
    }

    func testASavedMonthShowsBeforeTheServerAnswers() async throws {
        try await saveCurrentMonth()
        _ = try await repository.create(expense(900, title: "Added elsewhere"))
        await repository.configure(latency: latency)
        let store = await makeStore()

        let load = Task { await store.refresh(userId: me) }
        _ = await milliseconds(since: .now, until: { !store.expenses.isEmpty })
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 700)
        XCTAssertFalse(store.hasLoadedPeriod, "A load that stops here must run again")
        await load.value
        XCTAssertEqual(Set(store.expenses.map(\.title)), ["Bread", "Added elsewhere"])
        XCTAssertTrue(store.hasLoadedPeriod)
    }

    func testACancelledLoadKeepsTheSavedMonthAndLoadsAgain() async throws {
        try await saveCurrentMonth()
        await repository.configure(latency: latency)
        let store = await makeStore()
        let load = Task { await store.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(100))
        load.cancel()
        await load.value

        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertFalse(store.hasLoadedPeriod)
    }

    func testAFailedProposalsFetchKeepsTheSavedProposals() async throws {
        var shared = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        shared.currency = AppPreferences.defaultCurrencyCode
        _ = try await repository.create(shared)
        let proposal = ExpenseEditProposal(
            expenseId: shared.id, proposedBy: partner, baseVersion: 1, amountMinor: 800,
            category: .dining, title: nil, merchant: nil, note: nil, location: nil,
            spentAt: shared.spentAt, paidBy: me, shares: shared.shares, items: nil,
            message: nil, clearsCustomCategory: false
        )
        _ = try await repository.createEditProposal(proposal, expenseId: shared.id)
        await makeStore().refresh(userId: me)

        await repository.configure(failing: [.fetchProposals])
        await makeStore().refresh(userId: me)

        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases))
        let store = await makeStore()
        let load = Task { await store.refresh(userId: me) }
        _ = await milliseconds(since: .now, until: { !store.expenses.isEmpty })
        XCTAssertEqual(store.incomingProposals(for: me).map(\.id), [proposal.id])
        load.cancel()
        await load.value
    }

    func testRequestsWaitingForAnAnswerAreNotShownFromTheSavedCopy() async throws {
        var request = sharedExpense(1000, createdBy: partner, shares: [
            ExpenseShareRecord(userId: partner, amountMinor: 500),
            ExpenseShareRecord(userId: me, amountMinor: 500, status: .pending)
        ])
        request.currency = AppPreferences.defaultCurrencyCode
        _ = try await repository.create(request)
        _ = try await repository.create(expense(700, title: "Bread"))
        await makeStore().refresh(userId: me)

        await repository.configure(latency: latency)
        let store = await makeStore()
        let load = Task { await store.refresh(userId: me) }
        _ = await milliseconds(since: .now, until: { !store.expenses.isEmpty })
        XCTAssertEqual(store.expenses.map(\.title), ["Bread"])
        XCTAssertTrue(store.pendingAcceptanceExpenses.isEmpty)
        await load.value
        XCTAssertEqual(store.pendingAcceptanceExpenses.map(\.id), [request.id])
    }
    func testAnAnsweredProposalStaysAnsweredWhenTheListCannotBeFetchedAgain() async throws {
        var shared = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        shared.currency = AppPreferences.defaultCurrencyCode
        _ = try await repository.create(shared)
        let proposal = ExpenseEditProposal(
            expenseId: shared.id, proposedBy: partner, baseVersion: 1, amountMinor: 800,
            category: .dining, title: nil, merchant: nil, note: nil, location: nil,
            spentAt: shared.spentAt, paidBy: me, shares: shared.shares, items: nil,
            message: nil, clearsCustomCategory: false
        )
        _ = try await repository.createEditProposal(proposal, expenseId: shared.id)
        let store = await makeStore()
        await store.refresh(userId: me)
        XCTAssertEqual(store.incomingProposals(for: me).count, 1)

        // The reload after the answer gets neither the month nor the proposals.
        await repository.configure(failing: [.fetchMonth, .fetchProposals])
        await store.respondToProposal(proposalId: proposal.id, userId: me, accept: false)

        XCTAssertTrue(store.incomingProposals(for: me).isEmpty)
    }

    func testAMonthSavedInAnotherTimeZoneWaitsForTheServer() async throws {
        setTimeZonePreference("Europe/Warsaw")
        try await saveCurrentMonth()
        setTimeZonePreference("America/New_York")
        await repository.configure(hanging: Set(SlowExpenseRepository.Method.allCases))
        let store = await makeStore()
        let load = Task { await store.refresh(userId: me) }
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(store.isLoadingMonth)
        load.cancel()
        await load.value
    }
}
