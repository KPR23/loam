import Foundation

/// Splits an expense that is made of items. Every item, and the unlisted remainder, is split
/// equally among the people it is assigned to, and a person's share is the sum over all of them.
enum ItemSplit {
    /// The people in an expense in the order remainders are handed out: the creator first, then
    /// by id, so the same people always split the same way.
    static func orderedParticipants(creator: UUID, others: some Sequence<UUID>) -> [UUID] {
        [creator] + Set(others).subtracting([creator]).sorted { $0.uuidString < $1.uuidString }
    }

    /// What no item covers. Negative when the items add up to more than the total.
    static func unlistedMinor(totalMinor: Int, items: [ExpenseItemRecord]) -> Int {
        totalMinor - items.reduce(0) { $0 + $1.amountMinor }
    }

    /// Everyone's share of `totalMinor`, including people with nothing to pay, in `participants` order.
    /// `unlistedCustomShares` stands in for an equal split of the remainder: a split saved before items
    /// existed, scaled to the remainder as it is now.
    /// The items must not add up to more than the total; callers check with `unlistedMinor`.
    /// Cents that don't divide go to `paidBy` when they are among the assignees, otherwise to the first of them.
    static func shares(
        totalMinor: Int,
        items: [ExpenseItemRecord],
        unlistedAssignees: [UUID]?,
        participants: [UUID],
        paidBy: UUID,
        unlistedCustomShares: [UUID: Int]? = nil
    ) -> [SplitCalculator.Share] {
        precondition(!participants.isEmpty, "Need at least one participant")
        var amounts = Dictionary(uniqueKeysWithValues: participants.map { ($0, 0) })

        func add(_ minor: Int, to assignees: [UUID]?) {
            guard minor > 0 else { return }
            let people = assigned(assignees, among: participants)
            let split = SplitCalculator.weightedSplit(
                totalMinor: minor,
                participants: people.map { SplitCalculator.Participant(userId: $0) },
                remainderTo: paidBy
            )
            for share in split { amounts[share.userId, default: 0] += share.amountMinor }
        }

        for item in items { add(item.amountMinor, to: item.assigneeIds) }
        let unlisted = max(0, unlistedMinor(totalMinor: totalMinor, items: items))
        if let unlistedCustomShares,
           let custom = scaledCustomShares(unlistedCustomShares, to: unlisted, participants: participants, paidBy: paidBy) {
            for (userId, minor) in custom { amounts[userId, default: 0] += minor }
        } else {
            add(unlisted, to: unlistedAssignees)
        }
        return participants.map { SplitCalculator.Share(userId: $0, amountMinor: amounts[$0] ?? 0) }
    }

    /// The assignees that are in the expense, in its order; everyone when none are left.
    static func assigned(_ assignees: [UUID]?, among participants: [UUID]) -> [UUID] {
        guard let assignees else { return participants }
        let chosen = Set(assignees)
        let people = participants.filter(chosen.contains)
        return people.isEmpty ? participants : people
    }

    /// Items cleaned up for saving: trimmed names, and assignees limited to the people in the
    /// expense (none left, or all of them, means everyone).
    static func sanitized(_ items: [ExpenseItemRecord], participants: [UUID]) -> [ExpenseItemRecord] {
        items.map { item in
            var item = item
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.assigneeIds = normalized(item.assigneeIds, participants: participants)
            return item
        }
    }

    /// Nil for everyone: no assignees, none that are in the expense, or all of them.
    static func normalized(_ assignees: [UUID]?, participants: [UUID]) -> [UUID]? {
        guard let assignees else { return nil }
        let people = assigned(assignees, among: participants)
        return people.count == participants.count || Set(assignees).isDisjoint(with: participants) ? nil : people
    }

    /// Where an expense's unlisted remainder stands, worked out from its stored shares.
    struct UnlistedSeed: Equatable, Sendable {
        /// Who the remainder is split among; nil for everyone.
        var assignees: [UUID]?
        /// Set when the stored shares aren't an equal split of the remainder, e.g. a percentage
        /// split saved before items existed. They stay as they are until someone is picked.
        var customShares: [UUID: Int]?
    }

    /// Works out how an expense's unlisted remainder was split, since only the items are stored.
    static func seedUnlisted(
        totalMinor: Int,
        items: [ExpenseItemRecord],
        storedShares: [SplitCalculator.Share],
        participants: [UUID],
        paidBy: UUID
    ) -> UnlistedSeed {
        let unlisted = unlistedMinor(totalMinor: totalMinor, items: items)
        // Items that cover the whole amount still have to agree with the stored shares.
        guard unlisted >= 0, !participants.isEmpty else { return UnlistedSeed(assignees: nil, customShares: nil) }

        let itemShares = shares(totalMinor: 0, items: items, unlistedAssignees: nil, participants: participants, paidBy: paidBy)
        let itemAmounts = Dictionary(uniqueKeysWithValues: itemShares.map { ($0.userId, $0.amountMinor) })
        var remaining: [UUID: Int] = [:]
        for share in storedShares { remaining[share.userId, default: 0] += share.amountMinor }
        for (userId, minor) in itemAmounts { remaining[userId, default: 0] -= minor }

        func matches(_ assignees: [UUID]?) -> Bool {
            let split = shares(totalMinor: unlisted, items: [], unlistedAssignees: assignees, participants: participants, paidBy: paidBy)
            return split.allSatisfy { remaining[$0.userId, default: 0] == $0.amountMinor }
                && remaining.keys.allSatisfy { key in participants.contains(key) || remaining[key] == 0 }
        }

        let paying = participants.filter { remaining[$0, default: 0] > 0 }
        if matches(nil) { return UnlistedSeed(assignees: nil, customShares: nil) }
        if !paying.isEmpty, matches(paying) { return UnlistedSeed(assignees: paying, customShares: nil) }

        let custom = Dictionary(uniqueKeysWithValues: participants.map { ($0, remaining[$0, default: 0]) })
        // Even when some remainders are negative (items and shares disagree), keep
        // the derived remainder so the draft can reopen in amounts mode with the
        // stored split instead of silently switching to an equal unlisted split.
        if custom.values.reduce(0, +) == unlisted {
            return UnlistedSeed(assignees: nil, customShares: custom)
        }
        return UnlistedSeed(assignees: nil, customShares: nil)
    }

    /// The remainder's stored custom shares scaled to a new remainder, e.g. after the total changed.
    /// Cents that don't divide go to `paidBy`. Nil when there is nothing to scale from.
    static func scaledCustomShares(
        _ custom: [UUID: Int],
        to unlisted: Int,
        participants: [UUID],
        paidBy: UUID
    ) -> [UUID: Int]? {
        let people = participants.filter { custom[$0, default: 0] > 0 }
        guard unlisted >= 0, !people.isEmpty else { return nil }
        let split = SplitCalculator.weightedSplit(
            totalMinor: unlisted,
            participants: people.map { SplitCalculator.Participant(userId: $0, weight: custom[$0] ?? 0) },
            remainderTo: paidBy
        )
        return Dictionary(uniqueKeysWithValues: split.map { ($0.userId, $0.amountMinor) })
    }

    /// Whole percentages that give back exactly `custom` as shares of `total`, if there are such.
    static func matchingPercentages(_ custom: [UUID: Int], of total: Int, participants: [UUID], paidBy: UUID) -> [UUID: Int]? {
        guard total > 0, Set(custom.keys) == Set(participants) else { return nil }
        let percentages = custom.mapValues { Int((Double($0) / Double(total) * 100).rounded()) }
        guard percentages.values.reduce(0, +) == 100,
              let scaled = scaledCustomShares(percentages, to: total, participants: participants, paidBy: paidBy),
              participants.allSatisfy({ scaled[$0, default: 0] == custom[$0] }) else { return nil }
        return percentages
    }
}
