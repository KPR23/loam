import Foundation

/// The link an iMessage bubble about an expense carries. It holds the expense's ID and nothing else:
/// no amount, name or title, so it says nothing to whoever sees it without being in the expense.
/// People without the app open it on Loam's site.
enum ExpenseMessageLink {
    private static let host = "kpr23.github.io"
    private static let path = "/loam/expense/"

    static func url(expenseId: UUID) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = [URLQueryItem(name: "id", value: expenseId.uuidString.lowercased())]
        return components.url!
    }

    /// The expense a bubble's link names, or nil for any other link.
    static func expenseId(from url: URL?) -> UUID? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == host, components.path == path,
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value else { return nil }
        return UUID(uuidString: id)
    }
}

/// What an expense bubble needs to know about the expense, as far as the signed-in person may read it.
struct SharedExpenseSummary: Equatable, Sendable, Identifiable {
    struct Share: Equatable, Sendable {
        var userId: UUID
        var amountMinor: Int
        var status: ExpenseShareStatus
    }

    var id: UUID
    var title: String?
    var merchant: String?
    var amountMinor: Int
    var currency: String
    /// "yyyy-MM-dd", as the database stores it.
    var spentAt: String
    var paidBy: UUID
    var createdBy: UUID
    var isRefunded: Bool
    var shares: [Share]

    /// What the bubble and the cards call the expense.
    var displayTitle: String? {
        [title, merchant]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    func share(for userId: UUID) -> Share? {
        shares.first { $0.userId == userId }
    }

    /// Whether `userId` can offer this expense to someone: they made or paid it, others have a share in
    /// it, and the merchant hasn't refunded it.
    func canBeSent(by userId: UUID) -> Bool {
        (createdBy == userId || paidBy == userId)
            && shares.contains { $0.userId != userId }
            && !isRefunded
    }

    /// What the card shows `userId` who opened the bubble.
    func cardState(for userId: UUID) -> ExpenseCardState {
        // Whoever made it holds a share of their own, but it's theirs to send, not to answer.
        if createdBy == userId { return .yours }
        guard let own = share(for: userId) else {
            return paidBy == userId ? .yours : .notForYou
        }
        if isRefunded { return .refunded }
        switch own.status {
        case .pending: return .awaitingAnswer
        case .accepted: return .accepted
        case .rejected: return .rejected
        }
    }
}

enum ExpenseCardState: Equatable, Sendable {
    /// The expense can't be read: it isn't theirs, or it is gone.
    case notForYou
    /// They made or paid it themselves.
    case yours
    case awaitingAnswer
    case accepted
    case rejected
    case refunded

    /// The state of an expense nobody could read, which looks the same as one that isn't theirs.
    static func state(of summary: SharedExpenseSummary?, for userId: UUID) -> ExpenseCardState {
        summary?.cardState(for: userId) ?? .notForYou
    }
}

/// What a bubble says about its expense.
enum ExpenseBubbleStatus: Equatable, Sendable {
    case requested
    case accepted
    case rejected

    init?(answer: ExpenseShareResponseAction) {
        switch answer {
        case .accept, .acceptWithTrust: self = .accepted
        case .reject: self = .rejected
        }
    }
}
