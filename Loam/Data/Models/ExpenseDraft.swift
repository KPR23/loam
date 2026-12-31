import Foundation

/// An expense as someone filled it in, before it is saved or put into an existing one.
struct ExpenseDraft: Sendable {
    enum Split: Sendable {
        case personal
        /// `shares` name everyone on the expense, its creator included, and add up to the amount.
        case shared(paidBy: UUID, shares: [SplitCalculator.Share])
    }

    var amountMinor: Int
    var currency: String
    var category: SpendCategory
    var title: String?
    var merchant: String?
    var note: String?
    var location: ExpenseLocation?
    var spentAt: Date
    var split = Split.personal
    var items: [ExpenseItemRecord] = []
}

extension SplitCalculator.Share {
    init(_ share: ExpenseShareRecord) { self.init(userId: share.userId, amountMinor: share.amountMinor) }
}

extension ExpenseRecord {
    init(_ draft: ExpenseDraft, createdBy userId: UUID) {
        self.init(amountMinor: draft.amountMinor, category: .other, paidBy: userId, createdBy: userId, shares: [])
        apply(draft)
    }

    mutating func apply(_ draft: ExpenseDraft) {
        amountMinor = draft.amountMinor
        currency = draft.currency
        spendCategory = draft.category
        title = ExpenseName.trimmed(draft.title)
        merchant = ExpenseName.trimmed(draft.merchant)
        note = ExpenseName.trimmed(draft.note)
        location = draft.location
        spentAt = AppPreferences.calendar.startOfDay(for: draft.spentAt)
        apply(draft.split, items: draft.items)
    }

    mutating func apply(_ split: ExpenseDraft.Split, items newItems: [ExpenseItemRecord]) {
        switch split {
        case .personal:
            paidBy = createdBy
            shares = [ExpenseShareRecord(userId: createdBy, amountMinor: amountMinor)]
        case let .shared(payer, amounts):
            paidBy = payer
            shares = ExpenseShareAcceptance.sharesWithAcceptance(calculatedShares: amounts, expense: self)
        }
        items = ItemSplit.sanitized(newItems, participants: shares.map(\.userId))
    }

    /// Everyone on the expense but `userId`.
    func participants(besides userId: UUID) -> [UUID] {
        shares.map(\.userId).filter { $0 != userId }
    }
}

extension RecurringRuleRecord {
    /// The rule repeating `seed`, its first occurrence, already advanced past it.
    func repeating(_ seed: ExpenseRecord) -> RecurringRuleRecord {
        var rule = self
        rule.amountMinor = seed.amountMinor
        rule.currency = seed.currency
        rule.category = seed.category
        rule.customCategory = seed.customCategory
        rule.title = seed.title
        rule.merchant = seed.merchant
        rule.note = seed.note
        rule.location = seed.location
        rule.paidBy = seed.paidBy
        rule.shares = seed.shares
        rule.nextOccurrence = nextOccurrence(after: seed.spentAt, calendar: AppPreferences.calendar)
        return rule
    }
}
