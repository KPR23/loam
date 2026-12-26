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
}

/// What someone owes the viewer for expenses the viewer paid that they haven't accepted yet.
/// Balances leave it out until they accept.
struct AwaitingBalance: Identifiable, Codable, Hashable, Sendable {
    let personId: UUID
    let amountMinor: Int
    let currencyCode: String
    let expenseCount: Int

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

    var isReversed: Bool { reversedAt != nil }

    enum CodingKeys: String, CodingKey {
        case id, fromUserId, toUserId, amountMinor, currencyCode, note, paidAt, createdAt, reversedAt
    }

    init(id: UUID, fromUserId: UUID, toUserId: UUID, amountMinor: Int, currencyCode: String = "PLN", note: String?, paidAt: Date, createdAt: Date, reversedAt: Date?) {
        self.id = id
        self.fromUserId = fromUserId
        self.toUserId = toUserId
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.note = note
        self.paidAt = paidAt
        self.createdAt = createdAt
        self.reversedAt = reversedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        fromUserId = try values.decode(UUID.self, forKey: .fromUserId)
        toUserId = try values.decode(UUID.self, forKey: .toUserId)
        amountMinor = try values.decode(Int.self, forKey: .amountMinor)
        currencyCode = try values.decodeIfPresent(String.self, forKey: .currencyCode) ?? "PLN"
        note = try values.decodeIfPresent(String.self, forKey: .note)
        paidAt = try values.decode(Date.self, forKey: .paidAt)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        reversedAt = try values.decodeIfPresent(Date.self, forKey: .reversedAt)
    }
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
    /// Older servers omit these. A row without a currency shows its amount without one rather than a guess.
    let currencyCode: String?
    let categoryName: String?
    /// Present once the server knows about refunds; older rows decode as not refunded.
    let isRefunded: Bool

    var category: ExpenseCategory? { categoryName.flatMap(ExpenseCategory.init(rawValue:)) }

    /// The server falls back to the raw category when an expense has no title.
    var displayTitle: String {
        if kind == .purchase, let category, title == category.rawValue { return category.displayName }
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

    init(id: UUID, kind: Kind, title: String, amountMinor: Int, occurredAt: Date, status: ExpenseShareStatus?, payerStatus: ExpenseShareStatus?, currencyCode: String?, categoryName: String?, isRefunded: Bool = false) {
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
        currencyCode = try values.decodeIfPresent(String.self, forKey: .currencyCode)
        categoryName = try values.decodeIfPresent(String.self, forKey: .categoryName)
        isRefunded = try values.decodeIfPresent(Bool.self, forKey: .isRefunded) ?? false
    }
}
