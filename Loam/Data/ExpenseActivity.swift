import Foundation

/// What happened to an expense, for its history in Activity.
extension ExpenseStore {
    /// The backend records activity itself; demo storage needs a local row.
    func recordActivity(_ kind: ActivityEventKind, expense: ExpenseRecord, userId: UUID, recipients: [UUID]) async {
        defer { if currentUserId == userId { historyRevision += 1 } }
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

/// Pending actions are separate from the server's timeline. Only a confirmed row can show
/// field changes, and a cancelled edit never becomes part of the timeline.
struct ExpenseHistoryWrites: Equatable {
    struct Preview: Identifiable, Equatable {
        let id: UUID
        enum Kind { case shared, edited, accepted, rejected, refunded, refundUndone }
        let kind: Kind
    }

    /// Even a retry without a preview must invalidate the request when it leaves the queue.
    private let queuedIds: [UUID]
    let previews: [Preview]
    var isSending: Bool

    init(queued: [PendingChangeEntry] = [], sending: [PendingChangeEntry] = [], sendingId: UUID? = nil, staged: ExpenseRecord? = nil) {
        queuedIds = queued.map(\.id)
        isSending = !sending.isEmpty || queued.contains { $0.id == sendingId }
        var entries = queued
        // Preview the same fold as the queue. Editing a new offline expense still produces
        // one share, and a save waiting on Undo can also be the one being sent right now.
        if let staged {
            let edit = PendingChange.saveExpense(staged, isNew: false, rule: nil)
            if !sending.contains(where: { $0.change == edit }) && !queued.contains(where: { $0.change.expense == staged }) {
                entries = PendingChange.enqueue(edit, into: queued, sending: sendingId)
                if entries.count > queued.count { entries[queued.count].id = staged.id }
            }
        }
        previews = (sending + entries).compactMap { entry in
            // After a lost acknowledgement the server might already return this row.
            guard !entry.mayBeSaved, let kind = entry.historyKind else { return nil }
            return Preview(id: entry.id, kind: kind)
        }
    }

    /// Takes over the latest writes before the history is loaded. Rows that were being sent stay until a load
    /// succeeds and lists them, so a failed one doesn't lose them. Undo removes a staged row at once.
    mutating func follow(_ latest: ExpenseHistoryWrites) {
        if !isSending || !latest.previews.isEmpty { self = latest }
    }
}

private extension PendingChangeEntry {
    var historyKind: ExpenseHistoryWrites.Preview.Kind? {
        switch change {
        case let .saveExpense(expense, isNew, _):
            // private.log_expense_event skips personal expenses, including a split removed by an edit.
            guard expense.shares.count >= 2 else { return nil }
            // The share itself may already be in the server's history, with only an edit still to come.
            return isNew && unsaved != .newestEdit ? .shared : .edited
        case let .markRefunded(_, refunded):
            guard originalRefundState != (refunded ? .refunded : .notRefunded) else { return nil }
            return refunded ? .refunded : .refundUndone
        case let .respondToShare(_, action): return action == .reject ? .rejected : .accepted
        case .deleteExpense, .repayment: return nil
        }
    }
}

extension ExpenseStore {
    func historyWrites(for expenseId: UUID, userId: UUID) -> ExpenseHistoryWrites {
        guard currentUserId == userId else { return ExpenseHistoryWrites() }
        var staged: ExpenseRecord?
        if case let .save(updated) = stagedChanges[expenseId]?.kind { staged = updated }
        var writes = sync.historyWrites(for: expenseId, userId: userId, staged: staged)
        if stagedChanges[expenseId]?.isCommitting == true { writes.isSending = true }
        return writes
    }
}
