import Foundation
import Supabase

actor SupabaseBalanceRepository: BalanceRepository {
    private let client: SupabaseClient
    init(client: SupabaseClient) { self.client = client }

    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot {
        _ = userId // The RPC always uses auth.uid().
        struct Row: Decodable { let personId: UUID; let displayName: String; let amountMinor: Int; let currency: String
            enum CodingKeys: String, CodingKey { case personId = "person_id", displayName = "display_name", amountMinor = "amount_minor", currency } }
        async let awaiting = fetchAwaiting()
        async let managed = fetchManaged()
        let rows: [Row] = try await client.rpc("balance_snapshot").execute().value
        return BalanceSnapshot(
            balances: rows.map { PersonBalance(personId: $0.personId, displayName: $0.displayName, amountMinor: $0.amountMinor, currencyCode: $0.currency) },
            awaiting: await awaiting,
            managed: await managed
        )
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
        struct Row: Decodable { let personId: UUID; let amountMinor: Int; let currency: String; let expenseCount: Int
            enum CodingKeys: String, CodingKey { case personId = "person_id", amountMinor = "amount_minor", currency, expenseCount = "expense_count" } }
        guard let rows: [Row] = try? await client.rpc("awaiting_acceptance_snapshot").execute().value else { return [] }
        return rows.map { AwaitingBalance(personId: $0.personId, amountMinor: $0.amountMinor, currencyCode: $0.currency, expenseCount: $0.expenseCount) }
    }

    func fetchHistory(for userId: UUID, personId: UUID) async throws -> [BalanceHistoryEntry] {
        _ = userId
        struct Params: Encodable { let pPersonId: UUID; enum CodingKeys: String, CodingKey { case pPersonId = "p_person_id" } }
        return try await client.rpc("balance_history", params: Params(pPersonId: personId)).execute().value
    }

    func createRepayment(from userId: UUID, to personId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws {
        _ = userId
        let params = CreateRepaymentParams(
            toUserId: personId,
            amountMinor: amountMinor,
            currency: currencyCode.uppercased(),
            note: note,
            paidAt: CalendarDateCodec.string(from: paidAt),
            operationId: operationId
        )
        _ = try await client.rpc("create_repayment", params: params).execute()
    }

    func createReceivedRepayment(from personId: UUID, to userId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws {
        _ = userId
        let params = CreateReceivedRepaymentParams(
            fromUserId: personId,
            amountMinor: amountMinor,
            currency: currencyCode.uppercased(),
            note: note,
            paidAt: CalendarDateCodec.string(from: paidAt),
            operationId: operationId
        )
        _ = try await client.rpc("create_received_repayment", params: params).execute()
    }

    func settle(_ repayment: PendingRepayment, settlement: Settlement, userId: UUID) async throws {
        _ = userId
        _ = try await client.rpc("settle_balance", params: SettleBalanceParams(repayment, settlement: settlement)).execute()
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
    let note: String?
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

    /// Writes a missing note as null: the server finds the function by its full list of arguments.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(personId, forKey: .personId)
        try container.encode(isReceived, forKey: .isReceived)
        try container.encode(amountMinor, forKey: .amountMinor)
        try container.encode(currency, forKey: .currency)
        try container.encode(netMinor, forKey: .netMinor)
        try container.encode(balances, forKey: .balances)
        try container.encode(note, forKey: .note)
        try container.encode(paidAt, forKey: .paidAt)
        try container.encode(operationId, forKey: .operationId)
    }
}

/// Same shape as `CreateRepaymentParams`, with the payer named instead of the recipient.
struct CreateReceivedRepaymentParams: Encodable, Sendable {
    let fromUserId: UUID
    let amountMinor: Int
    let currency: String
    let note: String?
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

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fromUserId, forKey: .fromUserId)
        try container.encode(amountMinor, forKey: .amountMinor)
        try container.encode(currency, forKey: .currency)
        try container.encode(note, forKey: .note)
        try container.encode(paidAt, forKey: .paidAt)
        try container.encode(operationId, forKey: .operationId)
    }
}
