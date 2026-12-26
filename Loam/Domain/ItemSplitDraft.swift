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

    /// How the split is entered: from items, or as what each person owes.
    enum Mode: Equatable, Sendable {
        case items
        case amounts
    }

    var mode: Mode = .items
    /// What each person owes in `.amounts` mode, in minor units. A person with no entry has none typed yet.
    var exactAmounts: [UUID: Int] = [:]
    /// Splits the unlisted remainder by percentage instead of equally. Only the remainder has them.
    var unlistedPercentages: [UUID: Int]?
    /// True after the member picks Amounts. Reopening an uneven split in Amounts
    /// leaves this false so a title-only save can keep the stored items.
    var clearsItemsOnSave = false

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
        guard let custom = seed.customShares else { return }
        let unlisted = ItemSplit.unlistedMinor(totalMinor: expense.amountMinor, items: expense.items)
        let people = participants(myUserId: myUserId, creatorId: expense.createdBy)
        // An uneven split reopens as percentages when they give back exactly what was saved, and as
        // the exact amounts otherwise. The remainder's stored split stays, so Items shows it unchanged.
        if let percentages = ItemSplit.matchingPercentages(custom, of: unlisted, participants: people, paidBy: expense.paidBy) {
            unlistedPercentages = percentages
            unlistedCustomShares = nil
        } else {
            mode = .amounts
            let stored = Dictionary(expense.shares.map { ($0.userId, $0.amountMinor) }, uniquingKeysWith: +)
            exactAmounts = Dictionary(uniqueKeysWithValues: people.map { ($0, stored[$0] ?? 0) })
            // Negative remainder shares mean items and balances disagree; amounts
            // mode keeps the stored split, and Items must not reuse the negatives.
            if custom.values.contains(where: { $0 < 0 }) {
                unlistedCustomShares = nil
            }
        }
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
        if mode == .amounts, let amounts = enteredAmounts(participants: people), amounts.values.reduce(0, +) == totalMinor {
            return people.map { SplitCalculator.Share(userId: $0, amountMinor: amounts[$0] ?? 0) }
        }
        let items = mode == .items ? items : []
        return ItemSplit.shares(
            totalMinor: totalMinor,
            items: items,
            unlistedAssignees: unlistedAssignees,
            participants: people,
            paidBy: payer(myUserId: myUserId),
            unlistedCustomShares: activePercentages(participants: people) ?? activeCustomShares(participants: people)
        )
    }

    /// The percentages, when everyone in the expense has one.
    private func activePercentages(participants: [UUID]) -> [UUID: Int]? {
        guard mode == .items, let percentages = unlistedPercentages,
              Set(percentages.keys) == Set(participants), percentages.values.allSatisfy({ $0 >= 0 }),
              percentages.values.reduce(0, +) == 100 else { return nil }
        return percentages
    }

    /// What everyone owes, or nil while someone has nothing entered.
    private func enteredAmounts(participants: [UUID]) -> [UUID: Int]? {
        var amounts: [UUID: Int] = [:]
        for userId in participants {
            guard let minor = exactAmounts[userId], minor >= 0 else { return nil }
            amounts[userId] = minor
        }
        return amounts
    }

    /// A row that was added and never filled in isn't an item.
    private static func isBlank(_ item: ExpenseItemRecord) -> Bool {
        item.amountMinor == 0 && item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The items as they are saved: no empty rows, and only people in the expense assigned.
    func savedItems(myUserId: UUID, creatorId: UUID? = nil) -> [ExpenseItemRecord] {
        // Amounts mode drops items only after the member chooses it. An expense that
        // reopens in Amounts because the remainder isn't whole percentages keeps them.
        if mode == .amounts, isSplit, clearsItemsOnSave { return [] }
        return ItemSplit.sanitized(items.filter { !Self.isBlank($0) }, participants: participants(myUserId: myUserId, creatorId: creatorId))
    }

    /// Why the split can't be saved, if it can't.
    func validationError(totalMinor: Int, requiresPartner: Bool = false, myUserId: UUID? = nil, creatorId: UUID? = nil) -> String? {
        if !isSplit, requiresPartner { return String(localized: "Select at least one person to split with.") }
        guard totalMinor > 0 else { return isSplit || !items.isEmpty ? String(localized: "Enter a valid amount.") : nil }
        if isSplit, mode == .amounts {
            if let error = amountsError(totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId) { return error }
            // Items that are still saved have to fit the total too.
            return clearsItemsOnSave ? nil : itemsTotalError(totalMinor: totalMinor)
        }
        if items.count > Self.maxItems { return String(localized: "An expense can have at most 100 items.") }
        if items.contains(where: { !Self.isBlank($0) && ($0.amountMinor <= 0 || $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }) {
            return String(localized: "Give every item a name and an amount.")
        }
        if let error = itemsTotalError(totalMinor: totalMinor) { return error }
        if isSplit, let unlistedPercentages, let myUserId {
            let people = participants(myUserId: myUserId, creatorId: creatorId)
            // Keys must match the current people, same as activePercentages: a removed
            // person's leftover entry must not let a partial split pass validation.
            guard Set(unlistedPercentages.keys) == Set(people),
                  unlistedPercentages.values.allSatisfy({ $0 >= 0 }) else {
                return String(localized: "Enter a percentage for every person.")
            }
            guard unlistedPercentages.values.reduce(0, +) == 100 else {
                return String(localized: "Percentage shares must total 100%.")
            }
        }
        return nil
    }

    private func itemsTotalError(totalMinor: Int) -> String? {
        unlistedMinor(totalMinor: totalMinor) < 0 ? String(localized: "The items add up to more than the expense total.") : nil
    }

    private func amountsError(totalMinor: Int, myUserId: UUID?, creatorId: UUID?) -> String? {
        guard let myUserId else { return nil }
        let people = participants(myUserId: myUserId, creatorId: creatorId)
        guard let amounts = enteredAmounts(participants: people) else {
            return String(localized: "Enter an amount for every person.")
        }
        return amounts.values.reduce(0, +) == totalMinor ? nil : String(localized: "Exact shares must total the expense amount.")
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

    // MARK: - Modes

    /// Switches between items and amounts. Amounts start from the split as it stands, so nothing moves.
    mutating func setMode(_ newMode: Mode, totalMinor: Int, myUserId: UUID, creatorId: UUID? = nil) {
        guard newMode != mode else { return }
        if newMode == .amounts {
            let current = shares(totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId)
            exactAmounts = Dictionary(uniqueKeysWithValues: current.map { ($0.userId, $0.amountMinor) })
            clearsItemsOnSave = true
        } else {
            clearsItemsOnSave = false
        }
        mode = newMode
    }

    /// Sets one person's percentage of the remainder. With two people the other share is what's left of
    /// 100, so 30 on one makes the other 70. It is written here, not through the other person's field, so
    /// the two can't set each other off. Three or more people keep their own values.
    mutating func setUnlistedPercentage(_ value: Int?, for userId: UUID, among participants: [UUID]) {
        let value = value.map { min(max($0, 0), 100) }
        unlistedPercentages?[userId] = value
        guard unlistedPercentages != nil, participants.count == 2,
              let other = participants.first(where: { $0 != userId }) else { return }
        unlistedPercentages?[other] = 100 - (value ?? 0)
    }

    /// Splits the remainder by percentage, starting from equal shares, or back to picking people.
    mutating func setUnlistedPercentages(_ enabled: Bool, myUserId: UUID, creatorId: UUID? = nil) {
        unlistedCustomShares = nil
        guard enabled else { unlistedPercentages = nil; return }
        let people = participants(myUserId: myUserId, creatorId: creatorId)
        let base = 100 / max(1, people.count)
        var percentages = Dictionary(uniqueKeysWithValues: people.map { ($0, base) })
        let payerId = payer(myUserId: myUserId)
        percentages[people.contains(payerId) ? payerId : people[0], default: 0] += 100 - base * people.count
        unlistedPercentages = percentages
        unlistedAssignees = nil
    }
}
