import Foundation
import Supabase

actor SupabaseExpenseRepository: ExpenseRepository {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    /// Custom categories are embedded so everyone on an expense sees its name, icon and color; a share's
    /// own custom category is embedded the same way, though only its owner can read it.
    private static let expenseColumns = "*, expense_share(*, custom_category(id, owner_id, name, symbol, color_hex)), expense_item(*), custom_category(id, owner_id, name, symbol, color_hex)"
    private static let ruleColumns = "*, custom_category(id, owner_id, name, symbol, color_hex)"

    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord] {
        let (start, endExclusive) = period.dateRange
        let startString = CalendarDateCodec.string(from: start)
        let endString = CalendarDateCodec.string(from: endExclusive)

        // A busy month can exceed the server's row cap, which would silently drop expenses from totals.
        // Pages go by `id`, which never changes, so the list order is restored afterwards.
        let rows: [ExpenseDTO] = try await PagedFetch.all { (last: ExpenseDTO?) in
            var query = client
                .from("expense")
                .select(Self.expenseColumns, count: .exact)
                .gte("spent_at", value: startString)
                .lt("spent_at", value: endString)
            if let id = last?.id { query = query.gt("id", value: id) }
            let response: PostgrestResponse<[ExpenseDTO]> = try await query.order("id", ascending: true).execute()
            return (response.value, response.count)
        }

        return rows
            .sorted { ($0.spentAt, $0.createdAt ?? .distantPast) > ($1.spentAt, $1.createdAt ?? .distantPast) }
            .compactMap { $0.toRecord() }
            .filter { expense in
                guard let share = expense.shareRecord(for: userId) else { return false }
                return share.status != .rejected
            }
    }

    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord] {
        struct PendingShareRow: Decodable {
            let expenseId: UUID
            enum CodingKeys: String, CodingKey { case expenseId = "expense_id" }
        }
        let rows: [PendingShareRow] = try await client
            .from("expense_share")
            .select("expense_id")
            .eq("user_id", value: userId)
            .eq("status", value: ExpenseShareStatus.pending.rawValue)
            .execute()
            .value
        return try await fetchExpenses(ids: rows.map(\.expenseId))
            .filter { $0.isPendingAcceptance(for: userId) }
    }

    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws -> ExpenseRecord {
        try await fetchExpense(id: sendRecurringExpense(expense, rule: rule))
    }

    func createRecurringExpenseDiscardingResult(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws {
        _ = try await sendRecurringExpense(expense, rule: rule)
    }

    private func sendRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws -> UUID {
        try validate(expense)
        return try await client.rpc("create_recurring_expense", params: CreateRecurringExpenseParams(
            pRule: RecurringRuleInsertDTO(from: rule), pExpense: ExpenseInsertDTO(from: expense)
        )).execute().value
    }

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws -> RecurringRuleRecord {
        let id: UUID = try await client.rpc("save_recurring_rule", params: SaveRecurringParams(
            pRule: RecurringRuleInsertDTO(from: rule), pExpectedVersion: rule.version ?? 1
        )).execute().value
        guard let saved = try await fetchRecurringRule(id: id) else { throw ExpenseRepositoryError.notFound }
        return saved
    }

    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        let rows: [RecurringRuleDTO] = try await client
            .from("recurring_rule")
            .select(Self.ruleColumns)
            .eq("owner_user_id", value: userId)
            .eq("is_active", value: true)
            .execute()
            .value
        return rows.compactMap { $0.toRecord() }
    }

    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord? {
        let rows: [RecurringRuleDTO] = try await client
            .from("recurring_rule")
            .select(Self.ruleColumns)
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.compactMap { $0.toRecord() }.first
    }

    func hasExpense(recurringId: UUID, spentAt: Date) async throws -> Bool {
        struct IdRow: Decodable {
            let id: UUID
        }

        let day = CalendarDateCodec.string(from: spentAt)
        let rows: [IdRow] = try await client
            .from("expense")
            .select("id")
            .eq("recurring_id", value: recurringId)
            .eq("spent_at", value: day)
            .limit(1)
            .execute()
            .value
        return !rows.isEmpty
    }

    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord? {
        let rows: [ExpenseDTO] = try await client
            .from("expense")
            .select(Self.expenseColumns)
            .eq("recurring_id", value: recurringId)
            .eq("created_by", value: userId)
            .lte("spent_at", value: CalendarDateCodec.string(from: day))
            .order("spent_at", ascending: false)
            .limit(1)
            .execute()
            .value
        return rows.first?.toRecord()
    }

    func materializeRecurringRules(through date: Date) async throws -> Int? {
        // The server builds occurrences from the rule and advances it atomically.
        let created: Int = try await client.rpc("materialize_recurring_rules", params: MaterializeRecurringParams(
            pThrough: CalendarDateCodec.string(from: date)
        )).execute().value
        return created
    }

    func createRecurringOccurrence(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        do {
            return try await create(expense)
        } catch {
            // The unique index makes the insert the arbiter. If another device
            // inserted this occurrence first, use its row and keep refreshes
            // idempotent; propagate all unrelated failures.
            guard expense.recurringId != nil,
                  error.localizedDescription.localizedCaseInsensitiveContains("duplicate")
                    || error.localizedDescription.localizedCaseInsensitiveContains("unique")
            else { throw error }
            if let existing = try await fetchExpense(recurringId: expense.recurringId!, spentAt: expense.spentAt) {
                return existing
            }
            throw error
        }
    }

    func create(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await fetchExpense(id: sendExpense(expense, expectedVersion: nil))
    }

    func createDiscardingResult(_ expense: ExpenseRecord) async throws {
        _ = try await sendExpense(expense, expectedVersion: nil)
    }

    func update(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try await fetchExpense(id: sendExpense(expense, expectedVersion: expense.version ?? 1))
    }

    func updateDiscardingResult(_ expense: ExpenseRecord) async throws {
        _ = try await sendExpense(expense, expectedVersion: expense.version ?? 1)
    }

    private func sendExpense(_ expense: ExpenseRecord, expectedVersion: Int?) async throws -> UUID {
        try validate(expense)
        return try await client.rpc("save_expense", params: SaveExpenseParams(
            pExpense: ExpenseInsertDTO(from: expense), pExpectedVersion: expectedVersion
        )).execute().value
    }

    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws -> ExpenseRecord {
        try await fetchExpense(id: sendRefunded(id: id, refunded: refunded, expectedVersion: expectedVersion))
    }

    func markRefundedDiscardingResult(id: UUID, refunded: Bool, expectedVersion: Int) async throws {
        _ = try await sendRefunded(id: id, refunded: refunded, expectedVersion: expectedVersion)
    }

    private func sendRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws -> UUID {
        struct Params: Encodable {
            let pExpenseId: UUID
            let pRefunded: Bool
            let pExpectedVersion: Int
            enum CodingKeys: String, CodingKey {
                case pExpenseId = "p_expense_id"
                case pRefunded = "p_refunded"
                case pExpectedVersion = "p_expected_version"
            }
        }
        return try await client.rpc(
            "mark_expense_refunded",
            params: Params(pExpenseId: id, pRefunded: refunded, pExpectedVersion: expectedVersion)
        ).execute().value
    }

    func delete(id: UUID) async throws {
        try await client
            .from("expense")
            .delete()
            .eq("id", value: id)
            .execute()
    }

    func correctWalletMerchant(id: UUID, userId: UUID, correction: WalletTitleCorrection) async throws -> Bool {
        struct Params: Encodable {
            let pExpenseId: UUID
            let pUserId: UUID
            let pOriginalMerchant: String
            let pMerchant: String
            let pUsedAppleIntelligence: Bool
            enum CodingKeys: String, CodingKey {
                case pExpenseId = "p_expense_id", pUserId = "p_user_id"
                case pOriginalMerchant = "p_original_merchant", pMerchant = "p_merchant"
                case pUsedAppleIntelligence = "p_used_apple_intelligence"
            }
        }
        return try await client.rpc("correct_wallet_merchant", params: Params(
            pExpenseId: id, pUserId: userId, pOriginalMerchant: correction.previousTitle,
            pMerchant: correction.correctedTitle, pUsedAppleIntelligence: correction.usedAppleIntelligence == true
        )).execute().value
    }

    func correctWalletCategory(id: UUID, userId: UUID, correction: WalletCategoryCorrection) async throws -> Bool {
        struct Params: Encodable {
            let pExpenseId: UUID
            let pUserId: UUID
            let pOriginal: String
            let pCategory: String
            let pUsedAppleIntelligence: Bool
            enum CodingKeys: String, CodingKey {
                case pExpenseId = "p_expense_id", pUserId = "p_user_id"
                case pOriginal = "p_original", pCategory = "p_category"
                case pUsedAppleIntelligence = "p_used_apple_intelligence"
            }
        }
        return try await client.rpc("correct_wallet_category", params: Params(
            pExpenseId: id, pUserId: userId, pOriginal: correction.previousCategoryId,
            pCategory: correction.correctedCategoryId, pUsedAppleIntelligence: correction.usedAppleIntelligence == true
        )).execute().value
    }

    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool {
        struct Params: Encodable {
            let pExpenseId: UUID
            let pField: String
            enum CodingKeys: String, CodingKey { case pExpenseId = "p_expense_id", pField = "p_field" }
        }
        return try await client.rpc("revert_wallet_correction", params: Params(pExpenseId: id, pField: field.rawValue))
            .execute().value
    }

    #if DEBUG
    func deleteAllCreatedBy(_ userId: UUID) async throws {
        // Matches expense_delete_creator / recurring_owner_all (creator/owner only).
        try await client
            .from("expense")
            .delete()
            .eq("created_by", value: userId)
            .execute()
        try await client
            .from("recurring_rule")
            .delete()
            .eq("owner_user_id", value: userId)
            .execute()
    }
    #endif

    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws {
        let day = CalendarDateCodec.string(from: date)
        try await client
            .from("expense")
            .delete()
            .eq("recurring_id", value: recurringId)
            .gt("spent_at", value: day)
            .execute()
    }

    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws {
        // RPC uses auth.uid() and updates only that user's expense_share row.
        // Other participants' pending shares are left unchanged.
        _ = userId
        _ = try await client
            .rpc(
                "respond_to_expense_share",
                params: RespondToShareParams(expenseId: expenseId, action: action.rawValue)
            )
            .execute()
    }

    @discardableResult
    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool {
        struct Params: Encodable {
            let pExpenseId: UUID
            let pCategory: ExpenseCategory
            let pCustomCategoryId: UUID?
            let pOnlyIfUnfiled: Bool
            enum CodingKeys: String, CodingKey {
                case pExpenseId = "p_expense_id", pCategory = "p_category", pCustomCategoryId = "p_custom_category_id"
                case pOnlyIfUnfiled = "p_only_if_unfiled"
            }
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(pExpenseId, forKey: .pExpenseId)
                try container.encode(pCategory, forKey: .pCategory)
                try container.encode(pCustomCategoryId, forKey: .pCustomCategoryId)
                try container.encode(pOnlyIfUnfiled, forKey: .pOnlyIfUnfiled)
            }
        }
        // The RPC files the signed-in member's own share, whatever `userId` says.
        _ = userId
        return try await client
            .rpc("set_share_category", params: Params(
                pExpenseId: expenseId,
                pCategory: category.builtInCategory,
                pCustomCategoryId: category.customCategory?.id,
                pOnlyIfUnfiled: onlyIfUnfiled
            ))
            .execute()
            .value
    }

    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord] {
        guard !ids.isEmpty else { return [] }

        let rows: [ExpenseDTO] = try await client
            .from("expense")
            .select(Self.expenseColumns)
            .in("id", values: ids.map(\.uuidString))
            .execute()
            .value

        return rows.compactMap { $0.toRecord() }
    }

    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord] {
        // The database function only ever returns expenses the signed-in account created
        // or holds a share of; the filter below keeps that true if the server ever slips.
        let ids: [UUID] = try await client.rpc("search_expenses", params: SearchExpensesParams(
            pQuery: query, pLimit: limit
        )).execute().value
        let rows = try await fetchExpenses(ids: ids)
        let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return rows
            .filter { ($0.shareRecord(for: userId)?.status ?? .rejected) != .rejected || $0.createdBy == userId }
            .sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    func fetchPendingProposals(for userId: UUID) async throws -> [ExpenseEditProposal] {
        let rows: [ExpenseEditProposalDTO] = try await client
            .from("expense_edit_proposal")
            .select()
            .eq("status", value: ExpenseProposalStatus.pending.rawValue)
            .order("created_at", ascending: false)
            .execute()
            .value

        return rows.compactMap { $0.toRecord() }
            .filter { proposal in
                proposal.proposedBy == userId || proposalNeedsCreatorReview(proposal, userId: userId)
            }
    }

    func createEditProposal(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws -> ExpenseEditProposal {
        let proposalId = try await sendEditProposal(proposal, expenseId: expenseId)

        let row: ExpenseEditProposalDTO = try await client
            .from("expense_edit_proposal")
            .select()
            .eq("id", value: proposalId)
            .single()
            .execute()
            .value

        guard let record = row.toRecord() else {
            throw ExpenseRepositoryError.notFound
        }
        return record
    }

    func createEditProposalDiscardingResult(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws {
        _ = try await sendEditProposal(proposal, expenseId: expenseId)
    }

    private func sendEditProposal(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws -> UUID {
        let params = CreateEditProposalParams(pExpenseId: expenseId, pExpectedVersion: proposal.baseVersion ?? 1, pProposal: ProposalPayload(proposal))
        return try await client
            .rpc("create_expense_edit_proposal", params: params)
            .execute()
            .value
    }

    func respondToProposal(proposalId: UUID, accept: Bool) async throws {
        _ = try await client
            .rpc(
                "respond_to_edit_proposal",
                params: RespondToProposalParams(proposalId: proposalId, accept: accept)
            )
            .execute()
    }

    func fetchTrustedUserIds(for userId: UUID) async throws -> Set<UUID> {
        struct TrustRow: Decodable {
            let trustedUserId: UUID

            enum CodingKeys: String, CodingKey {
                case trustedUserId = "trusted_user_id"
            }
        }

        let rows: [TrustRow] = try await client
            .from("expense_share_trust")
            .select("trusted_user_id")
            .eq("user_id", value: userId)
            .execute()
            .value

        return Set(rows.map(\.trustedUserId))
    }

    func addTrust(for userId: UUID, trustedUserId: UUID) async throws {
        struct TrustInsert: Encodable {
            let userId: UUID
            let trustedUserId: UUID

            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case trustedUserId = "trusted_user_id"
            }
        }

        _ = try await client
            .from("expense_share_trust")
            .insert(TrustInsert(userId: userId, trustedUserId: trustedUserId))
            .execute()
    }

    private func proposalNeedsCreatorReview(_ proposal: ExpenseEditProposal, userId: UUID) -> Bool {
        // Kept for client-side filtering; server RLS already scopes rows.
        proposal.status == .pending
    }

    private func fetchExpense(id: UUID) async throws -> ExpenseRecord {
        let row: ExpenseDTO = try await client
            .from("expense")
            .select(Self.expenseColumns)
            .eq("id", value: id)
            .single()
            .execute()
            .value

        guard let record = row.toRecord() else {
            throw ExpenseRepositoryError.notFound
        }
        return record
    }

    private func fetchExpense(recurringId: UUID, spentAt: Date) async throws -> ExpenseRecord? {
        let rows: [ExpenseDTO] = try await client
            .from("expense")
            .select(Self.expenseColumns)
            .eq("recurring_id", value: recurringId)
            .eq("spent_at", value: CalendarDateCodec.string(from: spentAt))
            .limit(1)
            .execute()
            .value
        return rows.compactMap { $0.toRecord() }.first
    }

    private func validate(_ expense: ExpenseRecord) throws {
        let sum = expense.shares.reduce(0) { $0 + $1.amountMinor }
        guard sum == expense.amountMinor else {
            throw ExpenseRepositoryError.invalidShares
        }
    }
}

private struct SaveExpenseParams: Encodable {
    let pExpense: ExpenseInsertDTO
    let pExpectedVersion: Int?
    enum CodingKeys: String, CodingKey { case pExpense = "p_expense", pExpectedVersion = "p_expected_version" }
}
private struct SearchExpensesParams: Encodable {
    let pQuery: String
    let pLimit: Int
    enum CodingKeys: String, CodingKey { case pQuery = "p_query", pLimit = "p_limit" }
}
private struct SaveRecurringParams: Encodable {
    let pRule: RecurringRuleInsertDTO
    let pExpectedVersion: Int?
    enum CodingKeys: String, CodingKey { case pRule = "p_rule", pExpectedVersion = "p_expected_version" }
}
private struct CreateRecurringExpenseParams: Encodable {
    let pRule: RecurringRuleInsertDTO
    let pExpense: ExpenseInsertDTO
    enum CodingKeys: String, CodingKey { case pRule = "p_rule", pExpense = "p_expense" }
}
private struct MaterializeRecurringParams: Encodable {
    let pThrough: String
    enum CodingKeys: String, CodingKey { case pThrough = "p_through" }
}
private struct RespondToShareParams: Encodable {
    let expenseId: UUID; let action: String
    enum CodingKeys: String, CodingKey { case expenseId = "p_expense_id", action = "p_action" }
}
private struct RespondToProposalParams: Encodable {
    let proposalId: UUID; let accept: Bool
    enum CodingKeys: String, CodingKey { case proposalId = "p_proposal_id", accept = "p_accept" }
}
private struct CreateEditProposalParams: Encodable {
    let pExpenseId: UUID; let pExpectedVersion: Int; let pProposal: ProposalPayload
    enum CodingKeys: String, CodingKey { case pExpenseId = "p_expense_id", pExpectedVersion = "p_expected_version", pProposal = "p_proposal" }
}
private struct ProposalPayload: Encodable {
    let amountMinor: Int; let category: ExpenseCategory; let title: String?; let merchant: String?; let note: String?
    let location: ExpenseLocation?; let spentAt: String; let paidBy: UUID; let shares: [ProposalShareDTO]; let message: String?
    let items: [ExpenseItemDTO]?
    let clearsCustomCategory: Bool
    enum CodingKeys: String, CodingKey {
        case amountMinor = "amount_minor", spentAt = "spent_at", paidBy = "paid_by", category, title, merchant, note, location, shares, message, items
        case clearsCustomCategory = "clears_custom_category"
    }
    init(_ p: ExpenseEditProposal) {
        amountMinor = p.amountMinor; category = p.category; title = p.title; merchant = p.merchant; note = p.note; location = p.location
        clearsCustomCategory = p.clearsCustomCategory ?? false
        spentAt = CalendarDateCodec.string(from: p.spentAt); paidBy = p.paidBy; message = p.message
        shares = p.shares.map { ProposalShareDTO(userId: $0.userId, amountMinor: $0.amountMinor) }
        items = p.items.map { $0.map(ExpenseItemDTO.init) }
    }

    /// `merchant` is always sent, as null when there is none: without the key (older
    /// builds) the server keeps the expense's current merchant. `items` is left out when the
    /// suggestion doesn't touch them.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(amountMinor, forKey: .amountMinor)
        try container.encode(category, forKey: .category)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(merchant, forKey: .merchant)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(location, forKey: .location)
        try container.encode(spentAt, forKey: .spentAt)
        try container.encode(paidBy, forKey: .paidBy)
        try container.encode(shares, forKey: .shares)
        try container.encodeIfPresent(items, forKey: .items)
        try container.encodeIfPresent(message, forKey: .message)
        try container.encode(clearsCustomCategory, forKey: .clearsCustomCategory)
    }
}
