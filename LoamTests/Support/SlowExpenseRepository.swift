import Foundation
@testable import Loam

/// Demo storage behind a slow connection: every call waits `latency` first, and can be told to
/// hang for good or to lose the connection, so tests can time what the person waits for.
actor SlowExpenseRepository: ExpenseRepository {
    enum Method: String, CaseIterable {
        case fetchMonth, fetchByIds, search, fetchPendingAcceptance, create, createRecurring, updateRule
        case fetchRules, fetchRule, fetchLatestRecurring, hasExpense, createOccurrence, materialize, update
        case markRefunded, correctMerchant, correctCategory, revert, delete, deleteAll, deleteFuture
        case respondToShare, setShareCategory, fetchProposals, createProposal, respondToProposal, fetchTrust, addTrust
    }

    private let wrapped = LocalExpenseRepository()
    private var latency: Duration = .zero
    private var hanging: Set<Method> = []
    private var failing: Set<Method> = []
    /// Fails the answer after the write went through, as a connection dropping mid-save does.
    private var droppingAnswer: Set<Method> = []
    /// Served instead of demo storage for every month, for lists too large to seed one by one.
    private var fixedMonth: [ExpenseRecord]?
    private(set) var calls: [String] = []
    private var startedAt = ContinuousClock.now

    func configure(
        latency: Duration = .zero,
        hanging: Set<Method> = [],
        failing: Set<Method> = [],
        droppingAnswer: Set<Method> = [],
        fixedMonth: [ExpenseRecord]? = nil
    ) {
        self.latency = latency
        self.hanging = hanging
        self.failing = failing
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
        if failing.contains(method) { throw URLError(.networkConnectionLost) }
    }

    private func answer<Value>(_ method: Method, _ value: Value) throws -> Value {
        if droppingAnswer.contains(method) { throw URLError(.networkConnectionLost) }
        return value
    }

    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord] {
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

    func create(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await wait(.create)
        // The server refuses an id it already has; demo storage would save it twice.
        if try await !wrapped.fetchExpenses(ids: [expense.id]).isEmpty { throw ExpenseRepositoryError.conflict }
        return try answer(.create, try await wrapped.create(expense))
    }

    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws -> ExpenseRecord {
        try await wait(.createRecurring)
        return try answer(.createRecurring, try await wrapped.createRecurringExpense(expense, rule: rule))
    }

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws -> RecurringRuleRecord {
        try await wait(.updateRule)
        return try await wrapped.updateRecurringRule(rule)
    }

    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        try await wait(.fetchRules)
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

    func hasExpense(recurringId: UUID, spentAt: Date) async throws -> Bool {
        try await wait(.hasExpense)
        return try await wrapped.hasExpense(recurringId: recurringId, spentAt: spentAt)
    }

    func createRecurringOccurrence(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await wait(.createOccurrence)
        return try await wrapped.createRecurringOccurrence(expense)
    }

    /// The server generates them, so there is nothing for the device to do.
    func materializeRecurringRules(through date: Date) async throws -> Bool {
        try await wait(.materialize)
        return true
    }

    func update(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await wait(.update)
        return try answer(.update, try await wrapped.update(expense))
    }

    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws -> ExpenseRecord {
        try await wait(.markRefunded)
        return try await wrapped.markRefunded(id: id, refunded: refunded, expectedVersion: expectedVersion)
    }

    func correctWalletMerchant(id: UUID, userId: UUID, correction: WalletTitleCorrection) async throws -> Bool {
        try await wait(.correctMerchant)
        return try await wrapped.correctWalletMerchant(id: id, userId: userId, correction: correction)
    }

    func correctWalletCategory(id: UUID, userId: UUID, correction: WalletCategoryCorrection) async throws -> Bool {
        try await wait(.correctCategory)
        return try await wrapped.correctWalletCategory(id: id, userId: userId, correction: correction)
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

    func createEditProposal(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws -> ExpenseEditProposal {
        try await wait(.createProposal)
        return try await wrapped.createEditProposal(proposal, expenseId: expenseId)
    }

    func respondToProposal(proposalId: UUID, accept: Bool) async throws {
        try await wait(.respondToProposal)
        try await wrapped.respondToProposal(proposalId: proposalId, accept: accept)
    }

    func fetchTrustedUserIds(for userId: UUID) async throws -> Set<UUID> {
        try await wait(.fetchTrust)
        return try await wrapped.fetchTrustedUserIds(for: userId)
    }

    func addTrust(for userId: UUID, trustedUserId: UUID) async throws {
        try await wait(.addTrust)
        try await wrapped.addTrust(for: userId, trustedUserId: trustedUserId)
    }
}
