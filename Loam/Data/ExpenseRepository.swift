import Foundation

/// Writes return nothing: whoever needs the saved row, or its new version, fetches it.
protocol ExpenseRepository: Sendable {
    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord]
    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord]
    /// Expenses of `userId` (never anyone else's) whose title, merchant, note or place contains `query`, newest first.
    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord]
    /// Expenses still waiting for `userId` to answer, whatever month they fall in.
    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord]
    func create(_ expense: ExpenseRecord) async throws
    /// Saves a new recurring rule together with its first occurrence, so a
    /// failed seed leaves no rule and generation never races the seed.
    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws
    func update(_ expense: ExpenseRecord) async throws
    /// Marks or clears a merchant refund. Creator or payer; bumps version and writes history.
    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws
    func delete(id: UUID) async throws
    #if DEBUG
    /// Removes expenses (and owned recurring rules) created by `userId` only.
    func deleteAllCreatedBy(_ userId: UUID) async throws
    #endif

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws
    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord]
    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord?
    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord?
    /// Creates every occurrence of `userId`'s rules due through `date` and returns how many there were.
    func materializeRecurringRules(for userId: UUID, through date: Date) async throws -> Int
    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws

    /// Changes only the corrected field of a newly created personal expense and saves its history
    /// together with it. False when the field has changed since.
    func correctWallet(id: UUID, userId: UUID, correction: WalletCorrection) async throws -> Bool
    /// Puts back what the latest AI correction of `field` replaced, while nobody has changed the field since.
    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool

    /// Trust the participant gave a creator is applied by the repository when it saves.
    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws
    /// Files `userId`'s own accepted share of someone else's expense under `category`. Only their
    /// share changes: the expense, its version and everyone else's category stay as they are.
    /// With `onlyIfUnfiled` (Loam filing it on its own) a category already chosen, here or on another
    /// device, is left alone; the result says whether this call filed the share.
    @discardableResult
    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool
    func fetchPendingProposals(for userId: UUID) async throws -> [ExpenseEditProposal]
    func createEditProposal(_ proposal: ExpenseEditProposal) async throws
    func respondToProposal(proposalId: UUID, accept: Bool) async throws
}

extension ExpenseRepository {
    /// Skips one occurrence of a series, or ends the series there.
    func endRecurrence(of expense: ExpenseRecord, mode: RecurringDeletionMode) async throws {
        guard let recurringId = expense.recurringId, var rule = try await fetchRecurringRule(id: recurringId) else { return }
        switch mode {
        case .occurrenceOnly:
            rule.skipOccurrence(on: expense.spentAt)
        case .stopRecurring:
            rule.isActive = false
            rule.endDate = expense.spentAt
            try await deleteFutureRecurringExpenses(recurringId: recurringId, after: expense.spentAt)
        }
        try await updateRecurringRule(rule)
    }
}

enum ExpenseRepositoryError: LocalizedError {
    case notFound
    case invalidShares
    case invalidItems
    case notSignedIn
    case conflict
    case isRefunded

    var errorDescription: String? {
        switch self {
        case .conflict: return "Expense changed. Refresh and try again."
        case .notFound: return "Expense not found."
        case .invalidShares: return "Shares must sum to the expense total."
        case .invalidItems: return String(localized: "Items add up to more than the expense total.")
        case .notSignedIn: return String(localized: "Sign in to manage expenses.")
        case .isRefunded: return String(localized: "Undo the refund before editing.")
        }
    }
}
