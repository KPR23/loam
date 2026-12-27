import Foundation

protocol ExpenseRepository: Sendable {
    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord]
    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord]
    /// Expenses of `userId` (never anyone else's) whose title, merchant, note or place contains `query`, newest first.
    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord]
    /// Expenses still waiting for `userId` to answer, whatever month they fall in.
    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord]
    func create(_ expense: ExpenseRecord) async throws -> ExpenseRecord
    /// Saves a new recurring rule together with its first occurrence, so a
    /// failed seed leaves no rule and generation never races the seed.
    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws -> ExpenseRecord
    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws -> RecurringRuleRecord
    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord]
    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord?
    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord?
    func hasExpense(recurringId: UUID, spentAt: Date) async throws -> Bool
    /// Inserts one recurring occurrence, returning the already-created row when
    /// another client won the same (rule, date) race.
    func createRecurringOccurrence(_ expense: ExpenseRecord) async throws -> ExpenseRecord
    /// Generates due recurring occurrences through `date` on the backend.
    /// Returns how many expenses it created, or nil when the caller must generate them on the device.
    func materializeRecurringRules(through date: Date) async throws -> Int?
    func update(_ expense: ExpenseRecord) async throws -> ExpenseRecord
    /// Marks or clears a merchant refund. Creator or payer; bumps version and writes history.
    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws -> ExpenseRecord
    /// Changes only the merchant of a newly created personal expense and saves its history together with it.
    func correctWalletMerchant(id: UUID, userId: UUID, correction: WalletTitleCorrection) async throws -> Bool
    /// Changes only the category of a newly created personal expense and saves its history together with it.
    func correctWalletCategory(id: UUID, userId: UUID, correction: WalletCategoryCorrection) async throws -> Bool
    /// Puts back what the latest AI correction of `field` replaced, while nobody has changed the field since.
    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool
    func delete(id: UUID) async throws
    #if DEBUG
    /// Removes expenses (and owned recurring rules) created by `userId` only.
    func deleteAllCreatedBy(_ userId: UUID) async throws
    #endif
    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws
    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws
    /// Files `userId`'s own accepted share of someone else's expense under `category`. Only their
    /// share changes: the expense, its version and everyone else's category stay as they are.
    /// With `onlyIfUnfiled` (Loam filing it on its own) a category already chosen, here or on another
    /// device, is left alone; the result says whether this call filed the share.
    @discardableResult
    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool
    func fetchPendingProposals(for userId: UUID) async throws -> [ExpenseEditProposal]
    func createEditProposal(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws -> ExpenseEditProposal
    func respondToProposal(proposalId: UUID, accept: Bool) async throws
    func fetchTrustedUserIds(for userId: UUID) async throws -> Set<UUID>
    func addTrust(for userId: UUID, trustedUserId: UUID) async throws

    // The same writes as above, for callers that don't need the saved row back, so a backend
    // can skip reading it. Errors from the write itself are the same.
    func createDiscardingResult(_ expense: ExpenseRecord) async throws
    func createRecurringExpenseDiscardingResult(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws
    func updateDiscardingResult(_ expense: ExpenseRecord) async throws
    func markRefundedDiscardingResult(id: UUID, refunded: Bool, expectedVersion: Int) async throws
    func createEditProposalDiscardingResult(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws
}

extension ExpenseRepository {
    func createDiscardingResult(_ expense: ExpenseRecord) async throws {
        _ = try await create(expense)
    }

    func createRecurringExpenseDiscardingResult(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws {
        _ = try await createRecurringExpense(expense, rule: rule)
    }

    func updateDiscardingResult(_ expense: ExpenseRecord) async throws {
        _ = try await update(expense)
    }

    func markRefundedDiscardingResult(id: UUID, refunded: Bool, expectedVersion: Int) async throws {
        _ = try await markRefunded(id: id, refunded: refunded, expectedVersion: expectedVersion)
    }

    func createEditProposalDiscardingResult(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws {
        _ = try await createEditProposal(proposal, expenseId: expenseId)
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
