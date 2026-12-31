import Foundation
import Supabase

/// The few things the extension asks of the backend. Row access policies decide what it may read:
/// an expense is visible only to whoever made it or holds a share of it.
struct ExpenseBackend {
    private let client: SupabaseClient

    /// nil when the app has no backend configured.
    init?(account: SignedInAccount) {
        guard SupabaseConfig.isConfigured, let url = URL(string: SupabaseConfig.url) else { return nil }
        let token = account.accessToken
        // The client sends the app's access token as it is and has no session of its own, so it can
        // never refresh the token or write to the shared keychain.
        client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: SupabaseConfig.anonKey,
            options: SupabaseClientOptions(auth: .init(
                storage: SharedAuthStorage.forExtension(),
                storageKey: SupabaseConfig.sessionStorageKey,
                autoRefreshToken: false,
                accessToken: { token }
            ))
        )
    }

    private static let columns = "id, version, title, merchant, category, amount_minor, currency, spent_at, paid_by, created_by, refunded_at, expense_share(user_id, amount_minor, status)"

    private func placeholderIDs() async throws -> Set<UUID> {
        struct Placeholder: Decodable {
            let userId: UUID
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }
        let managed: [Placeholder] = try await client.rpc("list_placeholder_friends").execute().value
        return Set(managed.map(\.userId))
    }

    func friends() async throws -> [MessageFriend] {
        async let people: [MessageFriend] = client.rpc("list_connections").execute().value
        let excluded = try await placeholderIDs()
        return try await people.filter { !excluded.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func create(_ split: MessageSplit) async throws -> MessageSplit.SaveResult {
        struct Params: Encodable {
            let expense: MessageSplit
            enum CodingKeys: String, CodingKey { case expense = "p_expense" }
        }
        do {
            let id: UUID = try await client.rpc("save_expense", params: Params(expense: split)).execute().value
            guard id == split.id else { throw URLError(.badServerResponse) }
            return .confirmed
        } catch {
            guard let saved = try? await expense(id: split.id),
                  let result = split.saveResult(for: saved) else { throw error }
            return result
        }
    }

    /// The expense, or nil when it doesn't exist or the signed-in person has no part in it.
    func expense(id: UUID) async throws -> SharedExpenseSummary? {
        let rows: [Row] = try await client
            .from("expense")
            .select(Self.columns)
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first?.summary
    }

    /// The name another member goes by, as far as the profile policy lets this account see it.
    func displayName(of userId: UUID) async -> String? {
        struct ProfileRow: Decodable {
            let displayName: String?
            enum CodingKeys: String, CodingKey { case displayName = "display_name" }
        }
        let rows: [ProfileRow]? = try? await client
            .from("profile")
            .select("display_name")
            .eq("id", value: userId)
            .limit(1)
            .execute()
            .value
        let name = rows?.first?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// A friend of the creator may not be a direct connection of the recipient.
    func payerName(for expense: SharedExpenseSummary, owner: UUID) async throws -> String? {
        if expense.paidBy == owner { return String(localized: "You") }
        if let name = await displayName(of: expense.paidBy) { return name }
        guard expense.cardState(for: owner) == .awaitingAnswer else { return nil }
        let people: [MessageFriend] = try await client.rpc("list_shared_people").execute().value
        guard let payer = people.first(where: { $0.id == expense.paidBy }),
              !payer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        return payer.name
    }

    /// The server locks the expense and answers only the pending share the person reviewed.
    func respond(to expense: SharedExpenseSummary, action: ExpenseShareResponseAction) async throws {
        struct Params: Encodable {
            let expenseId: UUID
            let action: String
            let version: Int
            enum CodingKeys: String, CodingKey {
                case expenseId = "p_expense_id"
                case action = "p_action"
                case version = "p_expected_version"
            }
        }
        _ = try await client
            .rpc("respond_to_expense_share_at_version", params: Params(
                expenseId: expense.id, action: action.rawValue, version: expense.version
            ))
            .execute()
    }

    func receivables() async throws -> [MessageBalance] {
        async let rows = balances()
        let excluded = try await placeholderIDs()
        return try await rows.filter { $0.amountMinor > 0 && !excluded.contains($0.personId) }
    }

    func balances() async throws -> [MessageBalance] {
        try await client.rpc("balance_snapshot").execute().value
    }

    /// The repayment, or nil when it doesn't exist or the signed-in person is neither side of it.
    func repayment(id: UUID) async throws -> RepaymentSummary? {
        struct RepaymentRow: Decodable {
            let id: UUID
            let fromUser: UUID
            let toUser: UUID
            let amountMinor: Int
            let currency: String
            let paidAt: String
            let reversedAt: String?
            enum CodingKeys: String, CodingKey {
                case id, currency
                case fromUser = "from_user"
                case toUser = "to_user"
                case amountMinor = "amount_minor"
                case paidAt = "paid_at"
                case reversedAt = "reversed_at"
            }
        }
        let rows: [RepaymentRow] = try await client
            .from("repayment")
            .select("id, from_user, to_user, amount_minor, currency, paid_at, reversed_at")
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first.map {
            RepaymentSummary(
                id: $0.id, fromUser: $0.fromUser, toUser: $0.toUser, amountMinor: $0.amountMinor,
                currency: $0.currency, paidAt: $0.paidAt, isReversed: $0.reversedAt != nil
            )
        }
    }

    private struct Row: Decodable {
        struct ShareRow: Decodable {
            let userId: UUID
            let amountMinor: Int
            let status: ExpenseShareStatus?
            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case amountMinor = "amount_minor"
                case status
            }
        }

        let id: UUID
        let title: String?
        let merchant: String?
        let category: ExpenseCategory
        let version: Int
        let amountMinor: Int
        let currency: String
        let spentAt: String
        let paidBy: UUID
        let createdBy: UUID
        let refundedAt: String?
        let expenseShare: [ShareRow]?

        enum CodingKeys: String, CodingKey {
            case id, title, merchant, currency, category, version
            case amountMinor = "amount_minor"
            case spentAt = "spent_at"
            case paidBy = "paid_by"
            case createdBy = "created_by"
            case refundedAt = "refunded_at"
            case expenseShare = "expense_share"
        }

        var summary: SharedExpenseSummary {
            SharedExpenseSummary(
                id: id, title: title, merchant: merchant, amountMinor: amountMinor, currency: currency,
                spentAt: spentAt, paidBy: paidBy, createdBy: createdBy, isRefunded: refundedAt != nil,
                shares: (expenseShare ?? []).map {
                    .init(userId: $0.userId, amountMinor: $0.amountMinor, status: $0.status ?? .accepted)
                }, category: category, version: version
            )
        }
    }
}
