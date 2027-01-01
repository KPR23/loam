import Foundation
import Supabase

actor SupabaseBalanceRepository: BalanceRepository {
    private let client: SupabaseClient
    private let signedInUser: @Sendable () -> UUID?

    init(client: SupabaseClient, signedInUser: (@Sendable () -> UUID?)? = nil) {
        self.client = client
        self.signedInUser = signedInUser ?? { client.auth.currentUser?.id }
    }

    /// The server answers for whoever is signed in, so an answer may only be used as `userId`'s while
    /// that is them: someone else can sign in while a request runs.
    private func checkSignedIn(as userId: UUID) throws {
        guard signedInUser() == userId else { throw CancellationError() }
    }

    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot {
        try checkSignedIn(as: userId)
        struct Row: Decodable { let personId: UUID; let displayName: String; let amountMinor: Int; let currency: String
            enum CodingKeys: String, CodingKey { case personId = "person_id", displayName = "display_name", amountMinor = "amount_minor", currency } }
        async let awaiting = fetchAwaiting()
        async let managed = fetchManaged()
        let rows: [Row] = try await client.rpc("balance_snapshot").execute().value
        let snapshot = BalanceSnapshot(
            balances: rows.map { PersonBalance(personId: $0.personId, displayName: $0.displayName, amountMinor: $0.amountMinor, currencyCode: $0.currency) },
            awaiting: await awaiting,
            managed: await managed
        )
        try checkSignedIn(as: userId)
        return snapshot
    }

    /// Optional extra: balances still load when it fails.
    private func fetchManaged() async -> [ManagedBalance]? {
        struct Row: Decodable { let fromUser: UUID; let fromName: String; let toUser: UUID; let toName: String; let amountMinor: Int; let currency: String
            enum CodingKeys: String, CodingKey { case fromUser = "from_user", fromName = "from_name", toUser = "to_user", toName = "to_name", amountMinor = "amount_minor", currency } }
        guard let rows: [Row] = try? await client.rpc("managed_balances").execute().value else { return nil }
        return rows
            .map { ManagedBalance(fromUserId: $0.fromUser, fromName: $0.fromName, toUserId: $0.toUser, toName: $0.toName, amountMinor: $0.amountMinor, currencyCode: $0.currency) }
            .sorted { ($0.fromName, $0.toName, $0.currencyCode) < ($1.fromName, $1.toName, $1.currencyCode) }
    }

    /// Optional extra: balances still load when it fails.
    private func fetchAwaiting() async -> [AwaitingBalance] {
        struct Row: Decodable { let personId: UUID; let displayName: String; let amountMinor: Int; let currency: String; let expenseCount: Int
            enum CodingKeys: String, CodingKey { case personId = "person_id", displayName = "display_name", amountMinor = "amount_minor", currency, expenseCount = "expense_count" } }
        guard let rows: [Row] = try? await client.rpc("awaiting_acceptance_snapshot").execute().value else { return [] }
        return rows.map { AwaitingBalance(personId: $0.personId, displayName: $0.displayName, amountMinor: $0.amountMinor, currencyCode: $0.currency, expenseCount: $0.expenseCount) }
    }

    func fetchHistory(for userId: UUID, personId: UUID) async throws -> [BalanceHistoryEntry] {
        try checkSignedIn(as: userId)
        struct Params: Encodable { let pPersonId: UUID; enum CodingKeys: String, CodingKey { case pPersonId = "p_person_id" } }
        let history: [BalanceHistoryEntry] = try await client.rpc("balance_history", params: Params(pPersonId: personId)).execute().value
        try checkSignedIn(as: userId)
        return history
    }

    func record(_ repayment: PendingRepayment, userId _: UUID) async throws {
        if let settlement = repayment.settlement {
            try await client.rpc("settle_balance", params: SettleBalanceParams(repayment, settlement: settlement)).execute()
        } else if repayment.isReceived {
            try await client.rpc("create_received_repayment", params: CreateReceivedRepaymentParams(
                fromUserId: repayment.personId, amountMinor: repayment.amountMinor, currency: repayment.currencyCode.uppercased(),
                note: repayment.note, paidAt: CalendarDateCodec.string(from: repayment.paidAt), operationId: repayment.operationId
            )).execute()
        } else {
            try await client.rpc("create_repayment", params: CreateRepaymentParams(
                toUserId: repayment.personId, amountMinor: repayment.amountMinor, currency: repayment.currencyCode.uppercased(),
                note: repayment.note, paidAt: CalendarDateCodec.string(from: repayment.paidAt), operationId: repayment.operationId
            )).execute()
        }
    }
}

struct SettleBalanceParams: Encodable, Sendable {
    struct Balance: Encodable, Sendable {
        let currency: String
        let amountMinor: Int
        enum CodingKeys: String, CodingKey { case currency, amountMinor = "amount_minor" }
    }

    let personId: UUID
    let isReceived: Bool
    let amountMinor: Int
    let currency: String
    let netMinor: Int
    let balances: [Balance]
    @ExplicitNull var note: String?
    let paidAt: String
    let operationId: UUID

    init(_ repayment: PendingRepayment, settlement: Settlement) {
        personId = repayment.personId
        isReceived = repayment.isReceived
        amountMinor = repayment.amountMinor
        currency = repayment.currencyCode.uppercased()
        netMinor = settlement.netMinor
        balances = settlement.balances.map { Balance(currency: $0.currencyCode, amountMinor: $0.amountMinor) }
        note = repayment.note
        paidAt = CalendarDateCodec.string(from: repayment.paidAt)
        operationId = repayment.operationId
    }

    enum CodingKeys: String, CodingKey {
        case personId = "p_person_id"
        case isReceived = "p_is_received"
        case amountMinor = "p_amount_minor"
        case currency = "p_currency"
        case netMinor = "p_net_minor"
        case balances = "p_balances"
        case note = "p_note"
        case paidAt = "p_paid_at"
        case operationId = "p_operation_id"
    }
}

/// Same shape as `CreateRepaymentParams`, with the payer named instead of the recipient.
struct CreateReceivedRepaymentParams: Encodable, Sendable {
    let fromUserId: UUID
    let amountMinor: Int
    let currency: String
    @ExplicitNull var note: String?
    let paidAt: String
    let operationId: UUID

    enum CodingKeys: String, CodingKey {
        case fromUserId = "p_from_user_id"
        case amountMinor = "p_amount_minor"
        case currency = "p_currency"
        case note = "p_note"
        case paidAt = "p_paid_at"
        case operationId = "p_operation_id"
    }
}
