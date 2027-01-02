import Foundation
@testable import Loam

/// Demo storage behind a slow connection: every call waits `latency` first, and can be told to
/// hang for good or to lose the connection, so tests can time what the person waits for.
actor SlowExpenseRepository: ExpenseRepository {
    enum Method: String, CaseIterable {
        case fetchMonth, fetchByIds, search, fetchPendingAcceptance, create, createRecurring, updateRule
        case fetchRules, fetchRule, fetchLatestRecurring, materialize, update
        case markRefunded, correctWallet, revert, delete, deleteAll, deleteFuture
        case respondToShare, setShareCategory, fetchProposals, createProposal, respondToProposal
    }

    private let wrapped = LocalExpenseRepository()
    private var latency: Duration = .zero
    private var hanging: Set<Method> = []
    private var failing: Set<Method> = []
    private var failure = URLError.Code.networkConnectionLost
    /// Fails the answer after the write went through, as a connection dropping mid-save does.
    private var droppingAnswer: Set<Method> = []
    /// Served instead of demo storage for every month, for lists too large to seed one by one.
    private var fixedMonth: [ExpenseRecord]?
    private(set) var calls: [String] = []
    private var startedAt = ContinuousClock.now
    /// Stand in for the server's answer, so a test can count the calls, order them and make them fail.
    /// `monthHandler` answers for the current month only: the store also reads the previous one, to compare.
    private var monthHandler: (@MainActor () async throws -> [ExpenseRecord])?
    private var generationHandler: (@MainActor () async throws -> Int)?
    private var rulesHandler: (@MainActor () async throws -> [RecurringRuleRecord])?

    func answer(
        month: (@MainActor () async throws -> [ExpenseRecord])? = nil,
        generation: (@MainActor () async throws -> Int)? = nil,
        rules: (@MainActor () async throws -> [RecurringRuleRecord])? = nil
    ) {
        monthHandler = month
        generationHandler = generation
        rulesHandler = rules
    }

    func configure(
        latency: Duration = .zero,
        hanging: Set<Method> = [],
        failing: Set<Method> = [],
        failure: URLError.Code = .networkConnectionLost,
        droppingAnswer: Set<Method> = [],
        fixedMonth: [ExpenseRecord]? = nil
    ) {
        self.latency = latency
        self.hanging = hanging
        self.failing = failing
        self.failure = failure
        self.droppingAnswer = droppingAnswer
        self.fixedMonth = fixedMonth
        calls = []
        startedAt = .now
    }

    private func wait(_ method: Method) async throws {
        let elapsed = (ContinuousClock.now - startedAt) / .milliseconds(1)
        calls.append("\(method.rawValue)@\(Int(elapsed))")
        if hanging.contains(method) { try await Task.sleep(for: .seconds(3600)) }
        try await Task.sleep(for: latency)
        if failing.contains(method) { throw URLError(failure) }
    }

    private func answer(_ method: Method) throws {
        if droppingAnswer.contains(method) { throw URLError(.networkConnectionLost) }
    }

    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord] {
        if let monthHandler, period.contains(Date()) { return try await monthHandler() }
        // Read when asked, answered later, so an answer can be older than a write made meanwhile.
        let rows: [ExpenseRecord]
        if let fixedMonth {
            rows = fixedMonth.filter { period.contains($0.spentAt) }
        } else {
            rows = try await wrapped.fetchExpenses(for: userId, in: period)
        }
        try await wait(.fetchMonth)
        return rows
    }

    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord] {
        try await wait(.fetchByIds)
        return try await wrapped.fetchExpenses(ids: ids)
    }

    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord] {
        try await wait(.search)
        return try await wrapped.searchExpenses(matching: query, for: userId, limit: limit)
    }

    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord] {
        try await wait(.fetchPendingAcceptance)
        return try await wrapped.fetchPendingAcceptance(for: userId)
    }

    func create(_ expense: ExpenseRecord) async throws {
        try await wait(.create)
        // The server refuses an id it already has; demo storage would save it twice.
        if try await !wrapped.fetchExpenses(ids: [expense.id]).isEmpty { throw ExpenseRepositoryError.conflict }
        try await wrapped.create(expense)
        try answer(.create)
    }

    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws {
        try await wait(.createRecurring)
        try await wrapped.createRecurringExpense(expense, rule: rule)
        try answer(.createRecurring)
    }

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws {
        try await wait(.updateRule)
        try await wrapped.updateRecurringRule(rule)
    }

    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        try await wait(.fetchRules)
        if let rulesHandler { return try await rulesHandler() }
        return try await wrapped.fetchActiveRecurringRules(for: userId)
    }

    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord? {
        try await wait(.fetchRule)
        return try await wrapped.fetchRecurringRule(id: id)
    }

    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord? {
        try await wait(.fetchLatestRecurring)
        return try await wrapped.fetchLatestRecurringExpense(recurringId: recurringId, through: day, for: userId)
    }

    /// The server generates them, so there is nothing for the device to do.
    func materializeRecurringRules(for _: UUID, through _: Date) async throws -> Int {
        try await wait(.materialize)
        return try await generationHandler?() ?? 0
    }

    func update(_ expense: ExpenseRecord) async throws {
        try await wait(.update)
        try await wrapped.update(expense)
        try answer(.update)
    }

    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws {
        try await wait(.markRefunded)
        try await wrapped.markRefunded(id: id, refunded: refunded, expectedVersion: expectedVersion)
    }

    func correctWallet(id: UUID, userId: UUID, correction: WalletCorrection) async throws -> Bool {
        try await wait(.correctWallet)
        return try await wrapped.correctWallet(id: id, userId: userId, correction: correction)
    }

    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool {
        try await wait(.revert)
        return try await wrapped.revertWalletCorrection(id: id, userId: userId, field: field)
    }

    func delete(id: UUID) async throws {
        try await wait(.delete)
        try await wrapped.delete(id: id)
    }

    #if DEBUG
    func deleteAllCreatedBy(_ userId: UUID) async throws {
        try await wait(.deleteAll)
        try await wrapped.deleteAllCreatedBy(userId)
    }
    #endif

    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws {
        try await wait(.deleteFuture)
        try await wrapped.deleteFutureRecurringExpenses(recurringId: recurringId, after: date)
    }

    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws {
        try await wait(.respondToShare)
        try await wrapped.respondToShare(expenseId: expenseId, userId: userId, action: action)
    }

    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool {
        try await wait(.setShareCategory)
        return try await wrapped.setShareCategory(expenseId: expenseId, userId: userId, category: category, onlyIfUnfiled: onlyIfUnfiled)
    }

    func fetchPendingProposals(for userId: UUID) async throws -> [ExpenseEditProposal] {
        try await wait(.fetchProposals)
        return try await wrapped.fetchPendingProposals(for: userId)
    }

    func createEditProposal(_ proposal: ExpenseEditProposal) async throws {
        try await wait(.createProposal)
        try await wrapped.createEditProposal(proposal)
    }

    func respondToProposal(proposalId: UUID, accept: Bool) async throws {
        try await wait(.respondToProposal)
        try await wrapped.respondToProposal(proposalId: proposalId, accept: accept)
    }
}
