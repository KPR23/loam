import Foundation

/// The link an iMessage bubble about a repayment carries: the repayment's ID and nothing else, so it
/// says nothing to whoever sees it without being part of it. People without the app open it on Loam's site.
enum RepaymentMessageLink {
    private static let host = "kpr23.github.io"
    private static let path = "/loam/repayment/"

    static func url(repaymentId: UUID) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = [URLQueryItem(name: "id", value: repaymentId.uuidString.lowercased())]
        return components.url!
    }

    /// The repayment a bubble's link names, or nil for any other link.
    static func repaymentId(from url: URL?) -> UUID? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == host, components.path == path,
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value else { return nil }
        return UUID(uuidString: id)
    }
}

/// Money someone paid back outside Loam, as far as the signed-in person may read it.
struct RepaymentSummary: Equatable, Sendable, Identifiable {
    var id: UUID
    var fromUser: UUID
    var toUser: UUID
    var amountMinor: Int
    var currency: String
    /// "yyyy-MM-dd", as the database stores it.
    var paidAt: String
    var isReversed: Bool

    /// What the card says to `userId` who opened the bubble.
    func cardState(for userId: UUID) -> RepaymentCardState {
        guard userId == fromUser || userId == toUser else { return .notForYou }
        if isReversed { return .reversed }
        return userId == fromUser ? .paidByYou : .paidToYou
    }

    /// The other side of the repayment, from `userId`'s view.
    func counterparty(of userId: UUID) -> UUID {
        userId == fromUser ? toUser : fromUser
    }
}

enum RepaymentCardState: Equatable, Sendable {
    /// It can't be read: it isn't theirs, or it is gone.
    case notForYou
    case paidByYou
    case paidToYou
    /// The payer took it back.
    case reversed

    static func state(of summary: RepaymentSummary?, for userId: UUID) -> RepaymentCardState {
        summary?.cardState(for: userId) ?? .notForYou
    }
}

/// The `create_repayment` arguments, shared by the app and the iMessage extension.
struct CreateRepaymentParams: Encodable, Sendable {
    let toUserId: UUID
    let amountMinor: Int
    let currency: String
    let note: String?
    let paidAt: String
    let operationId: UUID

    enum CodingKeys: String, CodingKey {
        case toUserId = "p_to_user_id"
        case amountMinor = "p_amount_minor"
        case currency = "p_currency"
        case note = "p_note"
        case paidAt = "p_paid_at"
        case operationId = "p_operation_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(toUserId, forKey: .toUserId)
        try container.encode(amountMinor, forKey: .amountMinor)
        try container.encode(currency, forKey: .currency)
        if let note {
            try container.encode(note, forKey: .note)
        } else {
            // PostgREST resolves RPC overloads from the JSON key set. Omitting
            // this optional key makes it search for a four-argument function.
            try container.encodeNil(forKey: .note)
        }
        try container.encode(paidAt, forKey: .paidAt)
        try container.encode(operationId, forKey: .operationId)
    }
}
