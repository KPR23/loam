import Foundation
@testable import Loam

/// Short ways to write what a form would, with an equal split unless a test gives the shares.
extension ExpenseStore {
    @discardableResult
    func addPersonal(
        amountMinor: Int, currency: String = AppPreferences.defaultCurrencyCode, category: ExpenseCategory,
        title: String? = nil, merchant: String? = nil, note: String?, spentAt: Date, userId: UUID,
        recurring: RecurringRuleRecord? = nil, reloads: Bool = true, source: ExpenseSource = .app
    ) async throws -> UUID {
        try await add(
            ExpenseDraft(
                amountMinor: amountMinor, currency: currency, category: .builtIn(category),
                title: title, merchant: merchant, note: note, spentAt: spentAt
            ),
            userId: userId, recurring: recurring, reloads: reloads, source: source
        )
    }

    func addSplit( // swiftlint:disable:this function_parameter_count - Names every field of the form.
        amountMinor: Int, currency: String = AppPreferences.defaultCurrencyCode, category: ExpenseCategory,
        title: String? = nil, note: String?, spentAt: Date, userId: UUID, paidBy: UUID, partnerUserIds: [UUID],
        calculatedShares: [SplitCalculator.Share]? = nil, recurring: RecurringRuleRecord? = nil
    ) async throws {
        let split = Self.split(amountMinor, userId: userId, paidBy: paidBy, partners: partnerUserIds, shares: calculatedShares)
        try await add(
            ExpenseDraft(
                amountMinor: amountMinor, currency: currency, category: .builtIn(category),
                title: title, note: note, spentAt: spentAt, split: split
            ),
            userId: userId, recurring: recurring
        )
    }

    func update( // swiftlint:disable:this function_parameter_count - Names every field of the form.
        expenseId: UUID, amountMinor: Int, currency: String? = nil, category: ExpenseCategory, title: String? = nil,
        merchant: String? = nil, note: String?, spentAt: Date, userId: UUID, paidBy: UUID, partnerUserIds: [UUID],
        undoable: Bool = false
    ) async throws {
        let draft = ExpenseDraft(
            amountMinor: amountMinor, currency: currency ?? knownExpense(id: expenseId)?.currency ?? AppPreferences.defaultCurrencyCode,
            category: .builtIn(category), title: title, merchant: merchant, note: note, spentAt: spentAt,
            split: Self.split(amountMinor, userId: userId, paidBy: paidBy, partners: partnerUserIds)
        )
        try await update(expenseId, .details(draft), userId: userId, undoable: undoable)
    }

    func applySplit(
        to expenseId: UUID, userId: UUID, paidBy: UUID, partnerUserIds: [UUID],
        calculatedShares: [SplitCalculator.Share]? = nil, undoable: Bool = false
    ) async throws {
        guard let expense = knownExpense(id: expenseId) else { throw ExpenseRepositoryError.notFound }
        let split = Self.split(expense.amountMinor, userId: userId, paidBy: paidBy, partners: partnerUserIds, shares: calculatedShares)
        try await update(expenseId, .split(split, items: expense.items), userId: userId, undoable: undoable)
    }

    private static func split(
        _ amountMinor: Int, userId: UUID, paidBy: UUID, partners: [UUID], shares: [SplitCalculator.Share]? = nil
    ) -> ExpenseDraft.Split {
        guard !partners.isEmpty else { return .personal }
        return .shared(paidBy: paidBy, shares: shares ?? SplitCalculator.equal(
            totalMinor: amountMinor, participants: [userId] + partners, paidByUserId: paidBy
        ))
    }
}

/// Writes that hand back what was stored.
extension LocalExpenseRepository {
    func creating(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await create(expense)
        return try await stored(expense.id)
    }

    func updating(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await update(expense)
        return try await stored(expense.id)
    }

    private func stored(_ id: UUID) async throws -> ExpenseRecord {
        guard let expense = try await fetchExpenses(ids: [id]).first else { throw ExpenseRepositoryError.notFound }
        return expense
    }

    func hasExpense(recurringId: UUID, spentAt: Date) throws -> Bool {
        try Self.stored(ExpenseRecord.self, key: "loam.local.expenses").contains {
            $0.recurringId == recurringId && AppPreferences.calendar.isDate($0.spentAt, inSameDayAs: spentAt)
        }
    }

    func fetchTrustedUserIds(for userId: UUID) throws -> Set<UUID> {
        Set(try Self.stored(Trust.self, key: "loam.local.trust.v2").filter { $0.userId == userId }.map(\.trustedUserId))
    }

    private static func stored<Row: Decodable>(_: Row.Type, key: String) throws -> [Row] {
        try UserDefaults.standard.data(forKey: key).map { try JSONDecoder().decode([Row].self, from: $0) } ?? []
    }
}
