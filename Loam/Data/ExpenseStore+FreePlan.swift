import Foundation

extension ExpenseStore {
    /// How many expenses repeat now, counting starts and stops still waiting to sync. Offline, as last loaded;
    /// nil when that was never loaded. Ended rules don't count, as on the server.
    func activeRecurringCount(userId: UUID) async -> Int? {
        let key = "recurring-ids"
        var saved = OfflineCache.load([UUID].self, key: key, userId: userId)
        if let rules = try? await repository.fetchActiveRecurringRules(for: userId) {
            let running = rules.filter(Self.isRunning).map(\.id)
            OfflineCache.save(running, key: key, userId: userId)
            saved = running
        }
        let waiting = sync.isEnabled() ? sync.pendingChanges(for: userId) : []
        let started = waiting.compactMap { change -> UUID? in
            if case let .saveExpense(_, true, rule?) = change, Self.isRunning(rule) { rule.id } else { nil }
        }
        let stopped = waiting.compactMap { change -> UUID? in
            if case let .deleteExpense(expense, .stopRecurring) = change { expense.recurringId } else { nil }
        }
        guard saved != nil || !started.isEmpty else { return nil }
        // By ID, since a rule still waiting may already have reached the server.
        return Set((saved ?? []) + started).subtracting(stopped).count
    }

    private static func isRunning(_ rule: RecurringRuleRecord) -> Bool {
        rule.endDate.map { rule.nextOccurrence <= $0 } ?? true
    }
}
