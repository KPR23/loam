import Foundation
import Supabase

actor SupabaseConnectionRepository {
    private let client: SupabaseClient
    init(client: SupabaseClient) { self.client = client }

    func listConnections() async throws -> [SplitPartnerOption] {
        struct Row: Decodable { let userId: UUID; let displayName: String; enum CodingKeys: String, CodingKey { case userId = "user_id", displayName = "display_name" } }
        struct PlaceholderRow: Decodable { let userId: UUID; enum CodingKeys: String, CodingKey { case userId = "user_id" } }
        async let rows: [Row] = client.rpc("list_connections").execute().value
        async let placeholders: [PlaceholderRow] = client.rpc("list_placeholder_friends").execute().value
        let (connections, placeholderRows) = try await (rows, placeholders)
        let placeholderIds = Set(placeholderRows.map(\.userId))
        return connections.map {
            SplitPartnerOption(
                userId: $0.userId, displayName: $0.displayName, isPlaceholder: placeholderIds.contains($0.userId),
                // The server lists them oldest first.
                isFreePlaceholder: $0.userId == placeholderRows.first?.userId
            )
        }
    }
    /// Everyone on the caller's expenses, including people only another participant is connected to.
    func listSharedPeople() async throws -> [SplitPartnerOption] {
        struct Row: Decodable { let userId: UUID; let displayName: String; enum CodingKeys: String, CodingKey { case userId = "user_id", displayName = "display_name" } }
        let rows: [Row] = try await client.rpc("list_shared_people").execute().value
        return rows.map { SplitPartnerOption(userId: $0.userId, displayName: $0.displayName) }
    }
    /// The caller's friends who are also friends with the owner of an expense, so the owner can accept them on it.
    func listExpenseCandidates(expenseId: UUID) async throws -> Set<UUID> {
        struct Params: Encodable { let pExpenseId: UUID; enum CodingKeys: String, CodingKey { case pExpenseId = "p_expense_id" } }
        struct Row: Decodable { let userId: UUID; enum CodingKeys: String, CodingKey { case userId = "user_id" } }
        let rows: [Row] = try await client.rpc("list_expense_candidates", params: Params(pExpenseId: expenseId)).execute().value
        return Set(rows.map(\.userId))
    }
    func createPlaceholderFriend(name: String) async throws -> SplitPartnerOption {
        struct Params: Encodable { let pName: String; enum CodingKeys: String, CodingKey { case pName = "p_name" } }
        struct Row: Decodable { let userId: UUID; let displayName: String; enum CodingKeys: String, CodingKey { case userId = "user_id", displayName = "display_name" } }
        do {
            let rows: [Row] = try await client.rpc("create_placeholder_friend", params: Params(pName: name)).execute().value
            guard let row = rows.first else { throw ConnectionError.unavailable }
            return SplitPartnerOption(userId: row.userId, displayName: row.displayName, isPlaceholder: true)
        } catch let error as PostgrestError {
            if error.message.hasPrefix("People without an account need Loam Pro") { throw ConnectionError.placeholderProRequired }
            throw ConnectionError.rejected(error.message)
        }
    }
    func renamePlaceholderFriend(userId: UUID, name: String) async throws {
        struct Params: Encodable { let pUserId: UUID; let pName: String; enum CodingKeys: String, CodingKey { case pUserId = "p_user_id", pName = "p_name" } }
        do {
            try await client.rpc("rename_placeholder_friend", params: Params(pUserId: userId, pName: name)).execute()
        } catch let error as PostgrestError {
            throw ConnectionError.rejected(error.message)
        }
    }
    func createInvitation() async throws -> ConnectionInvitation {
        struct Row: Decodable { let code: String?; let expiresAt: Date?; let errorCode: String?; enum CodingKeys: String, CodingKey { case code, expiresAt = "expires_at", errorCode = "error_code" } }
        let rows: [Row] = try await client.rpc("create_connection_invitation").execute().value
        if rows.first?.errorCode == "pro_required" { throw ConnectionError.proRequired }
        guard let row = rows.first, let code = row.code, let expiresAt = row.expiresAt else { throw ConnectionError.unavailable }
        return ConnectionInvitation(code: code, expiresAt: expiresAt)
    }
    func activeInvitation() async throws -> ConnectionInvitation? {
        struct Row: Decodable { let code: String; let expiresAt: Date; enum CodingKeys: String, CodingKey { case code, expiresAt = "expires_at" } }
        let rows: [Row] = try await client.rpc("active_connection_invitation").execute().value
        return rows.first.map { ConnectionInvitation(code: $0.code, expiresAt: $0.expiresAt) }
    }
    func revokeInvitation() async throws { _ = try await client.rpc("revoke_connection_invitation").execute() }
    func preview(code: String) async throws -> String {
        struct Params: Encodable { let pCode: String; enum CodingKeys: String, CodingKey { case pCode = "p_code" } }
        struct Row: Decodable { let inviterName: String?; let errorCode: String?; enum CodingKeys: String, CodingKey { case inviterName = "inviter_name", errorCode = "error_code" } }
        let rows: [Row] = try await client.rpc("preview_connection_code", params: Params(pCode: code)).execute().value
        if rows.first?.errorCode == "rate_limited" { throw ConnectionError.rateLimited }
        guard let name = rows.first?.inviterName else { throw ConnectionError.unavailable }
        return name
    }
    func removeConnection(userId: UUID) async throws {
        struct Params: Encodable { let pUserId: UUID; enum CodingKeys: String, CodingKey { case pUserId = "p_user_id" } }
        do {
            try await client.rpc("remove_connection", params: Params(pUserId: userId)).execute()
        } catch let error as PostgrestError {
            // Money still owed is an expected answer, not a failure: keep it apart so it isn't reported.
            if error.message.hasPrefix("Settle up") { throw ConnectionError.settleUpFirst(error.message) }
            // Otherwise the server explains why.
            throw ConnectionError.rejected(error.message)
        }
    }
    /// Expenses between the caller and this friend still waiting for an answer, which removing them declines.
    func pendingShareCount(with userId: UUID) async throws -> Int {
        struct Params: Encodable { let pUserId: UUID; enum CodingKeys: String, CodingKey { case pUserId = "p_user_id" } }
        return try await client.rpc("pending_share_count", params: Params(pUserId: userId)).execute().value
    }
    func redeem(code: String) async throws -> SplitPartnerOption {
        struct Params: Encodable { let pCode: String; enum CodingKeys: String, CodingKey { case pCode = "p_code" } }
        struct Row: Decodable { let userId: UUID?; let displayName: String?; let errorCode: String?; enum CodingKeys: String, CodingKey { case userId = "user_id", displayName = "display_name", errorCode = "error_code" } }
        let rows: [Row] = try await client.rpc("redeem_connection_code", params: Params(pCode: code)).execute().value
        if rows.first?.errorCode == "rate_limited" { throw ConnectionError.rateLimited }
        guard let row = rows.first, let id = row.userId, let name = row.displayName else { throw ConnectionError.unavailable }
        return SplitPartnerOption(userId: id, displayName: name)
    }
}

enum ConnectionError: LocalizedError { case unavailable, rateLimited, proRequired, placeholderProRequired, rejected(String), settleUpFirst(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "That code is unavailable. Check it and try again.")
        case .rateLimited: String(localized: "Too many attempts. Try again in 15 minutes.")
        case .proRequired: String(localized: "Loam Pro is needed to invite more people.")
        case .placeholderProRequired: String(localized: "People without an account need Loam Pro.")
        case let .rejected(message), let .settleUpFirst(message): message
        }
    }
    var asksToSettleUp: Bool { if case .settleUpFirst = self { true } else { false } }
}
