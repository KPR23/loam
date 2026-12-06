import Foundation

/// What a form knows about how an expense is split: who is in it, who paid, the items and
/// who the unlisted remainder is assigned to. Forms keep one as state; the math lives in `ItemSplit`.
struct ItemSplitDraft: Equatable, Sendable {
    /// The people besides the one filling in the form.
    var partnerIds: Set<UUID> = []
    /// Nil until chosen, which means the person filling in the form.
    var paidBy: UUID?
    var items: [ExpenseItemRecord] = []
    /// Who the unlisted remainder is split among; nil for everyone.
    var unlistedAssignees: [UUID]?
    /// A split saved before items existed (percentages, exact amounts) that the remainder keeps
    /// until someone is picked for it.
    var unlistedCustomShares: [UUID: Int]?

    /// The server's limit. The message that names it says 100, so change both.
    static let maxItems = 100

    var isSplit: Bool { !partnerIds.isEmpty }

    /// Opens an existing expense: its items, and who its remainder was split among, worked out from its shares.
    /// `myUserId` is whoever is editing; the creator hands out remainder cents first.
    init(expense: ExpenseRecord, myUserId: UUID) {
        partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: myUserId)
        paidBy = expense.paidBy
        items = expense.items
        guard isSplit else { return }
        let seed = ItemSplit.seedUnlisted(
            totalMinor: expense.amountMinor,
            items: expense.items,
            storedShares: expense.shares.map { SplitCalculator.Share(userId: $0.userId, amountMinor: $0.amountMinor) },
            participants: participants(myUserId: myUserId, creatorId: expense.createdBy),
            paidBy: expense.paidBy
        )
        unlistedAssignees = seed.assignees
        unlistedCustomShares = seed.customShares
    }

    init() {}

    /// Everyone in the expense, in the order cents that don't divide are handed out.
    func participants(myUserId: UUID, creatorId: UUID? = nil) -> [UUID] {
        ItemSplit.orderedParticipants(creator: creatorId ?? myUserId, others: partnerIds.union([myUserId]))
    }

    func payer(myUserId: UUID) -> UUID { paidBy ?? myUserId }

    func unlistedMinor(totalMinor: Int) -> Int {
        ItemSplit.unlistedMinor(totalMinor: totalMinor, items: items)
    }

    /// The custom split only applies to the people it was saved for and while nobody was picked.
    private func activeCustomShares(participants: [UUID]) -> [UUID: Int]? {
        guard unlistedAssignees == nil, let custom = unlistedCustomShares,
              Set(custom.keys) == Set(participants) else { return nil }
        return custom
    }

    /// Whether the remainder is still a split from before items, which the form shows as it is.
    func keepsCustomSplit(myUserId: UUID, creatorId: UUID? = nil) -> Bool {
        isSplit && activeCustomShares(participants: participants(myUserId: myUserId, creatorId: creatorId)) != nil
    }

    func shares(totalMinor: Int, myUserId: UUID, creatorId: UUID? = nil) -> [SplitCalculator.Share] {
        guard isSplit else { return SplitCalculator.personal(totalMinor: totalMinor, userId: myUserId) }
        let people = participants(myUserId: myUserId, creatorId: creatorId)
        return ItemSplit.shares(
            totalMinor: totalMinor,
            items: items,
            unlistedAssignees: unlistedAssignees,
            participants: people,
            paidBy: payer(myUserId: myUserId),
            unlistedCustomShares: activeCustomShares(participants: people)
        )
    }

    /// A row that was added and never filled in isn't an item.
    private static func isBlank(_ item: ExpenseItemRecord) -> Bool {
        item.amountMinor == 0 && item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The items as they are saved: no empty rows, and only people in the expense assigned.
    func savedItems(myUserId: UUID, creatorId: UUID? = nil) -> [ExpenseItemRecord] {
        ItemSplit.sanitized(items.filter { !Self.isBlank($0) }, participants: participants(myUserId: myUserId, creatorId: creatorId))
    }

    /// Why the split can't be saved, if it can't.
    func validationError(totalMinor: Int, requiresPartner: Bool = false) -> String? {
        if !isSplit, requiresPartner { return String(localized: "Select at least one person to split with.") }
        guard totalMinor > 0 else { return isSplit || !items.isEmpty ? String(localized: "Enter a valid amount.") : nil }
        if items.count > Self.maxItems { return String(localized: "An expense can have at most 100 items.") }
        if items.contains(where: { !Self.isBlank($0) && ($0.amountMinor <= 0 || $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }) {
            return String(localized: "Give every item a name and an amount.")
        }
        if unlistedMinor(totalMinor: totalMinor) < 0 {
            return String(localized: "The items add up to more than the expense total.")
        }
        return nil
    }

    // MARK: - Assigning

    /// Taps a person on an item (or the remainder): everyone becomes just them, then each tap adds or
    /// removes someone. Nobody left, or everybody, is everyone again.
    static func toggled(_ assignees: [UUID]?, userId: UUID, participants: [UUID]) -> [UUID]? {
        guard let assignees else { return [userId] }
        var chosen = Set(ItemSplit.assigned(assignees, among: participants))
        if chosen.contains(userId) { chosen.remove(userId) } else { chosen.insert(userId) }
        return ItemSplit.normalized(participants.filter(chosen.contains), participants: participants)
    }

    mutating func toggleItem(_ itemId: UUID, userId: UUID, participants: [UUID]) {
        guard let index = items.firstIndex(where: { $0.id == itemId }) else { return }
        items[index].assigneeIds = Self.toggled(items[index].assigneeIds, userId: userId, participants: participants)
    }

    mutating func toggleUnlisted(userId: UUID, participants: [UUID]) {
        unlistedAssignees = Self.toggled(unlistedAssignees, userId: userId, participants: participants)
        unlistedCustomShares = nil
    }

    mutating func assignItemToEveryone(_ itemId: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemId }) else { return }
        items[index].assigneeIds = nil
    }

    mutating func assignUnlistedToEveryone() {
        unlistedAssignees = nil
        unlistedCustomShares = nil
    }
}
