import Foundation

/// One month as last loaded, kept for opening Loam offline.
struct OfflineSnapshot: Codable {
    var expenses: [ExpenseRecord]
    var proposals: [ExpenseEditProposal]
    var proposalExpenses: [ExpenseRecord]
    /// Nil in copies saved by earlier versions.
    var timeZone: String? = AppPreferences.timeZone.identifier

    static func load(_ month: DatePeriod, userId: UUID) -> OfflineSnapshot? {
        OfflineCache.load(OfflineSnapshot.self, key: month.offlineCacheKey, userId: userId)
    }

    func save(_ month: DatePeriod, userId: UUID) {
        OfflineCache.save(self, key: month.offlineCacheKey, userId: userId)
    }

    /// Changes a saved month in place; one that was never saved stays that way.
    static func update(_ month: DatePeriod, userId: UUID, _ change: (inout OfflineSnapshot) -> Void) {
        guard var saved = load(month, userId: userId) else { return }
        change(&saved)
        saved.save(month, userId: userId)
    }

    /// Puts a change the server has taken into its month's copy, so the next launch shows it even
    /// if the reload after it never finishes.
    static func apply(_ change: PendingChange, userId: UUID) {
        guard let expense = change.expense else { return }
        let month = DatePeriod(from: expense.spentAt)
        update(month, userId: userId) {
            $0.expenses = PendingChange.apply([change], to: $0.expenses, userId: userId, period: month)
        }
    }
}
