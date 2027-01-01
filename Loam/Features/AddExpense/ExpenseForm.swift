import Foundation

/// What is filled in while adding or editing an expense, before it is saved.
struct ExpenseForm {
    /// What the server counts receipt scans by.
    private(set) var scanId = UUID()
    var amountText = ""
    var category: SpendCategory = .builtIn(.groceries)
    var title = ""
    var merchant = ""
    var note = ""
    var location: ExpenseLocation?
    var spentAt: Date {
        didSet {
            if let endDate = repeatSchedule.endDate, endDate < spentAt { repeatSchedule.endDate = spentAt }
        }
    }
    var repeatSchedule = RepeatSchedule()
    /// Who is in the expense, who paid, its items and who has what.
    var split = ItemSplitDraft()
    /// Items are part of a split, so an expense that is only mine lists them only when it was saved with some,
    /// or when they have to be fixed before saving. Once listed they stay, so fixing one doesn't hide them.
    var showsSoloItems = false
    private(set) var hasScannedReceipt = false
    /// Who read the receipt, in Dev and RC builds.
    private(set) var scanNote: String?

    /// Nil until picked, so a new expense follows the default currency.
    private var pickedCurrency: String?
    /// The date a new expense opened with: a scan may replace it only while it is still this one.
    private let openedDate: Date?

    var currencyCode: String {
        get { pickedCurrency ?? AppPreferences.defaultCurrencyCode }
        set { pickedCurrency = newValue }
    }

    var money: Money? { Money(majorString: amountText, currencyCode: currencyCode) }
    var amountMinor: Int { money?.amountMinor ?? 0 }

    /// A new expense, already split with `partner` if there is one.
    @MainActor
    init(partner: SplitPartnerOption? = nil, now: Date = Date()) {
        spentAt = now
        openedDate = now
        if let partner { split.partnerIds = [partner.userId] }
        // New expenses start on a category the member can see; only edits keep a removed one.
        let options = CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
        if !options.contains(category), let first = options.first { category = first }
    }

    init(editing expense: ExpenseRecord) {
        scanId = expense.id
        amountText = MoneyFormatter.editableAmount(from: expense.money)
        pickedCurrency = expense.currency
        category = expense.spendCategory
        title = expense.title ?? ""
        merchant = expense.merchant ?? ""
        note = expense.note ?? ""
        location = expense.location
        spentAt = expense.spentAt
        openedDate = nil
        split = ItemSplitDraft(expense: expense, myUserId: expense.createdBy)
        showsSoloItems = !expense.items.isEmpty
    }

    /// Fills in what a scanned receipt says. Returns how many of its items didn't fit.
    mutating func fill(from receipt: ParsedReceipt) -> Int {
        // App Store builds carry no stamp and never say who read a receipt.
        if BuildStamp.current != nil { scanNote = receipt.readBy }
        hasScannedReceipt = true
        let typed = amountMinor
        let kept = split.items.reduce(0) { $0 + $1.amountMinor }
        let omitted = split.addScannedItems(receipt)
        let items = split.items.reduce(0) { $0 + $1.amountMinor }
        // What the member typed stays. Otherwise the amount is the receipt's total, on top of items
        // already there. It is never less than the items, even when the total was misread: the
        // form couldn't be saved.
        let total = max(typed > 0 ? typed : receipt.totalMinor.map { $0 + kept } ?? 0, items)
        if total > 0 {
            amountText = MoneyFormatter.editableAmount(from: Money(amountMinor: total, currencyCode: currencyCode))
        }
        if ExpenseName.trimmed(merchant) == nil, let name = receipt.merchant { merchant = name }
        if spentAt == openedDate, let date = receipt.spendDate(calendar: AppPreferences.calendar) { spentAt = date }
        return omitted
    }

    func draft(money: Money, userId: UUID) -> ExpenseDraft {
        ExpenseDraft(
            amountMinor: money.amountMinor, currency: money.currencyCode, category: category,
            title: title, merchant: merchant, note: note, location: location, spentAt: spentAt,
            split: split.expenseSplit(totalMinor: money.amountMinor, myUserId: userId),
            items: split.savedItems(myUserId: userId)
        )
    }

    /// The rule a new expense repeats by, if it does.
    func recurringRule(money: Money, userId: UUID) -> RecurringRuleRecord? {
        guard repeatSchedule.isRepeating else { return nil }
        return RecurringRuleRecord(
            ownerUserId: userId,
            amountMinor: money.amountMinor,
            currency: money.currencyCode,
            category: category.builtInCategory,
            customCategory: category.customCategory,
            title: ExpenseName.trimmed(title),
            merchant: ExpenseName.trimmed(merchant),
            note: ExpenseName.trimmed(note),
            location: location,
            intervalUnit: repeatSchedule.unit,
            intervalCount: max(1, repeatSchedule.count),
            startDate: spentAt,
            endDate: repeatSchedule.endDate
        )
    }

    var repeatNote: String {
        let schedule = (repeatSchedule.description ?? "").lowercased()
        var text = String(localized: "Creates a recurring expense like a subscription. Repeats \(schedule), starting from the date above.")
        if let endDate = repeatSchedule.endDate {
            let end = endDate.formattedInAppTimeZone(.init(date: .abbreviated, time: .omitted))
            text += " " + String(localized: "Ends on \(end).")
        }
        return text
    }
}
