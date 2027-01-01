import Foundation

struct SplitPartnerOption: Identifiable, Equatable, Hashable, Codable, Sendable {
    let userId: UUID
    let displayName: String
    /// Someone added by name who has no account. Expenses with them are accepted at once.
    var isPlaceholder: Bool = false
    // The first one added, which stays usable in new splits on Free. Optional, and disabled below,
    // because copies saved by older versions have no such key.
    // swiftlint:disable:next discouraged_optional_boolean - see above
    var isFreePlaceholder: Bool?

    var id: UUID { userId }

    static func isSplitAvailable(usesRemoteBackend: Bool) -> Bool {
        // Remote accounts split only with an accepted connection; local/demo
        // storage retains its existing test-person behavior.
        return !usesRemoteBackend || SupabaseConfig.isConfigured
    }

    /// Who `userId` can split with: accepted `connections` on a real backend or in the demo, otherwise the
    /// local test people.
    @MainActor
    static func selectable(
        for userId: UUID,
        connections: [SplitPartnerOption],
        authSession: AuthSession
    ) -> [SplitPartnerOption] {
        if SupabaseConfig.isConfigured || authSession.isTryingDemo { return connections.filter { $0.userId != userId } }
        #if DEBUG
        return available(for: userId, savedMainAccount: authSession.savedMainAccountPartnerOption)
        #else
        return available(for: userId)
        #endif
    }

    static func available(
        for currentUserId: UUID,
        savedMainAccount: SplitPartnerOption? = nil
    ) -> [SplitPartnerOption] {
        #if DEBUG
        var options = TestAccount.configured.compactMap { account -> SplitPartnerOption? in
            guard let userId = account.userId, userId != currentUserId else { return nil }
            return SplitPartnerOption(userId: userId, displayName: account.displayName)
        }

        if let savedMainAccount, savedMainAccount.userId != currentUserId {
            options.append(savedMainAccount)
        }

        return options.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        #else
        _ = currentUserId
        _ = savedMainAccount
        return []
        #endif
    }

    static func partnerUserIds(in expense: ExpenseRecord, myUserId: UUID) -> Set<UUID> {
        Set(expense.shares.map(\.userId).filter { $0 != myUserId })
    }

    /// Most recently used split partners, for quick-select in the people picker.
    /// Prefers persisted recent IDs; seeds from shared expense history when needed.
    static func recent(
        available: [SplitPartnerOption],
        myUserId: UUID,
        seedingFrom expenses: [ExpenseRecord] = [],
        limit: Int = 5
    ) -> [SplitPartnerOption] {
        let selectable = available.filter { $0.userId != myUserId }
        let byId = Dictionary(uniqueKeysWithValues: selectable.map { ($0.userId, $0) })

        var orderedIds = RecentSplitPartners.loadIDs(for: myUserId).filter { byId[$0] != nil }
        if orderedIds.count < limit {
            for id in partnerUserIdsByRecency(in: expenses, myUserId: myUserId) where byId[id] != nil {
                if !orderedIds.contains(id) {
                    orderedIds.append(id)
                }
                if orderedIds.count >= limit { break }
            }
        }

        return Array(orderedIds.prefix(limit).compactMap { byId[$0] })
    }

    /// Partner user IDs from shared expenses, most recent first (deduped).
    static func partnerUserIdsByRecency(
        in expenses: [ExpenseRecord],
        myUserId: UUID
    ) -> [UUID] {
        let shared = expenses
            .filter(\.isShared)
            .sorted {
                $0.spentAt > $1.spentAt
                    || ($0.spentAt == $1.spentAt && $0.createdAt > $1.createdAt)
            }

        var seen = Set<UUID>()
        var ordered: [UUID] = []
        for expense in shared {
            for userId in expense.shares.map(\.userId) where userId != myUserId {
                if seen.insert(userId).inserted {
                    ordered.append(userId)
                }
            }
        }
        return ordered
    }

    static func displayName(for userId: UUID, fallback: String = String(localized: "Someone")) -> String {
        if let name = ConnectionDirectory.shared.name(for: userId) { return name }
        #if DEBUG
        if let account = TestAccount.configured.first(where: { $0.userId == userId }) {
            return account.displayName
        }
        #endif
        return fallback
    }

    static func displayNames(for userIds: some Sequence<UUID>, fallback: String = String(localized: "Someone")) -> String {
        let names = userIds.map { displayName(for: $0, fallback: fallback) }
        guard !names.isEmpty else { return fallback }
        // "Anna, Bob, and Carol" in English, "Anna, Bob i Carol" in Polish.
        return names.formatted(.list(type: .and))
    }

}

/// Names the server sends, some of which stand in for a person and need translating.
/// Translate them when showing them: saved copies keep the server's text, so they follow the app's language.
enum ServerName {
    /// Account deletion replaces a name with this English text.
    static func localized(_ name: String) -> String {
        name == "Deleted user" ? String(localized: "Deleted user") : name
    }
}

/// Lightweight persistence for recent split-partner quick picks (most-recent first).
/// Keys are scoped per signed-in / active user so DEBUG account switches do not bleed.
enum RecentSplitPartners {
    private static let maxCount = 8

    private static func defaultsKey(for userId: UUID) -> String {
        "loam.recentSplitPartnerUserIds.\(userId.uuidString)"
    }

    static func record(_ userIds: [UUID], for userId: UUID) {
        guard !userIds.isEmpty else { return }
        var ordered = loadIDs(for: userId)
        for id in userIds.reversed() {
            ordered.removeAll { $0 == id }
            ordered.insert(id, at: 0)
        }
        if ordered.count > maxCount {
            ordered = Array(ordered.prefix(maxCount))
        }
        UserDefaults.standard.set(ordered.map(\.uuidString), forKey: defaultsKey(for: userId))
    }

    static func loadIDs(for userId: UUID) -> [UUID] {
        guard let raw = UserDefaults.standard.array(forKey: defaultsKey(for: userId)) as? [String] else {
            return []
        }
        return raw.compactMap(UUID.init(uuidString:))
    }
}
