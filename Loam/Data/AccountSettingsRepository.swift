import Foundation
import Supabase

/// Settings the server keeps for the signed-in account.
struct AccountSettingsRepository: Sendable {
    let client: SupabaseClient

    /// Nil in builds without a backend.
    static var current: AccountSettingsRepository? {
        SupabaseClientProvider.shared.map(AccountSettingsRepository.init)
    }

    func autoAcceptsExpenses(userId: UUID) async throws -> Bool {
        struct Row: Decodable {
            let autoAccept: Bool
            enum CodingKeys: String, CodingKey { case autoAccept = "auto_accept_expenses" }
        }
        let row: Row = try await client.from("profile")
            .select("auto_accept_expenses")
            .eq("id", value: userId)
            .single()
            .execute().value
        return row.autoAccept
    }

    func setAutoAcceptsExpenses(_ enabled: Bool) async throws {
        struct Params: Encodable {
            let pEnabled: Bool
            enum CodingKeys: String, CodingKey { case pEnabled = "p_enabled" }
        }
        try await client.rpc("set_auto_accept_expenses", params: Params(pEnabled: enabled)).execute()
    }
}
