import CryptoKit
import Foundation

struct MessageFriend: Decodable, Identifiable, Hashable {
    let id: UUID
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "user_id"
        case name = "display_name"
    }
}

/// A suggestion, never an identity check. A group has no single person to remember.
struct ConversationFriend {
    private let key: String

    init?(owner: UUID, participants: [UUID]) {
        guard participants.count == 1, let participant = participants.first else { return nil }
        key = "loam.chat.\(owner).\(participant)"
    }

    func suggestion(in friends: [MessageFriend], defaults: UserDefaults = .standard) -> UUID? {
        guard let value = defaults.string(forKey: key) else { return nil }
        return friends.first { $0.id.uuidString == value }?.id
    }

    func remember(_ id: UUID?, defaults: UserDefaults = .standard) {
        defaults.set(id?.uuidString, forKey: key)
    }
}

/// Keep only a retry ID in the extension. Amounts, titles and names stay behind account access.
struct PendingMessageSplit {
    private let key: String

    init(owner: UUID, participants: [UUID]) {
        let chat = participants.map(\.uuidString).sorted().joined(separator: ".")
        key = "loam.pendingSplit.\(owner).\(chat)"
    }

    func id(defaults: UserDefaults = .standard) -> UUID? {
        defaults.string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    func begin(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.set(id.uuidString, forKey: key)
    }

    func finish(_ completed: UUID, defaults: UserDefaults = .standard) {
        if id(defaults: defaults) == completed { defaults.removeObject(forKey: key) }
    }
}

/// The create-only subset of save_expense. The server decides each friend's consent.
struct MessageSplit: Encodable, Equatable {
    struct Share: Encodable, Equatable {
        let userId: UUID
        let amountMinor: Int

        enum CodingKeys: String, CodingKey {
            case userId = "user_id"
            case amountMinor = "amount_minor"
        }
    }

    let id: UUID
    let paidBy: UUID
    let amountMinor: Int
    let currency: String
    let spentAt: String
    let title: String?
    let category: ExpenseCategory
    let shares: [Share]

    enum CodingKeys: String, CodingKey {
        case id, currency, title, category, shares
        case paidBy = "paid_by"
        case amountMinor = "amount_minor"
        case spentAt = "spent_at"
    }

    static let maxFriends = 8

    init?(id: UUID, owner: UUID, friends: Set<UUID>, money: Money, title: String, category: ExpenseCategory, date: Date) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...Self.maxFriends).contains(friends.count), !friends.contains(owner),
              money.amountMinor > friends.count, money.amountMinor <= Int32.max,
              AppPreferences.supportedCurrencies.contains(money.currencyCode),
              trimmed.unicodeScalars.count <= 200 else { return nil }
        self.id = id
        paidBy = owner
        amountMinor = money.amountMinor
        currency = money.currencyCode
        spentAt = CalendarDateCodec.string(from: date)
        self.title = trimmed.isEmpty ? nil : trimmed
        self.category = category
        shares = SplitCalculator.equal(totalMinor: money.amountMinor, participants: [owner] + friends, paidByUserId: owner)
            .map { Share(userId: $0.userId, amountMinor: $0.amountMinor) }
            .sorted { $0.userId.uuidString < $1.userId.uuidString }
    }

    enum SaveResult: Equatable {
        case confirmed
        case alreadySaved(SharedExpenseSummary)
    }

    /// The first write may have succeeded before the draft was edited. Only an exact retry can
    /// prepare a message automatically. Otherwise let the creator review the saved version first.
    func saveResult(for expense: SharedExpenseSummary) -> SaveResult? {
        guard expense.id == id, expense.createdBy == paidBy, !expense.isRefunded else { return nil }
        guard expense.paidBy == paidBy, expense.amountMinor == amountMinor, expense.currency == currency,
              expense.spentAt == spentAt, expense.title == title, expense.category == category,
              expense.shares.count == shares.count,
              shares.allSatisfy({ expense.share(for: $0.userId)?.amountMinor == $0.amountMinor })
        else { return .alreadySaved(expense) }
        return .confirmed
    }
}

struct MessageBalance: Decodable, Identifiable, Equatable {
    let personId: UUID
    let name: String
    let currency: String
    /// Positive when the other person owes the signed-in user.
    let amountMinor: Int

    var id: String { "\(personId)-\(currency)" }
    var money: Money { Money(amountMinor: abs(amountMinor), currencyCode: currency) }

    enum CodingKeys: String, CodingKey {
        case personId = "person_id"
        case name = "display_name"
        case currency
        case amountMinor = "amount_minor"
    }
}

/// The link carries no account ID, amount or currency. Its only use is to pick a row
/// the signed-in account can already read from balance_snapshot.
struct PaymentReminder {
    private let nonce: UUID
    private let tag: String

    init?(owner: UUID, balance: MessageBalance) {
        guard balance.amountMinor > 0, owner != balance.personId else { return nil }
        nonce = UUID()
        tag = Self.tag(nonce: nonce, creditor: owner, debtor: balance.personId, currency: balance.currency)
    }

    private static func tag(nonce: UUID, creditor: UUID, debtor: UUID, currency: String) -> String {
        let value = "\(nonce)/\(creditor)/\(debtor)/\(currency)"
        return Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    func matches(owner: UUID, balance: MessageBalance) -> Bool {
        guard balance.amountMinor != 0 else { return false }
        let owed = balance.amountMinor > 0
        return tag == Self.tag(nonce: nonce, creditor: owed ? owner : balance.personId,
                               debtor: owed ? balance.personId : owner, currency: balance.currency)
    }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "kpr23.github.io"
        parts.path = "/loam/repayment/"
        parts.queryItems = [URLQueryItem(name: "reminder", value: nonce.uuidString), URLQueryItem(name: "match", value: tag)]
        return parts.url! // swiftlint:disable:this force_unwrapping - Fixed parts always make a URL.
    }

    init?(url: URL?) {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "kpr23.github.io", parts.path == "/loam/repayment/",
              let items = parts.queryItems, items.count == 2,
              let value = items.first(where: { $0.name == "reminder" })?.value, let nonce = UUID(uuidString: value),
              let tag = items.first(where: { $0.name == "match" })?.value, tag.count == 44 else { return nil }
        self.nonce = nonce
        self.tag = tag
    }
}
