import Foundation

/// What happened to an expense, for its history in Activity.
@MainActor
enum ExpenseActivity {
    /// The backend records activity itself; demo storage needs a local row.
    static func record(_ kind: ActivityEventKind, expense: ExpenseRecord, userId: UUID, recipients: [UUID]) async {
        // Refund history is written for solo expenses too (creator-only audience).
        guard ExpenseRepositoryFactory.usesLocalStorage,
              !recipients.isEmpty || kind == .refunded || kind == .refundUndone else { return }
        let names = recipients.map { SplitPartnerOption.displayName(for: $0) }
        let event = ActivityEvent(
            kind: kind,
            actorId: userId,
            actorName: SplitPartnerOption.displayName(for: userId, fallback: String(localized: "You")),
            recipientId: recipients.count == 1 ? recipients[0] : nil,
            recipientName: names.count == 1 ? names[0] : nil,
            recipientNames: names,
            recipientIds: recipients,
            expenseId: expense.id,
            expenseTitle: expense.displayTitle,
            category: expense.category,
            affectedShareMinor: recipients.isEmpty
                ? expense.amountMinor
                : recipients.reduce(0) { $0 + (expense.shareRecord(for: $1)?.amountMinor ?? 0) },
            expenseTotalMinor: expense.amountMinor,
            currency: expense.currency
        )
        try? await ActivityRepositoryFactory.make().record(event, audience: Array(Set(recipients + [userId])))
    }
}
