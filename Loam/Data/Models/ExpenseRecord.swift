import Foundation

struct ExpenseShareRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var userId: UUID
    var amountMinor: Int
    var status: ExpenseShareStatus
    var respondedAt: Date?
    var acceptedViaTrust: Bool
    /// This person's own category for their share; nil until they file it, when the
    /// expense's category stands in. A custom one is filed under `.other`, like on the expense.
    var category: ExpenseCategory?
    var customCategory: CustomCategory?

    init(
        id: UUID = UUID(),
        userId: UUID,
        amountMinor: Int,
        status: ExpenseShareStatus = .accepted,
        respondedAt: Date? = nil,
        acceptedViaTrust: Bool = false,
        category: ExpenseCategory? = nil,
        customCategory: CustomCategory? = nil
    ) {
        self.id = id
        self.userId = userId
        self.amountMinor = amountMinor
        self.status = status
        self.respondedAt = respondedAt
        self.acceptedViaTrust = acceptedViaTrust
        self.category = customCategory == nil ? category : .other
        self.customCategory = customCategory
    }

    /// The category this person filed their share under, if they did.
    var ownCategory: SpendCategory? {
        if let customCategory { return .custom(customCategory) }
        return category.map(SpendCategory.builtIn)
    }

    var countsInSummary: Bool { status.isCountedInSummary }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        userId = try container.decode(UUID.self, forKey: .userId)
        amountMinor = try container.decode(Int.self, forKey: .amountMinor)
        status = try container.decodeIfPresent(ExpenseShareStatus.self, forKey: .status) ?? .accepted
        respondedAt = try container.decodeIfPresent(Date.self, forKey: .respondedAt)
        acceptedViaTrust = try container.decodeIfPresent(Bool.self, forKey: .acceptedViaTrust) ?? false
        category = try container.decodeIfPresent(ExpenseCategory.self, forKey: .category)
        customCategory = try container.decodeIfPresent(CustomCategory.self, forKey: .customCategory)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case userId
        case amountMinor
        case status
        case respondedAt
        case acceptedViaTrust
        case category
        case customCategory
    }
}

struct ExpenseRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var amountMinor: Int
    var currency: String
    var category: ExpenseCategory {
        didSet {
            if oldValue != category { categoryCorrectedByAI = nil }
        }
    }
    /// The creator's own category; `category` is then `.other`.
    var customCategory: CustomCategory? {
        didSet {
            if oldValue != customCategory { categoryCorrectedByAI = nil }
        }
    }
    /// Set while Apple Intelligence chose the category and nobody has changed it since.
    var categoryCorrectedByAI: Bool?
    var title: String? {
        didSet {
            if oldValue != title { titleCorrectedByAI = nil }
        }
    }
    var titleCorrectedByAI: Bool?
    /// Where the money went ("Biedronka"), apart from what it was for (the title, "Zakupy").
    /// Apple Pay fills it from the payment; a cleaned-up name, so it can key a logo later.
    var merchant: String? {
        didSet {
            if oldValue != merchant { merchantCorrectedByAI = nil }
        }
    }
    var merchantCorrectedByAI: Bool?
    var note: String?
    var location: ExpenseLocation?
    /// Calendar day only — time component ignored for month aggregation.
    var spentAt: Date
    var paidBy: UUID
    var createdBy: UUID
    var version: Int?
    var recurringId: UUID?
    var shares: [ExpenseShareRecord]
    /// What the expense was made of, in order. Their sum never exceeds the amount; the rest is unlisted.
    var items: [ExpenseItemRecord]
    var createdAt: Date
    var updatedAt: Date
    /// When set, the merchant refunded this expense. It stays visible (struck through) but
    /// drops out of spend totals and balances; repayments already recorded are left alone.
    var refundedAt: Date?
    /// The on-device repository stores this alongside the title so both are written together.
    var walletTitleCorrection: WalletTitleCorrection?
    var walletCategoryCorrection: WalletCategoryCorrection?
    /// How many of the versions so far were AI corrections (nil before any).
    var aiCorrectionCount: Int?

    init(
        id: UUID = UUID(),
        amountMinor: Int,
        currency: String = "PLN",
        category: ExpenseCategory,
        customCategory: CustomCategory? = nil,
        title: String? = nil,
        merchant: String? = nil,
        note: String? = nil,
        location: ExpenseLocation? = nil,
        spentAt: Date = Date(),
        paidBy: UUID,
        createdBy: UUID,
        version: Int = 1,
        recurringId: UUID? = nil,
        shares: [ExpenseShareRecord],
        items: [ExpenseItemRecord] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        titleCorrectedByAI: Bool? = nil,
        merchantCorrectedByAI: Bool? = nil,
        categoryCorrectedByAI: Bool? = nil,
        refundedAt: Date? = nil
    ) {
        self.id = id
        self.amountMinor = amountMinor
        self.currency = currency
        self.category = customCategory == nil ? category : .other
        self.customCategory = customCategory
        self.title = title
        self.merchant = merchant
        self.note = note
        self.location = location
        self.spentAt = AppPreferences.calendar.startOfDay(for: spentAt)
        self.paidBy = paidBy
        self.createdBy = createdBy
        self.version = version
        self.recurringId = recurringId
        self.shares = shares
        self.items = items
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.titleCorrectedByAI = titleCorrectedByAI
        self.merchantCorrectedByAI = merchantCorrectedByAI
        self.categoryCorrectedByAI = categoryCorrectedByAI
        self.refundedAt = refundedAt
    }

    var isRefunded: Bool { refundedAt != nil }

    /// Creator owns the row; payer is who received the merchant refund. Either may mark it.
    func canMarkRefund(by userId: UUID) -> Bool {
        createdBy == userId || paidBy == userId
    }

    /// Copies saved before items existed have none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        amountMinor = try container.decode(Int.self, forKey: .amountMinor)
        currency = try container.decode(String.self, forKey: .currency)
        category = try container.decode(ExpenseCategory.self, forKey: .category)
        customCategory = try container.decodeIfPresent(CustomCategory.self, forKey: .customCategory)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        titleCorrectedByAI = try container.decodeIfPresent(Bool.self, forKey: .titleCorrectedByAI)
        merchant = try container.decodeIfPresent(String.self, forKey: .merchant)
        merchantCorrectedByAI = try container.decodeIfPresent(Bool.self, forKey: .merchantCorrectedByAI)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        location = try container.decodeIfPresent(ExpenseLocation.self, forKey: .location)
        spentAt = try container.decode(Date.self, forKey: .spentAt)
        paidBy = try container.decode(UUID.self, forKey: .paidBy)
        createdBy = try container.decode(UUID.self, forKey: .createdBy)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
        recurringId = try container.decodeIfPresent(UUID.self, forKey: .recurringId)
        shares = try container.decode([ExpenseShareRecord].self, forKey: .shares)
        items = try container.decodeIfPresent([ExpenseItemRecord].self, forKey: .items) ?? []
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        categoryCorrectedByAI = try container.decodeIfPresent(Bool.self, forKey: .categoryCorrectedByAI)
        refundedAt = try container.decodeIfPresent(Date.self, forKey: .refundedAt)
        walletTitleCorrection = try container.decodeIfPresent(WalletTitleCorrection.self, forKey: .walletTitleCorrection)
        walletCategoryCorrection = try container.decodeIfPresent(WalletCategoryCorrection.self, forKey: .walletCategoryCorrection)
        aiCorrectionCount = try container.decodeIfPresent(Int.self, forKey: .aiCorrectionCount)
    }

    /// The title, then the merchant, then the category name.
    var displayTitle: String {
        ExpenseName.display(title: title, merchant: merchant, fallback: spendCategory.displayName)
    }

    /// The merchant, shown under a title that says something else ("Zakupy" at "Biedronka").
    var merchantSubtitle: String? {
        ExpenseName.subtitle(title: title, merchant: merchant)
    }

    /// Whether Apple Intelligence wrote the name shown as `displayTitle`.
    var displayTitleCorrectedByAI: Bool {
        if hasCustomTitle { return titleCorrectedByAI == true }
        return ExpenseName.trimmed(merchant) != nil && merchantCorrectedByAI == true
    }

    var spendCategory: SpendCategory {
        get { customCategory.map(SpendCategory.custom) ?? .builtIn(category) }
        set {
            category = newValue.builtInCategory
            customCategory = newValue.customCategory
        }
    }

    /// The category `userId` sees: the one they filed their own share under, else the expense's.
    func spendCategory(for userId: UUID?) -> SpendCategory {
        if let userId, let own = shareRecord(for: userId)?.ownCategory { return own }
        return spendCategory
    }

    var hasCustomTitle: Bool {
        !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var money: Money {
        Money(amountMinor: amountMinor, currencyCode: currency)
    }

    func share(for userId: UUID) -> Money {
        let minor = shares.first(where: { $0.userId == userId })?.amountMinor ?? 0
        return Money(amountMinor: minor, currencyCode: currency)
    }

    /// Each person's share, whatever they answered.
    var shareAmounts: [UUID: Int] {
        Dictionary(shares.map { ($0.userId, $0.amountMinor) }, uniquingKeysWith: +)
    }

    var isShared: Bool { shares.contains { $0.userId != createdBy } }

    /// Someone besides `userId` still carries part of this expense: they have
    /// not declined it and either owe a share or paid for it.
    func isSharedWithOthers(for userId: UUID) -> Bool {
        shares.contains { share in
            share.userId != userId
                && share.status != .rejected
                && (share.amountMinor > 0 || share.userId == paidBy)
        }
    }

    var isRecurring: Bool { recurringId != nil }

    /// What no item covers: the total minus the items, never below zero.
    var unlistedMinor: Int { max(0, amountMinor - items.reduce(0) { $0 + $1.amountMinor }) }

    /// You paid (`paidBy`) → branch; otherwise you were added as a participant → pull.
    /// Matches Home amount-accessory shared icons.
    func sharedSplitSystemImage(for userId: UUID?) -> String {
        if let userId, paidBy == userId {
            return "arrow.trianglehead.branch"
        }
        return "arrow.trianglehead.pull"
    }

    func shareRecord(for userId: UUID) -> ExpenseShareRecord? {
        shares.first(where: { $0.userId == userId })
    }

    func shareStatus(for userId: UUID) -> ExpenseShareStatus {
        shareRecord(for: userId)?.status ?? .accepted
    }

    func countsTowardSummary(for userId: UUID) -> Bool {
        !isRefunded && (shareRecord(for: userId)?.countsInSummary ?? false)
    }

    func isPendingAcceptance(for userId: UUID) -> Bool {
        !isRefunded && isShared && createdBy != userId && shareStatus(for: userId) == .pending
    }

    func acceptedShareMinor(for userId: UUID) -> Int {
        guard countsTowardSummary(for: userId) else { return 0 }
        return shareRecord(for: userId)?.amountMinor ?? 0
    }

    /// What `userId` paid that others owe back: their accepted shares of an expense `userId` paid.
    /// Matches what balances count as owed, so pending, declined and refunded shares are left out.
    func frontedForOthersMinor(by userId: UUID) -> Int {
        guard !isRefunded, paidBy == userId, shareRecord(for: userId)?.status == .accepted else { return 0 }
        return shares
            .filter { $0.userId != userId && $0.status == .accepted && $0.amountMinor > 0 }
            .reduce(0) { $0 + $1.amountMinor }
    }
}

/// How an expense is named: its title, then its merchant, then a fallback such as the category.
enum ExpenseName {
    static func trimmed(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func display(title: String?, merchant: String?, fallback: String) -> String {
        trimmed(title) ?? trimmed(merchant) ?? fallback
    }

    static func subtitle(title: String?, merchant: String?) -> String? {
        guard let title = trimmed(title), let merchant = trimmed(merchant),
              title.caseInsensitiveCompare(merchant) != .orderedSame else { return nil }
        return merchant
    }
}

/// Apple Pay's merchant name before and after it was cleaned up. Older versions corrected the
/// title, so the history reads the same either way.
struct WalletTitleCorrection: Codable, Hashable, Sendable {
    let previousTitle: String
    let correctedTitle: String
    let occurredAt: Date
    let usedAppleIntelligence: Bool?
    /// When the member undid the correction (on-device history only).
    var revertedAt: Date?
}

/// The category Apple Intelligence gave an Apple Pay expense, and the one it replaced. The ids are
/// `SpendCategory.id`; the labels are what the history shows (a built-in key or a custom name).
struct WalletCategoryCorrection: Codable, Hashable, Sendable {
    let eventId: UUID
    let previousCategoryId: String
    let correctedCategoryId: String
    let previousLabel: String
    let correctedLabel: String
    let occurredAt: Date
    let usedAppleIntelligence: Bool?
    /// When the member undid the correction (on-device history only).
    var revertedAt: Date?

    init(
        eventId: UUID = UUID(), previous: SpendCategory, corrected: SpendCategory,
        occurredAt: Date = Date(), usedAppleIntelligence: Bool? = true
    ) {
        self.eventId = eventId
        previousCategoryId = previous.id
        correctedCategoryId = corrected.id
        previousLabel = previous.activityLabel
        correctedLabel = corrected.activityLabel
        self.occurredAt = occurredAt
        self.usedAppleIntelligence = usedAppleIntelligence
    }
}

/// A field Apple Intelligence changed after an Apple Pay payment was saved.
enum WalletCorrectionField: String, Sendable {
    case merchant
    case category
}

/// What Apple Intelligence changed on an Apple Pay expense.
enum WalletCorrection: Sendable {
    case merchant(WalletTitleCorrection)
    case category(WalletCategoryCorrection, to: SpendCategory)
}

extension ExpenseRecord {
    /// Applies the correction while the field still holds what it replaced, and says whether it did.
    @discardableResult
    mutating func apply(_ correction: WalletCorrection) -> Bool {
        switch correction {
        case let .merchant(change):
            guard merchant == change.previousTitle else { return false }
            merchant = change.correctedTitle
            merchantCorrectedByAI = change.usedAppleIntelligence
            walletTitleCorrection = change
            updatedAt = change.occurredAt
        case let .category(change, category):
            guard spendCategory.id == change.previousCategoryId else { return false }
            spendCategory = category
            categoryCorrectedByAI = change.usedAppleIntelligence
            walletCategoryCorrection = change
            updatedAt = change.occurredAt
        }
        version = (version ?? 1) + 1
        aiCorrectionCount = (aiCorrectionCount ?? 0) + 1
        return true
    }

    func validate() throws {
        guard shares.reduce(0, { $0 + $1.amountMinor }) == amountMinor else { throw ExpenseRepositoryError.invalidShares }
        guard items.allSatisfy({ $0.amountMinor >= 0 }),
              items.reduce(0, { $0 + $1.amountMinor }) <= amountMinor else { throw ExpenseRepositoryError.invalidItems }
    }
}

extension SpendCategory {
    /// How the history names a category: a built-in's key, or a custom category's own name.
    var activityLabel: String {
        switch self {
        case let .builtIn(category): category.rawValue
        case let .custom(category): category.name
        }
    }
}

struct CategorySpendSlice: Equatable, Sendable {
    var category: SpendCategory
    var amountMinor: Int

    init(category: SpendCategory, amountMinor: Int) {
        self.category = category
        self.amountMinor = amountMinor
    }

    init(category: ExpenseCategory, amountMinor: Int) {
        self.init(category: .builtIn(category), amountMinor: amountMinor)
    }
}

struct MonthSpendSummary: Sendable {
    var totalMine: Money
    /// The viewer's own share of expenses split with others; already part of `totalMine`.
    var sharedShare: Money
    /// What the viewer paid for others that they owe back; never part of `totalMine`.
    var frontedForOthers: Money
    var categoryBreakdown: [CategorySpendSlice]
    /// Expenses in another currency included at their day's rate.
    var convertedCount = 0
    /// Expenses in another currency left out because their rate isn't loaded yet.
    var unconvertedCount = 0

    static func zero(currency: String = "PLN") -> MonthSpendSummary {
        MonthSpendSummary(
            totalMine: Money(amountMinor: 0, currencyCode: currency),
            sharedShare: Money(amountMinor: 0, currencyCode: currency),
            frontedForOthers: Money(amountMinor: 0, currencyCode: currency),
            categoryBreakdown: []
        )
    }
}

/// What the viewer spent so far this month against the same days of the month before.
struct SpendComparison: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case up, down, same
    }

    var current: Money
    var previous: Money

    /// How much more (positive) or less (negative) than the month before.
    var difference: Money {
        Money(amountMinor: current.amountMinor - previous.amountMinor, currencyCode: current.currencyCode)
    }

    var direction: Direction {
        let change = difference.amountMinor
        return change > 0 ? .up : change < 0 ? .down : .same
    }

    /// The change as a share of the month before, e.g. 0.15 for 15% more and -0.4 for 40% less.
    /// Nil when nothing was spent by then last month, where any change would be infinite.
    var fractionChange: Double? {
        guard previous.amountMinor > 0 else { return nil }
        return Double(difference.amountMinor) / Double(previous.amountMinor)
    }
}
