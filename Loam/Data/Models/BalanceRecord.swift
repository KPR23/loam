import Foundation

/// A signed pairwise balance. Positive means the other person owes the viewer.
struct PersonBalance: Identifiable, Codable, Hashable, Sendable {
    let personId: UUID
    private let serverName: String
    let amountMinor: Int
    let currencyCode: String

    enum CodingKeys: String, CodingKey {
        case personId, amountMinor, currencyCode
        case serverName = "displayName"
    }

    init(personId: UUID, displayName: String, amountMinor: Int, currencyCode: String) {
        self.personId = personId
        self.serverName = displayName
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
    }

    var displayName: String { ServerName.localized(serverName) }
    var id: String { "\(personId.uuidString)-\(currencyCode.uppercased())" }
    var money: Money { Money(amountMinor: abs(amountMinor), currencyCode: currencyCode) }
    var direction: String { amountMinor >= 0 ? String(localized: "Owes you") : String(localized: "You owe") }

    /// Whether these balances with one person go in both directions.
    static func areMutual(_ balances: [PersonBalance]) -> Bool {
        balances.contains { $0.amountMinor > 0 } && balances.contains { $0.amountMinor < 0 }
    }

    /// One person's balances added up in `currency` at the rate of `date`. Nil without a rate for one of
    /// them, or when they cancel out to nothing.
    static func total(
        of balances: [PersonBalance],
        in currency: String,
        rates: ExchangeRates,
        on date: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> PersonBalance? {
        let currency = currency.uppercased()
        let amounts = balances.compactMap {
            rates.convert($0.amountMinor, from: $0.currencyCode, to: currency, on: date, calendar: calendar)
        }
        let net = amounts.reduce(0, +)
        guard let person = balances.first, amounts.count == balances.count, net != 0 else { return nil }
        return PersonBalance(personId: person.personId, displayName: person.displayName, amountMinor: net, currencyCode: currency)
    }
}

/// One line of Balances: a balance as it stands, or one person's debts in both directions offset into
/// a single amount. Only for display: the debts stay in their own currencies until a repayment settles them.
struct NetBalance: Identifiable, Hashable, Sendable {
    let balance: PersonBalance
    /// The balances behind an offset amount; empty when the line is a balance as it stands.
    var parts: [PersonBalance] = []

    var id: String { balance.id }
    var isConverted: Bool { !parts.isEmpty }
}

/// What a payment that settles every balance with someone was based on. The server records it only
/// while those balances are still the same, so a debt can't be settled twice.
struct Settlement: Codable, Hashable, Sendable {
    /// Everything owed, in the currency of the payment. Positive means the other person owes the viewer.
    let netMinor: Int
    /// The open balances behind it, signed the same way.
    let balances: [Money]

    /// What a payment changes in each currency, the row that stands for it first. Positive rows are paid by
    /// the viewer, negative ones to them. Paying part of the debt lowers each balance by the same share;
    /// paying more is owed the other way. Empty when the payment is too small to change a balance, as the
    /// server then refuses it.
    func changes(paying paid: Money, isReceived: Bool) -> [Money] {
        guard netMinor != 0 else { return [] }
        let direction = isReceived ? -1 : 1
        let owed = abs(netMinor)
        let share = Double(max(owed - paid.amountMinor, 0)) / Double(owed)
        let left = direction * max(paid.amountMinor - owed, 0)
        let changes = Set(balances.map(\.currencyCode) + [paid.currencyCode]).map { currency in
            let before = balances.first { $0.currencyCode == currency }?.amountMinor ?? 0
            let after = Int((Double(before) * share).rounded()) + (currency == paid.currencyCode ? left : 0)
            return Money(amountMinor: after - before, currencyCode: currency)
        }
        .filter { $0.amountMinor != 0 }
        .sorted { $0.amountMinor * direction > $1.amountMinor * direction }
        guard let lead = changes.first, lead.amountMinor * direction > 0 else { return [] }
        return changes
    }
}

/// One way to repay someone: a currency to pay in, and what is owed in it.
struct RepaymentOption: Identifiable, Hashable, Sendable {
    /// What is owed, in the currency of the payment.
    let owed: PersonBalance
    /// The balances the payment counts toward.
    let parts: [PersonBalance]
    /// Every open balance with the person counts. Only then may a payment be larger than the debt, as
    /// the rest becomes a debt the other way.
    let settlesEverything: Bool

    var isConverted: Bool { parts != [owed] }
    var id: String { "\(owed.id)-\(isConverted)" }
    /// The other person owes the viewer, so the money comes in rather than goes out.
    var isReceiving: Bool { owed.amountMinor > 0 }

    /// The most that can be recorded. Rounding up is fine; much more than the debt is a typing mistake.
    /// The server has the same limit.
    var maximumMinor: Int {
        let debt = owed.money.amountMinor
        return settlesEverything ? debt + max(debt / 10, 100_00) : debt
    }

    /// What stays open after paying `amountMinor`, signed like a balance.
    func remainder(afterPaying amountMinor: Int) -> Int {
        owed.amountMinor + (isReceiving ? -amountMinor : amountMinor)
    }

    /// What the server needs to settle everything at once, or nil for a plain repayment in one currency.
    func settlement(paying amountMinor: Int) -> Settlement? {
        guard isConverted || amountMinor > owed.money.amountMinor else { return nil }
        return Settlement(
            netMinor: owed.amountMinor,
            balances: parts.map { Money(amountMinor: $0.amountMinor, currencyCode: $0.currencyCode) }
        )
    }

    /// A converted payment of a grosz or two can round to nothing in the currency of the debt.
    func isTooSmall(_ amountMinor: Int) -> Bool {
        guard amountMinor > 0, let settlement = settlement(paying: amountMinor) else { return false }
        return settlement.changes(paying: Money(amountMinor: amountMinor, currencyCode: owed.currencyCode), isReceived: isReceiving).isEmpty
    }

    /// The ways to repay one person, the best guess first. Debts in both directions settle together, in
    /// the default currency or one of their own. So do debts in one direction in several currencies, which
    /// can also be settled one by one. A single debt starts in its own currency, like the screen shows it.
    static func options(
        for balances: [PersonBalance],
        defaultCurrency: String,
        rates: ExchangeRates,
        on date: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> [RepaymentOption] {
        func total(in currency: String) -> RepaymentOption? {
            PersonBalance.total(of: balances, in: currency, rates: rates, on: date, calendar: calendar)
                .map { RepaymentOption(owed: $0, parts: balances, settlesEverything: true) }
        }
        let separate = balances.map { RepaymentOption(owed: $0, parts: [$0], settlesEverything: balances.count == 1) }
        if PersonBalance.areMutual(balances) {
            let own = balances.map { $0.currencyCode.uppercased() }.filter { $0 != defaultCurrency.uppercased() }
            let together = ([defaultCurrency] + own).compactMap(total(in:))
            return together.isEmpty ? separate : together
        }
        let isAlreadyListed = balances.count == 1 && balances[0].currencyCode.uppercased() == defaultCurrency.uppercased()
        let together = isAlreadyListed ? [] : [total(in: defaultCurrency)].compactMap { $0 }
        return balances.count > 1 ? together + separate : separate + together
    }
}

/// What someone owes the viewer for expenses the viewer paid that they haven't accepted yet.
/// Balances leave it out until they accept.
struct AwaitingBalance: Identifiable, Codable, Hashable, Sendable {
    let personId: UUID
    /// Optional so copies saved by an older version still load.
    private let serverName: String?
    let amountMinor: Int
    let currencyCode: String
    let expenseCount: Int

    enum CodingKeys: String, CodingKey {
        case personId, amountMinor, currencyCode, expenseCount
        case serverName = "displayName"
    }

    init(personId: UUID, displayName: String? = nil, amountMinor: Int, currencyCode: String, expenseCount: Int) {
        self.personId = personId
        self.serverName = displayName
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.expenseCount = expenseCount
    }

    var displayName: String { serverName.map(ServerName.localized) ?? SplitPartnerOption.displayName(for: personId) }
    var id: String { "\(personId.uuidString)-\(currencyCode.uppercased())" }
    var money: Money { Money(amountMinor: amountMinor, currencyCode: currencyCode) }
}

/// What someone without an account, added by the viewer, and another person owe each other.
/// It isn't the viewer's money, so totals leave it out.
struct ManagedBalance: Identifiable, Codable, Hashable, Sendable {
    let fromUserId: UUID
    private let fromServerName: String
    let toUserId: UUID
    private let toServerName: String
    let amountMinor: Int
    let currencyCode: String

    init(fromUserId: UUID, fromName: String, toUserId: UUID, toName: String, amountMinor: Int, currencyCode: String) {
        self.fromUserId = fromUserId
        self.fromServerName = fromName
        self.toUserId = toUserId
        self.toServerName = toName
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
    }

    var id: String { "\(fromUserId.uuidString)-\(toUserId.uuidString)-\(currencyCode.uppercased())" }
    var fromName: String { ServerName.localized(fromServerName) }
    var toName: String { ServerName.localized(toServerName) }
    var money: Money { Money(amountMinor: amountMinor, currencyCode: currencyCode) }
}

struct BalanceSnapshot: Codable, Hashable, Sendable {
    var balances: [PersonBalance]
    var awaiting: [AwaitingBalance] = []
    /// Optional so copies saved by an older version still load.
    var managed: [ManagedBalance]?

    static let empty = BalanceSnapshot(balances: [])

    /// Balances with each person's mutual debts offset into one line in `currency`, converted at the
    /// rate of `date`. Debts whose rate isn't loaded, or that cancel out to
    /// nothing while both are still open, stay separate.
    func netBalances(
        in currency: String,
        rates: ExchangeRates,
        on date: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> [NetBalance] {
        let byPerson = Dictionary(grouping: balances, by: \.personId)
        var offsetPeople: Set<UUID> = []
        return balances.compactMap { balance in
            guard !offsetPeople.contains(balance.personId) else { return nil }
            guard let parts = byPerson[balance.personId], PersonBalance.areMutual(parts),
                  let net = PersonBalance.total(of: parts, in: currency, rates: rates, on: date, calendar: calendar)
            else { return NetBalance(balance: balance) }
            offsetPeople.insert(balance.personId)
            return NetBalance(balance: net, parts: parts)
        }
    }

    var owedToYou: [Money] { totals(where: { $0.amountMinor > 0 }, sign: 1) }
    var youOwe: [Money] { totals(where: { $0.amountMinor < 0 }, sign: -1) }

    var awaitingTotals: [Money] {
        Dictionary(grouping: awaiting, by: { $0.currencyCode.uppercased() })
            .map { currency, rows in Money(amountMinor: rows.reduce(0) { $0 + $1.amountMinor }, currencyCode: currency) }
            .sorted { $0.currencyCode < $1.currencyCode }
    }

    func awaiting(from personId: UUID) -> [AwaitingBalance] {
        awaiting.filter { $0.personId == personId }.sorted { $0.currencyCode < $1.currencyCode }
    }

    /// Who still has to accept something, however many currencies or expenses that is.
    var awaitingPeople: Set<UUID> { Set(awaiting.map(\.personId)) }

    /// People without an open balance: the viewer's friends, then anyone else who still has to accept a share,
    /// such as a friend removed since. Together with `balances` this covers all of `awaitingPeople`.
    func peopleWithoutBalance(friends: [SplitPartnerOption]) -> [SplitPartnerOption] {
        let open = Set(balances.map(\.personId))
        let others = awaitingPeople.subtracting(friends.map(\.userId)).compactMap { id in
            awaiting.first { $0.personId == id }.map { SplitPartnerOption(userId: id, displayName: $0.displayName) }
        }
        .sorted { ($0.displayName, $0.userId.uuidString) < ($1.displayName, $1.userId.uuidString) }
        return (friends + others).filter { !open.contains($0.userId) }
    }

    private func totals(where include: (PersonBalance) -> Bool, sign: Int) -> [Money] {
        Dictionary(grouping: balances.filter(include), by: { $0.currencyCode.uppercased() })
            .map { currency, balances in
                Money(
                    amountMinor: balances.reduce(0) { $0 + sign * $1.amountMinor },
                    currencyCode: currency
                )
            }
            .sorted { $0.currencyCode < $1.currencyCode }
    }
}

struct RepaymentRecord: Identifiable, Codable, Hashable, Sendable {
    /// Every place that shows a repayment uses this symbol, filled or in a circle as the context needs.
    static let symbolName = "arrow.left.arrow.right"

    let id: UUID
    let fromUserId: UUID
    let toUserId: UUID
    let amountMinor: Int
    let currencyCode: String
    let note: String?
    let paidAt: Date
    let createdAt: Date
    let reversedAt: Date?
    /// Shared by the rows of one payment that settled several currencies.
    var settlementId: UUID?
    /// What was in fact paid, on the one row that stands for the settlement.
    var settlementPaid: Money?

    var isReversed: Bool { reversedAt != nil }
}

struct BalanceHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case purchase, repayment, reversal }

    let id: UUID
    let kind: Kind
    let title: String
    /// Signed by its effect on the viewer: positive when the other person ends up owing more.
    let amountMinor: Int
    let occurredAt: Date
    let status: ExpenseShareStatus?
    /// The payer's answer on their own share; the balance counts a purchase only once both are accepted.
    let payerStatus: ExpenseShareStatus?
    let currencyCode: String
    let categoryName: String?
    /// Present once the server knows about refunds; older rows decode as not refunded.
    let isRefunded: Bool

    var category: ExpenseCategory? { categoryName.flatMap(ExpenseCategory.init(rawValue:)) }

    /// The server falls back to the raw category when an expense has no title.
    var displayTitle: String {
        if kind == .purchase, let category, title == category.rawValue { return category.displayName }
        // The server titles a repayment without a note in English.
        if kind != .purchase, title == "Repayment" { return String(localized: "Repayment") }
        return title
    }

    /// Where a purchase stands for the balance, combining both answers the way the server does.
    /// Older servers send no payer answer; the participant's answer is all there is then.
    var purchaseStatus: ExpenseShareStatus {
        let answers = [status ?? .accepted, payerStatus ?? .accepted]
        if answers.contains(.rejected) { return .rejected }
        if answers.contains(.pending) { return .pending }
        return .accepted
    }

    /// Whether this row still moves the pairwise balance.
    var countsTowardBalance: Bool {
        switch kind {
        case .purchase: !isRefunded && purchaseStatus == .accepted
        case .repayment: true
        case .reversal: false
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, status
        case amountMinor = "amount_minor"
        case occurredAt = "occurred_at"
        case currencyCode = "currency"
        case categoryName = "category"
        case payerStatus = "payer_status"
        case isRefunded = "is_refunded"
    }

    init(id: UUID, kind: Kind, title: String, amountMinor: Int, occurredAt: Date, status: ExpenseShareStatus?, payerStatus: ExpenseShareStatus?, currencyCode: String, categoryName: String?, isRefunded: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.amountMinor = amountMinor
        self.occurredAt = occurredAt
        self.status = status
        self.payerStatus = payerStatus
        self.currencyCode = currencyCode
        self.categoryName = categoryName
        self.isRefunded = isRefunded
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = try values.decode(Kind.self, forKey: .kind)
        title = try values.decode(String.self, forKey: .title)
        amountMinor = try values.decode(Int.self, forKey: .amountMinor)
        occurredAt = try values.decode(Date.self, forKey: .occurredAt)
        status = try values.decodeIfPresent(ExpenseShareStatus.self, forKey: .status)
        payerStatus = try values.decodeIfPresent(ExpenseShareStatus.self, forKey: .payerStatus)
        currencyCode = try values.decode(String.self, forKey: .currencyCode)
        categoryName = try values.decodeIfPresent(String.self, forKey: .categoryName)
        isRefunded = try values.decodeIfPresent(Bool.self, forKey: .isRefunded) ?? false
    }
}
