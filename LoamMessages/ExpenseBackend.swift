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

    private static let columns = "id, title, merchant, amount_minor, currency, spent_at, paid_by, created_by, refunded_at, expense_share(user_id, amount_minor, status)"

    /// The latest expenses `userId` can offer to someone, newest first.
    func sendableExpenses(for userId: UUID) async throws -> [SharedExpenseSummary] {
        // The limit applies after these filters, so a run of personal expenses never pushes an older
        // split out of the list. The inner join keeps only expenses that someone else holds a share of.
        let rows: [Row] = try await client
            .from("expense")
            .select("id, title, merchant, amount_minor, currency, spent_at, paid_by, created_by, refunded_at, expense_share!inner(user_id, amount_minor, status)")
            .or("created_by.eq.\(userId.uuidString.lowercased()),paid_by.eq.\(userId.uuidString.lowercased())")
            .neq("expense_share.user_id", value: userId)
            .is("refunded_at", value: nil)
            .order("spent_at", ascending: false)
            .order("created_at", ascending: false)
            .limit(40)
            .execute()
            .value
        return rows.map(\.summary).filter { $0.canBeSent(by: userId) }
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

    /// The same call the app makes: the database changes only the signed-in person's own pending share.
    func respond(to expenseId: UUID, action: ExpenseShareResponseAction) async throws {
        struct Params: Encodable {
            let expenseId: UUID
            let action: String
            enum CodingKeys: String, CodingKey {
                case expenseId = "p_expense_id"
                case action = "p_action"
            }
        }
        _ = try await client
            .rpc("respond_to_expense_share", params: Params(expenseId: expenseId, action: action.rawValue))
            .execute()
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
        let amountMinor: Int
        let currency: String
        let spentAt: String
        let paidBy: UUID
        let createdBy: UUID
        let refundedAt: String?
        let expenseShare: [ShareRow]?

        enum CodingKeys: String, CodingKey {
            case id, title, merchant, currency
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
                }
            )
        }
    }
}
