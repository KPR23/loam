import Foundation

/// On-device store for demo mode and offline Phase 1. Swapped for Supabase when configured.
actor LocalExpenseRepository: ExpenseRepository {
    private let defaultsKey = "loam.local.expenses"
    private let recurringDefaultsKey = "loam.local.recurring"
    private let proposalsDefaultsKey = "loam.local.proposals"
    private let trustDefaultsKey = "loam.local.trust.v2"

    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord] {
        let all = try load()
        let (start, endExclusive) = period.dateRange
        return all
            .filter { expense in
                guard let share = expense.shareRecord(for: userId) else { return false }
                return share.status != .rejected
                    && expense.spentAt >= start
                    && expense.spentAt < endExclusive
            }
            .sorted { $0.spentAt > $1.spentAt || ($0.spentAt == $1.spentAt && $0.createdAt > $1.createdAt) }
    }

    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord] {
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        return try load().filter { wanted.contains($0.id) }
    }

    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else { return [] }
        func matches(_ text: String?) -> Bool {
            text?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        let found = try load()
            .filter { expense in
                // Same rule as the server: the creator, or a participant who hasn't rejected.
                guard expense.createdBy == userId || expense.shareRecord(for: userId).map({ $0.status != .rejected }) == true
                else { return false }
                return matches(expense.title) || matches(expense.merchant) || matches(expense.note) || matches(expense.location?.name)
            }
            .sorted { $0.spentAt > $1.spentAt || ($0.spentAt == $1.spentAt && $0.createdAt > $1.createdAt) }
        return Array(found.prefix(limit))
    }

    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord] {
        try load().filter { $0.isPendingAcceptance(for: userId) }
    }

    func create(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try validate(expense)
        var all = try load()
        all.append(expense)
        try save(all)
        return expense
    }

    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws -> ExpenseRecord {
        // Validate the seed first so a rejected seed leaves no rule behind.
        try validate(expense)
        var rules = try loadRecurring()
        guard !rules.contains(where: { $0.id == rule.id }) else { throw ExpenseRepositoryError.conflict }
        rules.append(rule)
        var all = try load()
        all.append(expense)
        try save(all)
        try saveRecurring(rules)
        return expense
    }

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws -> RecurringRuleRecord {
        var all = try loadRecurring()
        guard let index = all.firstIndex(where: { $0.id == rule.id }) else {
            throw ExpenseRepositoryError.notFound
        }
        guard (all[index].version ?? 1) == (rule.version ?? 1) else { throw ExpenseRepositoryError.conflict }
        var updated = rule
        updated.version = (rule.version ?? 1) + 1
        all[index] = updated
        try saveRecurring(all)
        return updated
    }

    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        try loadRecurring().filter { $0.ownerUserId == userId && $0.isActive }
    }

    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord? {
        try loadRecurring().first { $0.id == id }
    }

    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord? {
        let calendar = AppPreferences.calendar
        return try load().lazy.filter {
            $0.recurringId == recurringId && $0.createdBy == userId && calendar.startOfDay(for: $0.spentAt) <= day
        }.max { $0.spentAt < $1.spentAt }
    }

    func hasExpense(recurringId: UUID, spentAt: Date) async throws -> Bool {
        let calendar = AppPreferences.calendar
        let day = calendar.startOfDay(for: spentAt)
        return try load().contains {
            $0.recurringId == recurringId && calendar.isDate($0.spentAt, inSameDayAs: day)
        }
    }

    func materializeRecurringRules(through date: Date) async throws -> Bool {
        _ = date
        return false
    }

    func createRecurringOccurrence(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        if let recurringId = expense.recurringId,
           let existing = try load().first(where: {
               $0.recurringId == recurringId && AppPreferences.calendar.isDate($0.spentAt, inSameDayAs: expense.spentAt)
           }) {
            return existing
        }
        return try await create(expense)
    }

    func update(_ expense: ExpenseRecord) async throws -> ExpenseRecord {
        try validate(expense)
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == expense.id }) else {
            throw ExpenseRepositoryError.notFound
        }
        if all[index].isRefunded { throw ExpenseRepositoryError.isRefunded }
        var updated = expense
        guard (all[index].version ?? 1) == (expense.version ?? 1) else { throw ExpenseRepositoryError.conflict }
        updated.shares = ExpenseShareAcceptance.preservingResponses(
            expense.shares,
            from: all[index],
            paidBy: expense.paidBy,
            currency: expense.currency,
            forced: [all[index].createdBy]
        )
        // Edits never toggle refund; markRefunded owns that flag.
        updated.refundedAt = all[index].refundedAt
        updated.version = (expense.version ?? 1) + 1
        updated.updatedAt = Date()
        all[index] = updated
        try save(all)
        return updated
    }

    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws -> ExpenseRecord {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }) else {
            throw ExpenseRepositoryError.notFound
        }
        guard (all[index].version ?? 1) == expectedVersion else { throw ExpenseRepositoryError.conflict }
        if refunded == all[index].isRefunded { return all[index] }
        all[index].refundedAt = refunded ? Date() : nil
        all[index].version = expectedVersion + 1
        all[index].updatedAt = Date()
        try save(all)
        if refunded {
            var proposals = try loadProposals()
            let now = Date()
            for i in proposals.indices where proposals[i].expenseId == id && proposals[i].status == .pending {
                proposals[i].status = .withdrawn
                proposals[i].respondedAt = now
            }
            try saveProposals(proposals)
        }
        return all[index]
    }

    func delete(id: UUID) async throws {
        var all = try load()
        let before = all.count
        all.removeAll { $0.id == id }
        guard all.count < before else { throw ExpenseRepositoryError.notFound }
        try save(all)

        var proposals = try loadProposals()
        proposals.removeAll { $0.expenseId == id }
        try saveProposals(proposals)
    }

    func correctWalletMerchant(id: UUID, userId: UUID, correction: WalletTitleCorrection) async throws -> Bool {
        var all = try load()
        guard correction.correctedTitle != correction.previousTitle, !correction.correctedTitle.isEmpty,
              let index = all.firstIndex(where: { $0.id == id }),
              all[index].createdBy == userId, !all[index].isRecurring,
              all[index].walletTitleCorrection == nil,
              all[index].merchant == correction.previousTitle else { return false }
        all[index].merchant = correction.correctedTitle
        all[index].merchantCorrectedByAI = correction.usedAppleIntelligence
        all[index].version = (all[index].version ?? 1) + 1
        all[index].aiCorrectionCount = (all[index].aiCorrectionCount ?? 0) + 1
        all[index].updatedAt = correction.occurredAt
        all[index].walletTitleCorrection = correction
        try save(all)
        return true
    }

    func correctWalletCategory(id: UUID, userId: UUID, correction: WalletCategoryCorrection) async throws -> Bool {
        var all = try load()
        guard correction.correctedCategoryId != correction.previousCategoryId,
              let index = all.firstIndex(where: { $0.id == id }),
              all[index].createdBy == userId, !all[index].isRecurring,
              all[index].walletCategoryCorrection == nil,
              all[index].spendCategory.id == correction.previousCategoryId,
              let corrected = await Self.category(withId: correction.correctedCategoryId) else { return false }
        all[index].spendCategory = corrected
        all[index].categoryCorrectedByAI = correction.usedAppleIntelligence
        all[index].version = (all[index].version ?? 1) + 1
        all[index].aiCorrectionCount = (all[index].aiCorrectionCount ?? 0) + 1
        all[index].updatedAt = correction.occurredAt
        all[index].walletCategoryCorrection = correction
        try save(all)
        return true
    }

    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].createdBy == userId else { return false }
        switch field {
        case .merchant:
            guard all[index].merchantCorrectedByAI == true, let correction = all[index].walletTitleCorrection,
                  all[index].merchant == correction.correctedTitle else { return false }
            all[index].merchant = correction.previousTitle
            all[index].walletTitleCorrection?.revertedAt = Date()
        case .category:
            guard all[index].categoryCorrectedByAI == true, let correction = all[index].walletCategoryCorrection,
                  all[index].spendCategory.id == correction.correctedCategoryId,
                  let previous = await Self.category(withId: correction.previousCategoryId) else { return false }
            all[index].spendCategory = previous
            all[index].walletCategoryCorrection?.revertedAt = Date()
        }
        // A revert is the member's own change: the version moves on without an AI correction.
        all[index].version = (all[index].version ?? 1) + 1
        all[index].updatedAt = Date()
        try save(all)
        return true
    }

    /// A built-in category by its key, or one of the member's custom categories by its id.
    @MainActor
    private static func category(withId id: String) -> SpendCategory? {
        if let builtIn = ExpenseCategory(rawValue: id) { return .builtIn(builtIn) }
        return CustomCategoryStore.shared.categories.first { $0.id.uuidString == id }.map(SpendCategory.custom)
    }

    #if DEBUG
    func deleteAllCreatedBy(_ userId: UUID) async throws {
        var all = try load()
        let removedIds = Set(all.filter { $0.createdBy == userId }.map(\.id))
        all.removeAll { $0.createdBy == userId }
        try save(all)

        var recurring = try loadRecurring()
        recurring.removeAll { $0.ownerUserId == userId }
        try saveRecurring(recurring)

        var proposals = try loadProposals()
        proposals.removeAll { removedIds.contains($0.expenseId) }
        try saveProposals(proposals)
    }
    #endif

    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws {
        let calendar = AppPreferences.calendar
        let cutoff = calendar.startOfDay(for: date)
        var all = try load()
        let removedIds = Set(all.filter {
            $0.recurringId == recurringId
                && calendar.startOfDay(for: $0.spentAt) > cutoff
        }.map(\.id))
        guard !removedIds.isEmpty else { return }

        all.removeAll { removedIds.contains($0.id) }
        try save(all)

        var proposals = try loadProposals()
        proposals.removeAll { removedIds.contains($0.expenseId) }
        try saveProposals(proposals)
    }

    @discardableResult
    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == expenseId }),
              all[index].createdBy != userId,
              let shareIndex = all[index].shares.firstIndex(where: { $0.userId == userId && $0.status == .accepted })
        else { throw ExpenseRepositoryError.notFound }
        if onlyIfUnfiled, all[index].shares[shareIndex].ownCategory != nil { return false }
        all[index].shares[shareIndex].category = category.builtInCategory
        all[index].shares[shareIndex].customCategory = category.customCategory
        try save(all)
        return true
    }

    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == expenseId }) else {
            throw ExpenseRepositoryError.notFound
        }

        // Only this participant's share — never mutate other users' statuses.
        guard let shareIndex = all[index].shares.firstIndex(where: { $0.userId == userId }) else {
            throw ExpenseRepositoryError.notFound
        }
        guard all[index].shares[shareIndex].status == .pending else {
            throw ExpenseRepositoryError.notFound
        }

        var updatedShares = all[index].shares
        switch action {
        case .reject:
            updatedShares[shareIndex].status = .rejected
            updatedShares[shareIndex].respondedAt = Date()
            updatedShares[shareIndex].acceptedViaTrust = false
        case .accept, .acceptWithTrust:
            updatedShares[shareIndex].status = .accepted
            updatedShares[shareIndex].respondedAt = Date()
            // Manual accept — even with trust opt-in — is not "accepted via trust".
            updatedShares[shareIndex].acceptedViaTrust = false
            if action == .acceptWithTrust {
                try await addTrust(
                    for: userId,
                    trustedUserId: all[index].createdBy
                )
            }
        }
        all[index].shares = updatedShares
        all[index].updatedAt = Date()

        try save(all)
    }

    func fetchPendingProposals(for userId: UUID) async throws -> [ExpenseEditProposal] {
        try loadProposals().filter { $0.status == .pending }
    }

    func createEditProposal(_ proposal: ExpenseEditProposal, expenseId: UUID) async throws -> ExpenseEditProposal {
        let expenses = try load()
        guard let expense = expenses.first(where: { $0.id == expenseId }), !expense.isRefunded else {
            throw ExpenseRepositoryError.notFound
        }
        var proposals = try loadProposals()
        proposals.removeAll {
            $0.expenseId == expenseId && $0.proposedBy == proposal.proposedBy && $0.status == .pending
        }
        proposals.append(proposal)
        try saveProposals(proposals)
        return proposal
    }

    func respondToProposal(proposalId: UUID, accept: Bool) async throws {
        var proposals = try loadProposals()
        guard let proposalIndex = proposals.firstIndex(where: { $0.id == proposalId && $0.status == .pending }) else {
            throw ExpenseRepositoryError.notFound
        }

        var proposal = proposals[proposalIndex]
        var all = try load()
        guard let expenseIndex = all.firstIndex(where: { $0.id == proposal.expenseId }) else {
            throw ExpenseRepositoryError.notFound
        }

        let createdBy = all[expenseIndex].createdBy

        proposal.status = accept ? .accepted : .rejected
        proposal.respondedAt = Date()
        proposals[proposalIndex] = proposal

        if accept {
            guard (proposal.baseVersion ?? 1) == (all[expenseIndex].version ?? 1) else { throw ExpenseRepositoryError.conflict }
            let proposerIsParticipant = all[expenseIndex].shares.contains { $0.userId == proposal.proposedBy }
            guard all[expenseIndex].isShared, proposal.proposedBy != createdBy, proposerIsParticipant else {
                throw ExpenseRepositoryError.notFound
            }

            var usersTrustingCreator: Set<UUID> = []
            do {
                for share in proposal.shares where share.userId != createdBy {
                    let trustedCreators = (try? await fetchTrustedUserIds(for: share.userId)) ?? []
                    if trustedCreators.contains(createdBy) {
                        usersTrustingCreator.insert(share.userId)
                    }
                }
            }

            let previous = all[expenseIndex]
            all[expenseIndex].version = (all[expenseIndex].version ?? 1) + 1
            all[expenseIndex].amountMinor = proposal.amountMinor
            // Proposals carry a built-in category; keeping Other keeps the creator's custom one.
            if proposal.category != .other || proposal.clearsCustomCategory == true { all[expenseIndex].customCategory = nil }
            all[expenseIndex].category = proposal.category
            all[expenseIndex].title = proposal.title
            all[expenseIndex].merchant = proposal.merchant
            if let items = proposal.items {
                all[expenseIndex].items = items
            } else if previous.amountMinor != proposal.amountMinor
                || Dictionary(previous.shares.map { ($0.userId, $0.amountMinor) }, uniquingKeysWith: +)
                    != Dictionary(proposal.shares.map { ($0.userId, $0.amountMinor) }, uniquingKeysWith: +) {
                // Items the suggestion doesn't know about no longer add up to the split.
                all[expenseIndex].items = []
            }
            all[expenseIndex].note = proposal.note
            all[expenseIndex].location = proposal.location
            all[expenseIndex].spentAt = proposal.spentAt
            all[expenseIndex].paidBy = proposal.paidBy
            // The proposer is not asked to accept their own change.
            let proposedShares = proposal.shares.map { share in
                let status: ExpenseShareStatus = share.userId == proposal.proposedBy ? .accepted : ExpenseShareAcceptance.statusForShare(
                    userId: share.userId,
                    amountMinor: share.amountMinor,
                    createdBy: createdBy,
                    paidBy: proposal.paidBy,
                    usersTrustingCreator: usersTrustingCreator
                )
                return ExpenseShareRecord(
                    id: share.id,
                    userId: share.userId,
                    amountMinor: share.amountMinor,
                    status: status,
                    respondedAt: status == .accepted ? Date() : nil,
                    acceptedViaTrust: status == .accepted && share.userId != proposal.proposedBy
                        && usersTrustingCreator.contains(share.userId)
                )
            }
            all[expenseIndex].shares = ExpenseShareAcceptance.preservingResponses(
                proposedShares,
                from: previous,
                paidBy: proposal.paidBy,
                currency: previous.currency,
                forced: [createdBy, proposal.proposedBy]
            )
            all[expenseIndex].updatedAt = Date()
            try save(all)

            for index in proposals.indices where proposals[index].expenseId == proposal.expenseId && proposals[index].status == .pending && proposals[index].id != proposalId {
                proposals[index].status = .rejected
                proposals[index].respondedAt = Date()
            }
        }

        try saveProposals(proposals)
    }

    func fetchTrustedUserIds(for userId: UUID) async throws -> Set<UUID> {
        Set(
            try loadTrust()
                .filter { $0.userId == userId }
                .map(\.trustedUserId)
        )
    }

    func addTrust(for userId: UUID, trustedUserId: UUID) async throws {
        var trust = try loadTrust()
        let record = LocalTrustRecord(userId: userId, trustedUserId: trustedUserId)
        guard !trust.contains(record) else { return }
        trust.append(record)
        try saveTrust(trust)
    }

    /// Shows a renamed custom category everywhere, or files a deleted one's expenses and rules under Other.
    func replaceCustomCategory(id: UUID, with category: CustomCategory?) throws {
        var all = try load()
        for index in all.indices where all[index].customCategory?.id == id {
            all[index].spendCategory = category.map(SpendCategory.custom) ?? .builtIn(.other)
        }
        try save(all)
        var rules = try loadRecurring()
        for index in rules.indices where rules[index].customCategory?.id == id {
            rules[index].customCategory = category
        }
        try saveRecurring(rules)
    }

    private func validate(_ expense: ExpenseRecord) throws {
        let sum = expense.shares.reduce(0) { $0 + $1.amountMinor }
        guard sum == expense.amountMinor else {
            throw ExpenseRepositoryError.invalidShares
        }
        guard expense.items.allSatisfy({ $0.amountMinor >= 0 }),
              expense.items.reduce(0, { $0 + $1.amountMinor }) <= expense.amountMinor else {
            throw ExpenseRepositoryError.invalidItems
        }
    }

    private func load() throws -> [ExpenseRecord] {
        // Always reload from UserDefaults so separate repository instances
        // (e.g. after switching test accounts) see each other's share updates.
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        do {
            return try JSONDecoder().decode([ExpenseRecord].self, from: data)
        } catch {
            // Drop incompatible cached payloads instead of blocking the whole app.
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return []
        }
    }

    private func save(_ expenses: [ExpenseRecord]) throws {
        let data = try JSONEncoder().encode(expenses)
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private func loadRecurring() throws -> [RecurringRuleRecord] {
        guard let data = UserDefaults.standard.data(forKey: recurringDefaultsKey) else { return [] }
        let decoded = try JSONDecoder().decode([RecurringRuleRecord].self, from: data)
        return try adoptingLegacyTemplates(decoded, storedAs: data)
    }

    /// Rules saved before the payer and split lived on the rule decode as
    /// owner-only. Restore the template the old app took from their latest
    /// occurrence, once, so a split rule keeps generating split expenses.
    private func adoptingLegacyTemplates(_ rules: [RecurringRuleRecord], storedAs data: Data) throws -> [RecurringRuleRecord] {
        struct StoredShape: Decodable { var shares: [ExpenseShareRecord]? }
        let shapes = (try? JSONDecoder().decode([StoredShape].self, from: data)) ?? []
        guard shapes.count == rules.count, shapes.contains(where: { $0.shares == nil }) else { return rules }

        let expenses = try load()
        var migrated = rules
        for index in migrated.indices where shapes[index].shares == nil {
            let latest = expenses
                .filter { $0.recurringId == migrated[index].id }
                .max { ($0.spentAt, $0.createdAt) < ($1.spentAt, $1.createdAt) }
            if let latest { migrated[index].adoptTemplate(latest) }
        }
        try saveRecurring(migrated)
        return migrated
    }

    private func saveRecurring(_ rules: [RecurringRuleRecord]) throws {
        let data = try JSONEncoder().encode(rules)
        UserDefaults.standard.set(data, forKey: recurringDefaultsKey)
    }

    private func loadProposals() throws -> [ExpenseEditProposal] {
        guard let data = UserDefaults.standard.data(forKey: proposalsDefaultsKey) else { return [] }
        return try JSONDecoder().decode([ExpenseEditProposal].self, from: data)
    }

    private func saveProposals(_ proposals: [ExpenseEditProposal]) throws {
        let data = try JSONEncoder().encode(proposals)
        UserDefaults.standard.set(data, forKey: proposalsDefaultsKey)
    }

    private func loadTrust() throws -> [LocalTrustRecord] {
        guard let data = UserDefaults.standard.data(forKey: trustDefaultsKey) else { return [] }
        return try JSONDecoder().decode([LocalTrustRecord].self, from: data)
    }

    private func saveTrust(_ trust: [LocalTrustRecord]) throws {
        let data = try JSONEncoder().encode(trust)
        UserDefaults.standard.set(data, forKey: trustDefaultsKey)
    }
}

private struct LocalTrustRecord: Codable, Hashable {
    var userId: UUID
    var trustedUserId: UUID
}
