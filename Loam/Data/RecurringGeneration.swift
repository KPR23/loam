import Foundation

/// Adds recurring expenses that came due, and notices when two runs overlap.
@MainActor
final class RecurringGeneration {
    private var started = 0
    private var running = 0

    /// Returns whether expenses may have been added since this run began: by it, or by another one
    /// running at the same time. It returns only after those are saved, so fetching again then includes them.
    func run(for userId: UUID, in repository: any ExpenseRepository) async throws -> Bool {
        let overlapsEarlier = running > 0
        started += 1
        running += 1
        defer { running -= 1 }
        let number = started
        let created = try await repository.materializeRecurringRules(for: userId, through: AppPreferences.calendar.startOfDay(for: Date()))
        return created > 0 || overlapsEarlier || started > number
    }
}
