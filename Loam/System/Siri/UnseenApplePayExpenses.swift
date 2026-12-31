import Foundation

/// Expenses the Apple Pay automation added that the member hasn't seen on Home yet. Kept on this
/// device and per account: "seen" means seen here, and a payment made twice with Loam closed
/// is still waiting the next time Home appears.
enum UnseenApplePayExpenses {
    static func remember(_ expenseId: UUID, userId: UUID) {
        let id = expenseId.uuidString.lowercased()
        var ids = load(userId: userId)
        guard !ids.contains(id) else { return }
        ids.append(id)
        save(ids, userId: userId)
    }

    /// The ones still unseen from `expenseIds`, whichever are loaded on Home right now.
    static func unseen(among expenseIds: [UUID], userId: UUID) -> Set<UUID> {
        let ids = Set(load(userId: userId))
        guard !ids.isEmpty else { return [] }
        return Set(expenseIds.filter { ids.contains($0.uuidString.lowercased()) })
    }

    static func markSeen(_ expenseIds: Set<UUID>, userId: UUID) {
        var ids = load(userId: userId)
        let before = ids.count
        let seen = Set(expenseIds.map { $0.uuidString.lowercased() })
        ids.removeAll { seen.contains($0) }
        if ids.count != before { save(ids, userId: userId) }
    }

    private static func defaultsKey(_ userId: UUID) -> String {
        "loam.unseenApplePay.\(userId.uuidString.lowercased())"
    }

    /// Oldest first.
    private static func load(userId: UUID) -> [String] {
        UserDefaults.standard.stringArray(forKey: defaultsKey(userId)) ?? []
    }

    private static func save(_ ids: [String], userId: UUID) {
        // A payment never reviewed shouldn't pile up forever; the oldest go first.
        UserDefaults.standard.set(Array(ids.suffix(200)), forKey: defaultsKey(userId))
    }
}
