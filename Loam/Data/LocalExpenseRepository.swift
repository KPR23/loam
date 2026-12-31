import Foundation

/// On-device storage for demo mode and tests, standing in for the server and its rules.
actor LocalExpenseRepository: ExpenseRepository {
    /// A list kept in the defaults. It is read again every time, so separate repositories (after
    /// switching test accounts, say) see each other's writes.
    private struct Table<Row: Codable & Sendable>: Sendable {
        let key: String

        /// Rows an incompatible version saved are dropped instead of blocking the whole app.
        func load() -> [Row] {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            if let rows = try? JSONDecoder().decode([Row].self, from: data) { return rows }
            UserDefaults.standard.removeObject(forKey: key)
            return []
        }

        func save(_ rows: [Row]) throws {
            UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: key)
        }
    }

    struct Trust: Codable, Hashable {
        var userId: UUID
        var trustedUserId: UUID
    }

    private let expenses = Table<ExpenseRecord>(key: "loam.local.expenses")
    private let rules = Table<RecurringRuleRecord>(key: "loam.local.recurring")
    private let proposals = Table<ExpenseEditProposal>(key: "loam.local.proposals")
    private let trust = Table<Trust>(key: "loam.local.trust.v2")

    // MARK: Reading

    private func newestFirst(_ isIncluded: (ExpenseRecord) -> Bool) -> [ExpenseRecord] {
        expenses.load().filter(isIncluded).sorted { ($0.spentAt, $0.createdAt) > ($1.spentAt, $1.createdAt) }
    }

    func fetchExpenses(for userId: UUID, in period: DatePeriod) async throws -> [ExpenseRecord] {
        let (start, end) = period.dateRange
        return newestFirst { expense in
            guard let share = expense.shareRecord(for: userId), share.status != .rejected else { return false }
            return (start..<end).contains(expense.spentAt)
        }
    }

    func fetchExpenses(ids: [UUID]) async throws -> [ExpenseRecord] {
        expenses.load().filter { ids.contains($0.id) }
    }

    func searchExpenses(matching query: String, for userId: UUID, limit: Int) async throws -> [ExpenseRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else { return [] }
        let found = newestFirst { expense in
            // Same rule as the server: the creator, or a participant who hasn't rejected.
            guard expense.createdBy == userId || (expense.shareRecord(for: userId)?.status ?? .rejected) != .rejected else { return false }
            return [expense.title, expense.merchant, expense.note, expense.location?.name].contains {
                $0?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        return Array(found.prefix(limit))
    }

    func fetchPendingAcceptance(for userId: UUID) async throws -> [ExpenseRecord] {
        expenses.load().filter { $0.isPendingAcceptance(for: userId) }
    }

    func fetchActiveRecurringRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        rules.load().filter { $0.ownerUserId == userId && $0.isActive }
    }

    func fetchRecurringRule(id: UUID) async throws -> RecurringRuleRecord? {
        rules.load().first { $0.id == id }
    }

    func fetchLatestRecurringExpense(recurringId: UUID, through day: Date, for userId: UUID) async throws -> ExpenseRecord? {
        newestFirst {
            $0.recurringId == recurringId && $0.createdBy == userId && AppPreferences.calendar.startOfDay(for: $0.spentAt) <= day
        }.first
    }

    func fetchPendingProposals(for _: UUID) async throws -> [ExpenseEditProposal] {
        proposals.load().filter { $0.status == .pending }
    }

    // MARK: Writing

    /// Changes one stored expense and returns what `change` made of it. Nothing is saved when it throws.
    private func edit<Result>(_ id: UUID, _ change: (inout ExpenseRecord) throws -> Result) throws -> Result {
        var all = expenses.load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { throw ExpenseRepositoryError.notFound }
        let result = try change(&all[index])
        try expenses.save(all)
        return result
    }

    private func acceptingTrusted(_ expense: ExpenseRecord) -> ExpenseRecord {
        var expense = expense
        let trusting = Set(trust.load().filter { $0.trustedUserId == expense.createdBy }.map(\.userId))
        expense.shares = ExpenseShareAcceptance.acceptingTrusted(expense.shares, usersTrustingCreator: trusting)
        return expense
    }

    func create(_ expense: ExpenseRecord) async throws {
        try expense.validate()
        try expenses.save(expenses.load() + [acceptingTrusted(expense)])
    }

    func createRecurringExpense(_ expense: ExpenseRecord, rule: RecurringRuleRecord) async throws {
        // Validate the seed first so a rejected seed leaves no rule behind.
        try expense.validate()
        let saved = rules.load()
        guard !saved.contains(where: { $0.id == rule.id }) else { throw ExpenseRepositoryError.conflict }
        try await create(expense)
        try rules.save(saved + [rule])
    }

    func update(_ expense: ExpenseRecord) async throws {
        try expense.validate()
        try edit(expense.id) { saved in
            if saved.isRefunded { throw ExpenseRepositoryError.isRefunded }
            guard (saved.version ?? 1) == (expense.version ?? 1) else { throw ExpenseRepositoryError.conflict }
            var updated = acceptingTrusted(expense)
            updated.shares = ExpenseShareAcceptance.preservingResponses(
                updated.shares, from: saved, paidBy: expense.paidBy, currency: expense.currency, forced: [saved.createdBy]
            )
            // Edits never toggle refund; markRefunded owns that flag.
            updated.refundedAt = nil
            updated.version = (expense.version ?? 1) + 1
            updated.updatedAt = Date()
            saved = updated
        }
    }

    func markRefunded(id: UUID, refunded: Bool, expectedVersion: Int) async throws {
        try edit(id) { expense in
            guard (expense.version ?? 1) == expectedVersion else { throw ExpenseRepositoryError.conflict }
            guard expense.isRefunded != refunded else { return }
            expense.refundedAt = refunded ? Date() : nil
            expense.version = expectedVersion + 1
            expense.updatedAt = Date()
        }
        if refunded { try closeProposals(for: id, as: .withdrawn) }
    }

    /// Settles every suggestion still pending on an expense.
    private func closeProposals(for expenseId: UUID, as status: ExpenseProposalStatus) throws {
        try proposals.save(proposals.load().map { proposal in
            guard proposal.expenseId == expenseId, proposal.status == .pending else { return proposal }
            var closed = proposal
            closed.status = status
            closed.respondedAt = Date()
            return closed
        })
    }

    /// Removes the matching expenses with their suggestions, and returns how many there were.
    @discardableResult
    private func remove(_ isRemoved: (ExpenseRecord) -> Bool) throws -> Int {
        let all = expenses.load()
        let removed = Set(all.filter(isRemoved).map(\.id))
        try expenses.save(all.filter { !removed.contains($0.id) })
        try proposals.save(proposals.load().filter { !removed.contains($0.expenseId) })
        return removed.count
    }

    func delete(id: UUID) async throws {
        guard try remove({ $0.id == id }) > 0 else { throw ExpenseRepositoryError.notFound }
    }

    #if DEBUG
    func deleteAllCreatedBy(_ userId: UUID) async throws {
        try remove { $0.createdBy == userId }
        try rules.save(rules.load().filter { $0.ownerUserId != userId })
    }
    #endif

    // MARK: Recurring

    func updateRecurringRule(_ rule: RecurringRuleRecord) async throws {
        var all = rules.load()
        guard let index = all.firstIndex(where: { $0.id == rule.id }) else { throw ExpenseRepositoryError.notFound }
        guard (all[index].version ?? 1) == (rule.version ?? 1) else { throw ExpenseRepositoryError.conflict }
        all[index] = rule
        all[index].version = (rule.version ?? 1) + 1
        try rules.save(all)
    }

    func materializeRecurringRules(for userId: UUID, through date: Date) async throws -> Int {
        let calendar = AppPreferences.calendar
        var created = 0
        for var rule in try await fetchActiveRecurringRules(for: userId) {
            let dueDates = RecurringMaterializer.dueDates(for: rule, through: date, calendar: calendar)
            guard let last = dueDates.last else { continue }
            let taken = expenses.load().filter { $0.recurringId == rule.id }.map { calendar.startOfDay(for: $0.spentAt) }
            for day in dueDates where !taken.contains(calendar.startOfDay(for: day)) {
                var occurrence = RecurringMaterializer.occurrenceExpense(rule: rule, spentAt: day)
                occurrence.shares = ExpenseShareAcceptance.sharesWithAcceptance(
                    calculatedShares: occurrence.shares.map(SplitCalculator.Share.init), expense: occurrence
                )
                try await create(occurrence)
                created += 1
            }
            // Due dates start at the next occurrence, so this always moves it on.
            rule.nextOccurrence = rule.nextOccurrence(after: last, calendar: calendar)
            try await updateRecurringRule(rule)
        }
        return created
    }

    func deleteFutureRecurringExpenses(recurringId: UUID, after date: Date) async throws {
        let calendar = AppPreferences.calendar
        let cutoff = calendar.startOfDay(for: date)
        try remove { $0.recurringId == recurringId && calendar.startOfDay(for: $0.spentAt) > cutoff }
    }

    // MARK: Apple Intelligence corrections

    func correctWallet(id: UUID, userId: UUID, correction: WalletCorrection) async throws -> Bool {
        let categories = await CustomCategoryStore.shared.categories
        return try edit(id) { expense in
            guard expense.createdBy == userId, !expense.isRecurring else { return false }
            switch correction {
            case let .merchant(change):
                guard expense.walletTitleCorrection == nil, !change.correctedTitle.isEmpty,
                      change.correctedTitle != change.previousTitle else { return false }
            case let .category(change, category):
                guard expense.walletCategoryCorrection == nil, change.correctedCategoryId != change.previousCategoryId else { return false }
                // Deleted while the model was choosing.
                if let custom = category.customCategory, !categories.contains(where: { $0.id == custom.id }) { return false }
            }
            return expense.apply(correction)
        }
    }

    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async throws -> Bool {
        let categories = await CustomCategoryStore.shared.categories
        return try edit(id) { expense in
            guard expense.createdBy == userId else { return false }
            switch field {
            case .merchant:
                guard expense.merchantCorrectedByAI == true, let correction = expense.walletTitleCorrection,
                      expense.merchant == correction.correctedTitle else { return false }
                expense.merchant = correction.previousTitle
                expense.walletTitleCorrection?.revertedAt = Date()
            case .category:
                guard expense.categoryCorrectedByAI == true, let correction = expense.walletCategoryCorrection,
                      expense.spendCategory.id == correction.correctedCategoryId,
                      let previous = ExpenseCategory(rawValue: correction.previousCategoryId).map(SpendCategory.builtIn)
                        ?? categories.first(where: { $0.id.uuidString == correction.previousCategoryId }).map(SpendCategory.custom)
                else { return false }
                expense.spendCategory = previous
                expense.walletCategoryCorrection?.revertedAt = Date()
            }
            // A revert is the member's own change: the version moves on without an AI correction.
            expense.version = (expense.version ?? 1) + 1
            expense.updatedAt = Date()
            return true
        }
    }

    /// Shows a renamed custom category everywhere, or files a deleted one's expenses and rules under Other.
    func replaceCustomCategory(id: UUID, with category: CustomCategory?) throws {
        var all = expenses.load()
        for index in all.indices where all[index].customCategory?.id == id {
            all[index].spendCategory = category.map(SpendCategory.custom) ?? .builtIn(.other)
        }
        try expenses.save(all)
        var saved = rules.load()
        for index in saved.indices where saved[index].customCategory?.id == id { saved[index].customCategory = category }
        try rules.save(saved)
    }

    // MARK: Shares and suggestions

    /// Changes an expense through one person's share of it, never anyone else's.
    private func editShare<Result>(
        of expenseId: UUID, for userId: UUID, status: ExpenseShareStatus, _ change: (inout ExpenseRecord, Int) -> Result
    ) throws -> Result {
        try edit(expenseId) { expense in
            guard expense.createdBy != userId,
                  let index = expense.shares.firstIndex(where: { $0.userId == userId && $0.status == status })
            else { throw ExpenseRepositoryError.notFound }
            return change(&expense, index)
        }
    }

    @discardableResult
    func setShareCategory(expenseId: UUID, userId: UUID, category: SpendCategory, onlyIfUnfiled: Bool) async throws -> Bool {
        try editShare(of: expenseId, for: userId, status: .accepted) { expense, index in
            if onlyIfUnfiled, expense.shares[index].ownCategory != nil { return false }
            expense.shares[index].category = category.builtInCategory
            expense.shares[index].customCategory = category.customCategory
            return true
        }
    }

    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async throws {
        let creator = try editShare(of: expenseId, for: userId, status: .pending) { expense, index in
            expense.shares[index].status = action == .reject ? .rejected : .accepted
            expense.shares[index].respondedAt = Date()
            // An answer given by hand, even one that adds trust, is not "accepted via trust".
            expense.shares[index].acceptedViaTrust = false
            expense.updatedAt = Date()
            return expense.createdBy
        }
        if action == .acceptWithTrust { try addTrust(for: userId, trustedUserId: creator) }
    }

    func addTrust(for userId: UUID, trustedUserId: UUID) throws {
        let record = Trust(userId: userId, trustedUserId: trustedUserId)
        let saved = trust.load()
        if !saved.contains(record) { try trust.save(saved + [record]) }
    }

    func createEditProposal(_ proposal: ExpenseEditProposal) async throws {
        guard let expense = try await fetchExpenses(ids: [proposal.expenseId]).first, !expense.isRefunded else {
            throw ExpenseRepositoryError.notFound
        }
        // A new suggestion replaces the same person's earlier one.
        let others = proposals.load().filter {
            $0.expenseId != proposal.expenseId || $0.proposedBy != proposal.proposedBy || $0.status != .pending
        }
        try proposals.save(others + [proposal])
    }

    func respondToProposal(proposalId: UUID, accept: Bool) async throws {
        var all = proposals.load()
        guard let index = all.firstIndex(where: { $0.id == proposalId && $0.status == .pending }) else { throw ExpenseRepositoryError.notFound }
        if accept { try edit(all[index].expenseId) { $0 = try applying(all[index], to: $0) } }
        all[index].status = accept ? .accepted : .rejected
        all[index].respondedAt = Date()
        try proposals.save(all)
        if accept { try closeProposals(for: all[index].expenseId, as: .rejected) }
    }

    private func applying(_ proposal: ExpenseEditProposal, to previous: ExpenseRecord) throws -> ExpenseRecord {
        guard (proposal.baseVersion ?? 1) == (previous.version ?? 1) else { throw ExpenseRepositoryError.conflict }
        guard proposal.proposedBy != previous.createdBy, previous.shareRecord(for: proposal.proposedBy) != nil else {
            throw ExpenseRepositoryError.notFound
        }
        var expense = previous
        expense.version = (previous.version ?? 1) + 1
        expense.updatedAt = Date()
        expense.amountMinor = proposal.amountMinor
        // Proposals carry a built-in category; keeping Other keeps the creator's custom one.
        if proposal.category != .other || proposal.clearsCustomCategory == true { expense.customCategory = nil }
        expense.category = proposal.category
        expense.title = proposal.title
        expense.merchant = proposal.merchant
        expense.note = proposal.note
        expense.location = proposal.location
        expense.spentAt = proposal.spentAt
        expense.paidBy = proposal.paidBy
        expense.shares = proposal.shares
        expense.shares = ExpenseShareAcceptance.sharesWithAcceptance(calculatedShares: proposal.shares.map(SplitCalculator.Share.init), expense: expense)
        // The proposer is not asked to accept their own change.
        for index in expense.shares.indices where expense.shares[index].userId == proposal.proposedBy {
            expense.shares[index].status = .accepted
            expense.shares[index].respondedAt = Date()
        }
        expense.shares = ExpenseShareAcceptance.preservingResponses(
            acceptingTrusted(expense).shares, from: previous, paidBy: proposal.paidBy, currency: previous.currency,
            forced: [previous.createdBy, proposal.proposedBy]
        )
        if let items = proposal.items {
            expense.items = items
        } else if previous.amountMinor != expense.amountMinor || previous.shareAmounts != expense.shareAmounts {
            // Items the suggestion doesn't know about no longer add up to the split.
            expense.items = []
        }
        return expense
    }
}
