import Foundation

/// What a form knows about how an expense is split: who is in it, who paid, the way it is split
/// and what was entered for it. Forms keep one as state; the math lives in `ItemSplit`.
struct ItemSplitDraft: Equatable, Sendable {
    /// The people besides the one filling in the form.
    var partnerIds: Set<UUID> = [] {
        didSet {
            let removed = oldValue.subtracting(partnerIds)
            // Someone who leaves and comes back is in the split again, like anyone new.
            leftOutOfEqual.subtract(removed)
            if let paidBy, removed.contains(paidBy) { self.paidBy = nil }
        }
    }
    /// Nil until chosen, which means the person filling in the form.
    var paidBy: UUID?
    var items: [ExpenseItemRecord] = []
    /// Who shares what no item covers in `.items` mode; nil for everyone.
    var unlistedAssignees: [UUID]?
    /// Who doesn't pay in `.equal` mode. It holds who is out, so people added later are in.
    var leftOutOfEqual: Set<UUID> = []

    /// The server's limit. The message that names it says 100, so change both.
    static let maxItems = 100

    /// How the expense is split. Only `.items` uses the items; the others split the whole amount.
    enum Mode: Equatable, Sendable, CaseIterable {
        case equal
        case percentages
        case amounts
        case items
    }

    var mode: Mode = .equal
    /// What each person owes in `.amounts` mode, in minor units. A person with no entry has none typed yet.
    var exactAmounts: [UUID: Int] = [:]
    /// What each person pays in `.percentages` mode, as whole percentages of the amount.
    var percentages: [UUID: Int] = [:]
    /// Only suggestions can absorb a remainder. A typed zero is as deliberate as any other amount.
    private var typedAmounts: Set<UUID> = []
    private var typedPercentages: Set<UUID> = []
    /// True after the member picks a way to split that has no items. Reopening an uneven split
    /// in Amounts leaves this false so a title-only save can keep the stored items.
    var clearsItemsOnSave = false

    /// Everything that was entered, to tell whether a way to split was changed or only looked at.
    private struct Entered: Equatable, Sendable {
        var totalMinor: Int
        var partnerIds: Set<UUID>
        var items: [ExpenseItemRecord]
        var unlistedAssignees: [UUID]?
        var leftOutOfEqual: Set<UUID>
        var exactAmounts: [UUID: Int]
        var percentages: [UUID: Int]
    }

    /// What was entered when the current mode was opened. Nil in a new split.
    private var enteredAtModeStart: Entered?
    /// The modes that start from the split as it stands when opened next, because it changed in another one.
    private var modesToRefill: Set<Mode> = [.amounts, .percentages]
    /// Set while Amounts holds the split of an expense saved with items, which going back to it keeps.
    private var amountsKeepItems = false

    var isSplit: Bool { !partnerIds.isEmpty }

    /// Opens an existing expense the way it was split, worked out from its items and shares.
    /// `myUserId` is whoever is editing; the creator hands out remainder cents first.
    init(expense: ExpenseRecord, myUserId: UUID) {
        partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: myUserId)
        paidBy = expense.paidBy
        items = expense.items
        mode = items.isEmpty ? .equal : .items
        guard isSplit else { return }
        let people = participants(myUserId: myUserId, creatorId: expense.createdBy)
        let seed = ItemSplit.seedUnlisted(
            totalMinor: expense.amountMinor,
            items: expense.items,
            storedShares: expense.shares.map { SplitCalculator.Share(userId: $0.userId, amountMinor: $0.amountMinor) },
            participants: people,
            paidBy: expense.paidBy
        )
        if items.isEmpty {
            if let sharing = seed.assignees { leftOutOfEqual = Set(people).subtracting(sharing) }
        } else {
            unlistedAssignees = seed.assignees
        }
        defer { enteredAtModeStart = entered(totalMinor: expense.amountMinor) }
        guard let custom = seed.customShares else { return }
        // An uneven split reopens as percentages when they give back exactly what was saved, and as
        // the exact amounts otherwise. Percentages are of the whole amount, so not next to items.
        if items.isEmpty,
           let matching = ItemSplit.matchingPercentages(custom, of: expense.amountMinor, participants: people, paidBy: expense.paidBy) {
            mode = .percentages
            percentages = matching
            modesToRefill.remove(.percentages)
        } else {
            mode = .amounts
            let stored = Dictionary(expense.shares.map { ($0.userId, $0.amountMinor) }, uniquingKeysWith: +)
            exactAmounts = Dictionary(uniqueKeysWithValues: people.map { ($0, stored[$0] ?? 0) })
            modesToRefill.remove(.amounts)
            amountsKeepItems = !items.isEmpty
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

    func shares(totalMinor: Int, myUserId: UUID, creatorId: UUID? = nil) -> [SplitCalculator.Share] {
        guard isSplit else { return SplitCalculator.personal(totalMinor: totalMinor, userId: myUserId) }
        let people = participants(myUserId: myUserId, creatorId: creatorId)
        if mode == .amounts, let amounts = enteredAmounts(participants: people), amounts.values.reduce(0, +) == totalMinor {
            return people.map { SplitCalculator.Share(userId: $0, amountMinor: amounts[$0] ?? 0) }
        }
        return ItemSplit.shares(
            totalMinor: totalMinor,
            items: mode == .items ? items : [],
            unlistedAssignees: mode == .items ? unlistedAssignees : equalSharers(among: people),
            participants: people,
            paidBy: payer(myUserId: myUserId),
            unlistedCustomShares: mode == .percentages ? completePercentages(participants: people) : nil
        )
    }

    /// Who pays in an equal split. Everyone when only people who were left out remain.
    func equalSharers(among participants: [UUID]) -> [UUID] {
        let sharers = participants.filter { !leftOutOfEqual.contains($0) }
        return sharers.isEmpty ? participants : sharers
    }

    /// The percentages of the people in the expense, once everyone has one and they come to 100.
    func completePercentages(participants: [UUID]) -> [UUID: Int]? {
        let entered = percentages.filter { participants.contains($0.key) }
        guard entered.count == participants.count, entered.values.reduce(0, +) == 100 else { return nil }
        return entered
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

    /// Whether saving keeps the items. Another way to split drops them only after the member chooses it:
    /// an expense with items that reopens in Amounts keeps them.
    private var savesItems: Bool { !isSplit || mode == .items || !clearsItemsOnSave }

    /// Whether there are items that the chosen way to split would drop, which the form warns about.
    var losesItemsOnSave: Bool { !savesItems && items.contains { !Self.isBlank($0) } }

    /// The items as they are saved: no empty rows, and only people in the expense assigned.
    func savedItems(myUserId: UUID, creatorId: UUID? = nil) -> [ExpenseItemRecord] {
        guard savesItems else { return [] }
        return ItemSplit.sanitized(items.filter { !Self.isBlank($0) }, participants: participants(myUserId: myUserId, creatorId: creatorId))
    }

    func expenseSplit(totalMinor: Int, myUserId: UUID) -> ExpenseDraft.Split {
        guard isSplit else { return .personal }
        return .shared(paidBy: payer(myUserId: myUserId), shares: shares(totalMinor: totalMinor, myUserId: myUserId))
    }

    /// Why the split can't be saved, if it can't.
    func validationError(totalMinor: Int, requiresPartner: Bool = false, myUserId: UUID? = nil, creatorId: UUID? = nil) -> String? {
        if !isSplit, requiresPartner { return String(localized: "Select at least one person to split with.") }
        guard totalMinor > 0 else { return isSplit || !items.isEmpty ? String(localized: "Enter a valid amount.") : nil }
        if isSplit, mode == .amounts {
            if let error = amountsError(totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId) { return error }
        }
        if isSplit, mode == .percentages, let myUserId {
            let people = participants(myUserId: myUserId, creatorId: creatorId)
            guard people.allSatisfy({ percentages[$0] != nil }) else { return String(localized: "Enter a percentage for every person.") }
            guard completePercentages(participants: people) != nil else { return String(localized: "Percentage shares must total 100%.") }
        }
        guard savesItems else { return nil }
        if items.count > Self.maxItems { return String(localized: "An expense can have at most 100 items.") }
        if items.contains(where: { !Self.isBlank($0) && ($0.amountMinor <= 0 || $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }) {
            return String(localized: "Give every item a name and an amount.")
        }
        return itemsTotalError(totalMinor: totalMinor)
    }

    /// Whether an expense that is only mine can't be saved because of its items, which are otherwise not listed.
    func soloItemsNeedFixing(totalMinor: Int) -> Bool {
        !isSplit && totalMinor > 0 && validationError(totalMinor: totalMinor) != nil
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
        // Someone leaving the expense can turn the people picked into everyone, which the chips show as such.
        guard let assignees = ItemSplit.normalized(assignees, participants: participants) else { return [userId] }
        var chosen = Set(ItemSplit.assigned(assignees, among: participants))
        if chosen.contains(userId) { chosen.remove(userId) } else { chosen.insert(userId) }
        return ItemSplit.normalized(participants.filter(chosen.contains), participants: participants)
    }

    /// Adds someone to an equal split or takes them out of it. The last person stays: someone has to pay.
    mutating func toggleEqual(userId: UUID, participants: [UUID]) {
        var sharers = Set(equalSharers(among: participants))
        if sharers.contains(userId) {
            guard sharers.count > 1 else { return }
            sharers.remove(userId)
        } else {
            sharers.insert(userId)
        }
        leftOutOfEqual = Set(participants).subtracting(sharers)
    }

    // MARK: - Items

    /// Puts a changed item back, or adds it when it is new. Items belong to `.items`, so someone who lists
    /// them before adding people finds them there.
    mutating func saveItem(_ item: ExpenseItemRecord) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
        mode = .items
        clearsItemsOnSave = false
    }

    /// Removes items. With none left there is no rest to give anyone, and an expense that is only mine
    /// goes back to splitting equally.
    mutating func removeItems(atOffsets offsets: IndexSet) {
        for index in offsets.sorted(by: >) { items.remove(at: index) }
        guard items.isEmpty else { return }
        unlistedAssignees = nil
        if !isSplit { mode = .equal }
    }

    // MARK: - Modes

    private func entered(totalMinor: Int) -> Entered {
        Entered(
            totalMinor: totalMinor,
            partnerIds: partnerIds,
            items: items,
            unlistedAssignees: unlistedAssignees,
            leftOutOfEqual: leftOutOfEqual,
            exactAmounts: exactAmounts,
            percentages: percentages
        )
    }

    /// Start from the current split. After edits in another mode, refresh suggestions but keep
    /// any shares the member explicitly entered here.
    mutating func setMode(_ newMode: Mode, totalMinor: Int, myUserId: UUID, creatorId: UUID? = nil) {
        guard newMode != mode else { return }
        if let enteredAtModeStart, enteredAtModeStart != entered(totalMinor: totalMinor) {
            modesToRefill = Set([.amounts, .percentages]).subtracting([mode])
            if mode != .amounts { amountsKeepItems = false }
        }
        if modesToRefill.remove(newMode) != nil {
            let people = participants(myUserId: myUserId, creatorId: creatorId)
            let current = Dictionary(uniqueKeysWithValues: shares(totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId).map { ($0.userId, $0.amountMinor) })
            if newMode == .amounts {
                let typed = exactAmounts.filter { typedAmounts.contains($0.key) }
                exactAmounts = current.merging(typed) { _, entered in entered }
            } else {
                let typed = percentages.filter { typedPercentages.contains($0.key) }
                percentages = wholePercentages(of: current, total: totalMinor, participants: people, paidBy: payer(myUserId: myUserId))
                    .merging(typed) { _, entered in entered }
            }
        }
        clearsItemsOnSave = newMode != .items && !(newMode == .amounts && amountsKeepItems)
        mode = newMode
        fillRemainder(totalMinor: totalMinor, among: participants(myUserId: myUserId, creatorId: creatorId))
        enteredAtModeStart = entered(totalMinor: totalMinor)
    }

    /// The whole percentages closest to `amounts`: exactly them when there are such, otherwise rounded
    /// down with what's left on whoever paid. Equal while there is no amount yet.
    private func wholePercentages(of amounts: [UUID: Int], total: Int, participants: [UUID], paidBy: UUID) -> [UUID: Int] {
        if let matching = ItemSplit.matchingPercentages(amounts, of: total, participants: participants, paidBy: paidBy) { return matching }
        let weights = amounts.values.contains { $0 > 0 } ? amounts : amounts.mapValues { _ in 1 }
        let rounded = ItemSplit.scaledCustomShares(weights, to: 100, participants: participants, paidBy: paidBy) ?? [:]
        return Dictionary(uniqueKeysWithValues: participants.map { ($0, rounded[$0] ?? 0) })
    }

    /// Recalculate only the last untouched share, regardless of which row was edited first.
    /// Keep a cleared field empty for typing. It can take the rest on a later edit to another row.
    mutating func setAmount(_ minor: Int?, for userId: UUID, totalMinor: Int, among participants: [UUID]) {
        exactAmounts[userId] = minor
        guard minor != nil else {
            typedAmounts.remove(userId)
            return
        }
        typedAmounts.insert(userId)
        Self.fill(&exactAmounts, to: totalMinor, keeping: typedAmounts, among: participants)
    }

    mutating func setPercentage(_ value: Int?, for userId: UUID, among participants: [UUID]) {
        percentages[userId] = value.map { min(max($0, 0), 100) }
        guard value != nil else {
            typedPercentages.remove(userId)
            return
        }
        typedPercentages.insert(userId)
        Self.fill(&percentages, to: 100, keeping: typedPercentages, among: participants)
    }

    /// Refresh the suggested share when someone joins or the expense total changes.
    mutating func fillRemainder(totalMinor: Int, among participants: [UUID]) {
        switch mode {
        case .amounts: Self.fill(&exactAmounts, to: totalMinor, keeping: typedAmounts, among: participants)
        case .percentages: Self.fill(&percentages, to: 100, keeping: typedPercentages, among: participants)
        case .equal, .items: break
        }
    }

    /// Keep a typed overage visible for validation without giving anyone a negative share.
    private static func fill(_ values: inout [UUID: Int], to total: Int, keeping typed: Set<UUID>, among participants: [UUID]) {
        guard total > 0, participants.count > 1 else { return }
        let remaining = participants.filter { !typed.contains($0) }
        guard remaining.count == 1, let last = remaining.first else { return }
        var rest = total
        for id in participants where id != last {
            guard let value = values[id], value >= 0 else { return }
            rest = max(0, rest - value)
        }
        values[last] = rest
    }
}
