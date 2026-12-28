import Foundation
import UIKit

@MainActor
final class ExpenseStore: ObservableObject {
    @Published private(set) var expenses: [ExpenseRecord] = []
    @Published private(set) var pendingProposals: [ExpenseEditProposal] = []
    /// Expenses referenced by pending proposals that fall outside the active period.
    @Published private(set) var proposalExpenses: [ExpenseRecord] = []
    /// Expenses opened outside Home (e.g. from Activity) that fall outside the
    /// active period, kept fresh so their detail screen can act on them.
    @Published private(set) var detachedExpenses: [ExpenseRecord] = []
    /// The user's rules the server could not generate a due occurrence for.
    @Published private(set) var failingRecurringRules: [RecurringRuleRecord] = []
    @Published private(set) var summary: MonthSpendSummary = .zero(currency: AppPreferences.defaultCurrencyCode) {
        // Every change to the month's expenses comes with a new summary, so the comparison follows it.
        didSet { updateSpendComparison() }
    }
    /// This month so far against the same days of the month before; nil when there's nothing to compare.
    @Published private(set) var spendComparison: SpendComparison?
    /// The month before `period`, loaded only to compare against.
    private var previousMonth: (period: DatePeriod, expenses: [ExpenseRecord])?
    /// The detached expenses Search lists, to drop the ones a later load no longer returns.
    private var spotlightDetachedIds: Set<UUID> = []
    @Published private(set) var isLoading = false
    /// True once the active month has loaded for the signed-in account. Later visits to Expenses
    /// show it as is; only a pull to refresh (or a change of month or account) loads it again.
    @Published private(set) var hasLoadedPeriod = false
    /// True once `expenses` holds the active month of the signed-in account, from the saved copy
    /// or the server, so Home can show it while the rest of the refresh runs.
    @Published private(set) var hasMonthRows = false
    /// True once proposals came from the server for this account; a saved copy of them is then older.
    private var hasFetchedProposals = false
    @Published var lastError: String? {
        // Every failure reaches the person as a toast, wherever they are in the app.
        didSet { if let lastError { ToastCenter.shared.showError(lastError) } }
    }
    /// Replaces the backend lookup of every expense still waiting on a user, so tests can make it fail.
    var pendingAcceptanceLookup: ((UUID) async throws -> [ExpenseRecord])?
    /// Replaces the backend's recurring generation, returning how many expenses it created, so tests can control it.
    var recurringGeneration: (@MainActor () async throws -> Int)?
    /// Replaces the month's fetch in `refresh`, so tests can count it and hand back stale rows.
    var monthFetch: (@MainActor (UUID, DatePeriod) async throws -> [ExpenseRecord])?
    /// Recurring generations started and still running, so `refresh` can tell when another one overlapped its own.
    private var startedGenerations = 0
    private var runningGenerations = 0
    /// Replaces the backend lookup of active recurring rules, so tests can count it and make it fail.
    var activeRulesLookup: (@MainActor (UUID) async throws -> [RecurringRuleRecord])?
    /// Keeps changes made offline until they sync; tests use their own.
    var sync: OfflineSync = .shared
    /// The backend; tests swap in a slow one.
    var makeExpenseRepository: () -> any ExpenseRepository = { ExpenseRepositoryFactory.make() }
    /// Files the member's share of other people's expenses under their own categories once it is
    /// accepted. Tests turn it on for themselves, since it changes what they load.
    var filesShareCategories = !LaunchEnvironment.isAutomatedTest
    private var isFilingShares = false
    /// A refresh asked for filing while a pass was running; one more pass follows it.
    private var needsAnotherFilingPass = false
    /// How long a new expense waits for the server before it is saved on the device and sent in the background.
    var createTimeout: Duration = .seconds(5)

    @Published private(set) var period: DatePeriod = .currentMonth
    /// Direction of the last period change for Home's transition: `-1` earlier, `1` later, `0` none.
    @Published private(set) var lastPeriodChangeDirection: Int = 0

    /// `recurringId` → rule `startDate` for expenses in the active period (drives first-occurrence highlight).
    private var recurringStartDatesById: [UUID: Date] = [:]
    /// Called whenever expenses were reloaded, so screens built on them (Balances) can catch up on their next visit.
    var onExpensesReloaded: (@MainActor () -> Void)?
    /// Set by background writes that skipped the reload, so the list catches up once Loam is open.
    private var changedInBackground = false
    /// Counts the reloads that got as far as rescheduling the recurring reminders.
    private var reloadReminderReschedules = 0

    /// Whether Home shows its skeleton instead of the month.
    var isLoadingMonth: Bool {
        isLoading && !hasLoadedPeriod && !hasMonthRows
    }

    /// Whether the month on screen may be out of date while a fetch is under way.
    var isUpdatingShownMonth: Bool {
        isLoading && hasMonthRows
    }

    var pendingAcceptanceExpenses: [ExpenseRecord] {
        expenses.filter { expense in
            guard let userId = currentUserId else { return false }
            return expense.isPendingAcceptance(for: userId)
        }
    }

    private var currentUserId: UUID?
    private var refreshID: UUID?

    /// Changes shown with Undo, keyed by expense. Nothing reaches the backend until
    /// their toast goes away, so an undone change never notifies anyone.
    private var stagedChanges: [UUID: StagedChange] = [:] {
        didSet { searchRevision += 1 }
    }
    /// Bumps whenever a delete, edit or split is staged, undone or saved, so an open search can refresh.
    @Published private(set) var searchRevision = 0
    /// Saves in flight, so the next change to the same expense waits for its version.
    private var commitTasks: [UUID: Task<Void, Never>] = [:]
    /// Wallet title corrections in flight. An edit waits for one so it starts from the corrected version.
    private var walletCorrectionTasks: [UUID: Task<Bool?, Never>] = [:]

    private struct StagedChange {
        enum Kind {
            case delete
            case save(ExpenseRecord)
        }

        let kind: Kind
        let original: ExpenseRecord
        /// Where the deleted expense sat in `expenses`, to put it back on Undo.
        let index: Int?
        /// The month on screen when it was staged; Undo only puts a row back into that month.
        var period: DatePeriod = .currentMonth
        let failureMessage: String
        /// Writes the change; the refresh after it is the store's.
        let persist: @MainActor () async throws -> Void
        var isCommitting = false
    }

    func setPeriod(_ newPeriod: DatePeriod, userId: UUID?) async {
        guard applyPeriod(newPeriod) else { return }
        await refresh(userId: userId)
    }

    /// Updates `period` synchronously so callers can wrap the change in `withAnimation`.
    /// Sets loading right away so Home doesn't paint the previous month under the new title
    /// while `refresh` is still queued. Bumps `refreshID` so an in-flight load for the old
    /// month can't write expenses/summary under the new title.
    @discardableResult
    func applyPeriod(_ newPeriod: DatePeriod) -> Bool {
        guard period != newPeriod else { return false }
        lastPeriodChangeDirection = Self.periodChangeDirection(from: period, to: newPeriod)
        period = newPeriod
        refreshID = UUID()
        hasLoadedPeriod = false
        hasMonthRows = false
        isLoading = true
        return true
    }

    /// Moves Home to the month of `date` when a saved expense landed outside the month on screen.
    func revealMonth(containing date: Date, userId: UUID?) async {
        let target = DatePeriod(from: date)
        guard period != target else { return }
        await setPeriod(target, userId: userId)
    }

    static func periodChangeDirection(from oldPeriod: DatePeriod, to newPeriod: DatePeriod) -> Int {
        let delta = newPeriod.anchorDate.timeIntervalSince(oldPeriod.anchorDate)
        if delta > 0 { return 1 }
        if delta < 0 { return -1 }
        return 0
    }

    /// Months and days follow the selected time zone. Keeps "this month" selected
    /// when that zone moves across a month boundary, and refetches with the new day edges.
    func timeZoneDidChange(from oldTimeZone: TimeZone, userId: UUID?, now: Date = Date()) async {
        var oldCalendar = Calendar(identifier: .gregorian)
        oldCalendar.timeZone = oldTimeZone
        let old = oldCalendar.dateComponents([.year, .month], from: now)
        if let year = old.year, let month = old.month, period == .month(year: year, month: month) {
            period = DatePeriod(from: now)
        }
        hasLoadedPeriod = false
        hasMonthRows = false
        await refresh(userId: userId)
    }

    /// Searches the signed-in account's expenses across all months. Staged (not yet saved)
    /// deletes and edits are applied so results match what Home shows.
    func search(_ query: String, userId: UUID?) async -> [ExpenseRecord] {
        guard let userId else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        do {
            let found = try await primaryRepository.searchExpenses(matching: trimmed, for: userId, limit: 50)
            return withStagedChanges(found).filter { !$0.isPendingAcceptance(for: userId) }
        } catch {
            lastError = UserFacingError.message(for: error)
            return []
        }
    }

    /// Reloads only when a background write skipped its reload since the last refresh.
    /// Returns whether the reload also rescheduled the recurring reminders.
    @discardableResult
    func refreshIfChangedInBackground(userId: UUID?) async -> Bool {
        guard changedInBackground else { return false }
        let reschedulesBefore = reloadReminderReschedules
        await refresh(userId: userId)
        return reloadReminderReschedules != reschedulesBefore
    }

    /// Catches up on returning to Loam and reschedules the recurring reminders, fetching the rules once.
    /// `accountId` is read after the reload, in case the account changed meanwhile.
    func refreshOnForeground(userId: UUID?, accountId: () -> UUID?) async {
        let rescheduled = await refreshIfChangedInBackground(userId: userId)
        // Without a reload that got that far (nothing changed, offline, failed), do it here.
        if !rescheduled, let accountId = accountId() {
            await rescheduleRecurringReminders(userId: accountId)
        }
    }

    /// Loads the active month only if it hasn't been loaded yet, so switching back to Expenses keeps what is shown.
    func loadIfNeeded(userId: UUID?) async {
        guard !(hasLoadedPeriod && currentUserId == userId && userId != nil) else {
            await refreshIfChangedInBackground(userId: userId)
            return
        }
        await refresh(userId: userId)
    }

    func refresh(userId: UUID?) async {
        let requestID = UUID()
        refreshID = requestID
        changedInBackground = false
        let sameAccount = currentUserId == userId
        if !sameAccount {
            hasLoadedPeriod = false
            hasMonthRows = false
            hasFetchedProposals = false
            if currentUserId != nil {
                // The last account's rows must not stay on screen while this one loads.
                expenses = []
                pendingProposals = []
                proposalExpenses = []
                detachedExpenses = []
                failingRecurringRules = []
                summary = .zero(currency: AppPreferences.defaultCurrencyCode)
            }
        }
        let loadedPeriod = period
        // Changes waiting on Undo belong to the account that made them.
        if userId != currentUserId {
            stagedChanges = [:]
            // Another account's last month must never stand in for this one's while it loads.
            previousMonth = nil
        }
        currentUserId = userId
        guard let userId else {
            expenses = []
            pendingProposals = []
            proposalExpenses = []
            detachedExpenses = []
            failingRecurringRules = []
            recurringStartDatesById = [:]
            previousMonth = nil
            summary = .zero(currency: AppPreferences.defaultCurrencyCode)
            hasLoadedPeriod = false
            hasMonthRows = false
            isLoading = false
            ExpenseSpotlight.removeAll()
            await RecurringExpenseNotifier.shared.clearAll()
            return
        }

        isLoading = true
        lastError = nil
        // Marked loaded only once everything below has finished; leaving Expenses mid-load cancels the
        // later requests (proposals, say), which would otherwise be skipped for good.
        var succeeded = false
        defer {
            if refreshID == requestID {
                if succeeded, !Task.isCancelled { hasLoadedPeriod = true }
                isLoading = false
                onExpensesReloaded?()
            }
        }

        // Before anything waits on the network.
        showSavedMonth(userId: userId)

        // Changes made offline go first, so the fetch below already includes them.
        await sync.flush(userId: userId)
        guard refreshID == requestID else { return }
        guard isUsableOnline else {
            showSavedCopy(userId: userId, sameAccount: sameAccount)
            await loadPreviousMonth(userId: userId, online: false, requestID: requestID)
            succeeded = true
            return
        }

        do {
            // Usually nothing is due, so the month is fetched while recurring expenses are added,
            // and fetched again only if that may have changed it.
            let repository = primaryRepository
            let overlapsEarlier = runningGenerations > 0
            let startedBefore = startedGenerations
            async let alongside = fetchMonth(userId: userId, period: loadedPeriod, from: repository)
            let created = try await materializeDueRecurring(userId: userId, repository: repository)
            guard refreshID == requestID else { return }
            // Another generation running at the same time may have created the rows this one didn't count.
            // This one returns only after those are saved, so fetching again now includes them.
            let overlapped = overlapsEarlier || startedGenerations > startedBefore + 1
            let fetched: [ExpenseRecord]
            if created > 0 || overlapped {
                fetched = try await fetchMonth(userId: userId, period: loadedPeriod, from: repository)
            } else {
                fetched = try await alongside
            }
            guard refreshID == requestID else { return }
            expenses = withStagedChanges(withPendingChanges(fetched, userId: userId))
            summary = makeSummary(expenses, userId: userId)
            // A total still missing another currency's rate waits for it below.
            hasMonthRows = summary.unconvertedCount == 0
            let startDates = await loadRecurringStartDates(for: fetched)
            guard refreshID == requestID else { return }
            recurringStartDatesById = startDates
            lastError = nil
            succeeded = true
        } catch where sync.isEnabled() && Connectivity.isOfflineError(error) {
            guard refreshID == requestID else { return }
            showSavedCopy(userId: userId, sameAccount: sameAccount)
            await loadPreviousMonth(userId: userId, online: false, requestID: requestID)
            succeeded = true
            return
        } catch {
            guard refreshID == requestID else { return }
            if !hasLoadedPeriod {
                showSavedCopy(userId: userId, sameAccount: sameAccount)
            }
            lastError = UserFacingError.message(for: error)
        }

        // Other currencies convert at their day's rate, which may need downloading first.
        await ExchangeRateStore.shared.ensureRates(for: loadedPeriod)
        guard refreshID == requestID else { return }
        recomputeSummary()
        if succeeded { hasMonthRows = true }
        // Last month's comparison doesn't depend on the rules and proposals below, so it loads alongside them.
        async let previousMonthLoad: Void = loadPreviousMonth(userId: userId, online: true, requestID: requestID)
        guard refreshID == requestID else { return }

        // Rules and proposals are independent, so both are requested before either is applied.
        let repository = primaryRepository
        async let rulesLoad = fetchActiveRules(for: userId)
        async let proposalsLoad = repository.fetchPendingProposals(for: userId)

        if let rules = try? await rulesLoad {
            guard refreshID == requestID else { return }
            failingRecurringRules = rules.filter { $0.generationFailure != nil }
            await rescheduleRecurringReminders(userId: userId, rules: rules)
            reloadReminderReschedules += 1
        }

        guard refreshID == requestID else { return }
        let fetchedProposals = try? await proposalsLoad
        guard refreshID == requestID else { return }
        // A failed fetch keeps what is already there, rather than saving a copy without any.
        let proposals = fetchedProposals ?? pendingProposals
        if fetchedProposals != nil { hasFetchedProposals = true }
        pendingProposals = proposals
        let resolvedProposalExpenses = await resolveProposalExpenses(proposals: proposals, periodExpenses: expenses)
        guard refreshID == requestID else { return }
        proposalExpenses = withStagedChanges(withPendingChanges(resolvedProposalExpenses, userId: userId, addsMissing: false))
        let resolvedDetachedExpenses = await refreshDetachedExpenses(userId: userId)
        guard refreshID == requestID else { return }
        detachedExpenses = withStagedChanges(withPendingChanges(resolvedDetachedExpenses, userId: userId, addsMissing: false))
        updateSpotlightForDetached(userId: userId)
        await previousMonthLoad
        guard refreshID == requestID else { return }
        // Without the month from the server there is nothing new to keep, and saving an empty
        // list for a month never loaded would show it as empty next time.
        // Rows already from the server stay worth saving when a later reload fails.
        if succeeded {
            saveCopy(userId: userId, holdsServerRows: true)
        } else if hasLoadedPeriod {
            // The saved rows already hold every confirmed write, which the ones on screen may not.
            updateSavedCopy(userId: userId) {
                $0.proposals = pendingProposals
                $0.proposalExpenses = proposalExpenses
            }
        }
        scheduleShareFiling(userId: userId)
    }

    private func fetchMonth(userId: UUID, period: DatePeriod, from repository: ExpenseRepository) async throws -> [ExpenseRecord] {
        if let monthFetch { return try await monthFetch(userId, period) }
        return try await repository.fetchExpenses(for: userId, in: period)
    }

    // MARK: Categories of shared expenses

    /// Files accepted shares that have no category of their own yet, in the background: the
    /// on-device model can take a while, and the expense already shows under the sender's category meanwhile.
    private func scheduleShareFiling(userId: UUID) {
        guard filesShareCategories else { return }
        guard !isFilingShares else {
            needsAnotherFilingPass = true
            return
        }
        isFilingShares = true
        Task {
            repeat {
                needsAnotherFilingPass = false
                await fileUnfiledShares(userId: userId)
            } while needsAnotherFilingPass && currentUserId == userId
            isFilingShares = false
        }
    }

    private func fileUnfiledShares(userId: UUID) async {
        var seen = Set<UUID>()
        let unfiled = (expenses + detachedExpenses).filter { expense in
            guard expense.createdBy != userId,
                  let share = expense.shareRecord(for: userId),
                  share.status == .accepted, share.ownCategory == nil else { return false }
            return seen.insert(expense.id).inserted
        }
        // Custom categories must be loaded first, or a Pro member's own would never be offered.
        if CategoryCustomizer.shared.isActive { await CustomCategoryStore.shared.loadIfNeeded(userId: userId) }
        // A few per pass, so the model never keeps working for long; the rest follow on the next refresh.
        for expense in unfiled.prefix(20) {
            guard currentUserId == userId, isUsableOnline else { return }
            let category = await ShareCategoryResolver.current.resolve(expense, for: userId)
            // The member may have filed it themselves while the model was thinking.
            guard currentUserId == userId,
                  let latest = knownExpense(id: expense.id),
                  latest.shareRecord(for: userId)?.ownCategory == nil else { continue }
            do {
                let filed = try await repository(for: latest).setShareCategory(
                    expenseId: latest.id, userId: userId, category: category, onlyIfUnfiled: true
                )
                // Skipped when the member (or another device) filed it meanwhile; the next refresh shows theirs.
                if filed { applyShareCategory(category, expenseId: latest.id, userId: userId) }
            } catch where Connectivity.isOfflineError(error) {
                return
            } catch {
                LoamErrorCapture.capture("expense.share_category_failed")
            }
        }
    }

    /// The member's own choice for their share of someone else's expense. It also teaches
    /// the next expense filed under the same category by that sender.
    func fileOwnCategory(of expense: ExpenseRecord, as category: SpendCategory, userId: UUID) async {
        guard expense.createdBy != userId, expense.shareRecord(for: userId)?.status == .accepted else { return }
        guard isUsableOnline else {
            lastError = OfflineError.requiresConnection.localizedDescription
            return
        }
        do {
            let activeRepository = repository(for: expense)
            try await LoamErrorCapture.withCapture("expense.share_category_failed") {
                try await activeRepository.setShareCategory(
                    expenseId: expense.id, userId: userId, category: category, onlyIfUnfiled: false
                )
            }
            ShareCategoryMemory.standard.remember(category, forSender: expense.spendCategory, userId: userId)
            applyShareCategory(category, expenseId: expense.id, userId: userId)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Pro: adds the category the sender filed the expense under to the member's own and files their share there.
    func addSenderCategory(for expense: ExpenseRecord, userId: UUID) async {
        guard let sender = expense.customCategory, sender.ownerId != userId else { return }
        let copy = CustomCategory(id: UUID(), ownerId: userId, name: sender.name, symbol: sender.symbol, colorHex: sender.colorHex)
        do {
            try await CustomCategoryStore.shared.save(copy)
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        await fileOwnCategory(of: expense, as: .custom(copy), userId: userId)
    }

    private func applyShareCategory(_ category: SpendCategory, expenseId: UUID, userId: UUID) {
        // A write that finishes after the account changed must not touch the new account's state.
        guard currentUserId == userId else { return }
        func apply(_ list: inout [ExpenseRecord]) {
            guard let index = list.firstIndex(where: { $0.id == expenseId }),
                  let shareIndex = list[index].shares.firstIndex(where: { $0.userId == userId }) else { return }
            list[index].shares[shareIndex].category = category.builtInCategory
            list[index].shares[shareIndex].customCategory = category.customCategory
        }
        apply(&expenses)
        apply(&detachedExpenses)
        apply(&proposalExpenses)
        summary = makeSummary(expenses, userId: userId)
        // Search rows are saved copies, so a search on screen reloads to show the new icon.
        searchRevision += 1
        saveCopy(userId: userId)
        updateSpotlightForDetached(userId: userId)
    }

    // MARK: Month over month

    /// Loads the month before the active one for `spendComparison`: from the server when online (saving
    /// a copy for offline use), otherwise its saved copy. Fails quietly, since the comparison then just stays hidden.
    private func loadPreviousMonth(userId: UUID, online: Bool, requestID: UUID) async {
        guard let previousPeriod = period.comparisonWindow()?.previousPeriod else {
            previousMonth = nil
            updateSpendComparison()
            return
        }
        var loaded: [ExpenseRecord]?
        if online {
            loaded = try? await primaryRepository.fetchExpenses(for: userId, in: previousPeriod)
            await ExchangeRateStore.shared.ensureRates(for: previousPeriod)
            if refreshID == requestID, let loaded {
                savePreviousMonthCopy(loaded, period: previousPeriod, userId: userId)
            }
        }
        if loaded == nil {
            loaded = OfflineCache.load(OfflineSnapshot.self, key: previousPeriod.offlineCacheKey, userId: userId)?.expenses
        }
        // The month or account may have changed while this loaded.
        guard refreshID == requestID, period.comparisonWindow()?.previousPeriod == previousPeriod else { return }
        previousMonth = loaded.map { expenses in
            // Changes still waiting to sync can land in last month too, such as an expense added offline with an earlier date.
            var expenses = expenses
            if sync.isEnabled() {
                expenses = PendingChange.apply(sync.pendingChanges(for: userId), to: expenses, userId: userId, period: previousPeriod)
            }
            return (period: previousPeriod, expenses: withStagedChanges(expenses))
        }
        if sync.isEnabled(), let previousMonth {
            ExpenseSpotlight.replace(previousMonth.expenses, userId: userId, period: previousMonth.period)
        }
        updateSpendComparison()
    }

    /// Keeps last month's expenses for opening Loam offline, without touching the rest of its saved copy.
    private func savePreviousMonthCopy(_ expenses: [ExpenseRecord], period previousPeriod: DatePeriod, userId: UUID) {
        guard sync.isEnabled(), currentUserId == userId else { return }
        let key = previousPeriod.offlineCacheKey
        let saved = OfflineCache.load(OfflineSnapshot.self, key: key, userId: userId)
        let snapshot = OfflineSnapshot(
            expenses: expenses,
            proposals: saved?.proposals ?? pendingProposals,
            proposalExpenses: saved?.proposalExpenses ?? proposalExpenses
        )
        OfflineCache.save(snapshot, key: key, userId: userId)
    }

    private func updateSpendComparison(now: Date = Date()) {
        guard let userId = currentUserId,
              let window = period.comparisonWindow(now: now),
              let previousMonth,
              previousMonth.period == window.previousPeriod
        else {
            spendComparison = nil
            return
        }
        spendComparison = Self.makeSpendComparison(
            current: expenses,
            previous: previousMonth.expenses,
            window: window,
            userId: userId,
            rates: ExchangeRateStore.shared.rates
        )
    }

    /// Nil when nothing was spent in the whole month before (a new account, say): "more than nothing" says little.
    nonisolated static func makeSpendComparison(
        current: [ExpenseRecord],
        previous: [ExpenseRecord],
        window: SpendComparisonWindow,
        userId: UUID,
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendComparison? {
        func total(_ expenses: [ExpenseRecord], in range: Range<Date>) -> Money {
            makeSummary(
                expenses: expenses.filter { range.contains($0.spentAt) },
                userId: userId,
                currency: currency,
                rates: rates,
                calendar: calendar
            ).totalMine
        }
        let previousMonthStart = window.previous.lowerBound
        let previousMonthEnd = window.current.lowerBound
        guard total(previous, in: previousMonthStart..<previousMonthEnd).amountMinor > 0 else { return nil }
        return SpendComparison(current: total(current, in: window.current), previous: total(previous, in: window.previous))
    }

    // MARK: Offline

    /// Whether to reach the server now. Demo storage is always reachable.
    private var isUsableOnline: Bool {
        !sync.isEnabled() || sync.isOnline()
    }

    /// Shows the month as saved on the device while the server is asked for it. Requests waiting
    /// for an answer are left out until then, since answering accepts the server's current amount.
    private func showSavedMonth(userId: UUID) {
        guard !hasMonthRows, sync.isEnabled(),
              let saved = OfflineCache.load(OfflineSnapshot.self, key: period.offlineCacheKey, userId: userId),
              // Its days were read in another time zone, so they could show a day off.
              saved.timeZone == nil || saved.timeZone == AppPreferences.timeZone.identifier
        else { return }
        expenses = withStagedChanges(withPendingChanges(saved.expenses, userId: userId))
            .filter { !$0.isPendingAcceptance(for: userId) }
        if !hasFetchedProposals {
            pendingProposals = saved.proposals
            proposalExpenses = withStagedChanges(withPendingChanges(saved.proposalExpenses, userId: userId, addsMissing: false))
        }
        summary = makeSummary(expenses, userId: userId)
        // As with the fetched month, a total missing a currency's rate isn't shown yet.
        hasMonthRows = summary.unconvertedCount == 0
    }

    /// The month as last loaded, with what was changed offline on top.
    private func showSavedCopy(userId: UUID, sameAccount: Bool) {
        let saved = OfflineCache.load(OfflineSnapshot.self, key: period.offlineCacheKey, userId: userId)
        // A month never loaded before keeps whatever of it is already on screen.
        let fallback = sameAccount ? expenses.filter { period.contains($0.spentAt) } : []
        expenses = withStagedChanges(withPendingChanges(saved?.expenses ?? fallback, userId: userId))
        if let saved {
            pendingProposals = saved.proposals
            proposalExpenses = withStagedChanges(withPendingChanges(saved.proposalExpenses, userId: userId, addsMissing: false))
        } else if !sameAccount {
            pendingProposals = []
            proposalExpenses = []
            detachedExpenses = []
        }
        detachedExpenses = withStagedChanges(withPendingChanges(detachedExpenses, userId: userId, addsMissing: false))
        summary = makeSummary(expenses, userId: userId)
        hasMonthRows = true
        lastError = nil
        updateSpotlightIndex()
    }

    private func saveCopy(userId: UUID, holdsServerRows: Bool = false) {
        // Until this month's rows are in, the ones in memory can be another month's.
        guard sync.isEnabled(), currentUserId == userId, hasMonthRows else { return }
        var snapshot = OfflineSnapshot(expenses: expenses, proposals: pendingProposals, proposalExpenses: proposalExpenses)
        // Rows shown from the saved copy leave out requests waiting for an answer, which must stay saved.
        if !holdsServerRows, !hasLoadedPeriod,
           let saved = OfflineCache.load(OfflineSnapshot.self, key: period.offlineCacheKey, userId: userId) {
            let shown = Set(snapshot.expenses.map(\.id))
            snapshot.expenses += saved.expenses.filter { $0.isPendingAcceptance(for: userId) && !shown.contains($0.id) }
        }
        OfflineCache.save(snapshot, key: period.offlineCacheKey, userId: userId)
        ExpenseSpotlight.replace(expenses, userId: userId, period: period)
    }

    /// Keeps Search's entries for expenses opened from outside the loaded months in step with their edits.
    private func updateSpotlightForDetached(userId: UUID) {
        guard sync.isEnabled(), currentUserId == userId else { return }
        // One that is gone, or no longer listable, leaves Search too, unless a loaded month still holds it.
        let listed = Set(ExpenseSpotlight.indexable(detachedExpenses, userId: userId).map(\.id))
        let loaded = Set(expenses.map(\.id)).union(previousMonth?.expenses.map(\.id) ?? [])
        // One waiting on Undo keeps its entry; the accepted delete removes it.
        let staged = Set(stagedChanges.keys)
        ExpenseSpotlight.remove(expenseIds: spotlightDetachedIds.subtracting(listed).subtracting(loaded).subtracting(staged))
        spotlightDetachedIds = listed.union(spotlightDetachedIds.intersection(staged))
        ExpenseSpotlight.update(detachedExpenses, userId: userId)
    }

    /// Lists the loaded months in iPhone Search again, such as after its switch is turned on.
    func updateSpotlightIndex() {
        guard let userId = currentUserId, sync.isEnabled() else { return }
        // Until this month's rows are in, the ones in memory can be another month's.
        if hasMonthRows { ExpenseSpotlight.replace(expenses, userId: userId, period: period) }
        if let previousMonth {
            ExpenseSpotlight.replace(previousMonth.expenses, userId: userId, period: previousMonth.period)
        }
    }

    private func withPendingChanges(_ list: [ExpenseRecord], userId: UUID, addsMissing: Bool = true) -> [ExpenseRecord] {
        guard sync.isEnabled() else { return list }
        let changes = sync.pendingChanges(for: userId)
        guard !changes.isEmpty else { return list }
        return PendingChange.apply(changes, to: list, userId: userId, period: addsMissing ? period : nil, addsMissing: addsMissing)
    }

    /// Sends a change, or keeps it on the device when there's no connection. A change also waits
    /// when an earlier one to the same expense hasn't synced, so the two arrive in order.
    /// A slow `send` (`timeout`) is saved on the device like an offline change and keeps running; the
    /// queued copy then finds the expense already there, or sends it.
    private func sendOrQueue(_ change: PendingChange, userId: UUID, timeout: Duration? = nil, send request: @escaping () async throws -> Void) async throws -> WriteOutcome {
        // Kept on the device while it's sent, so leaving Loam mid-save can't lose it.
        let send: () async throws -> Void = { [sync] in try await sync.perform(change, userId: userId, send: request) }
        if sync.shouldQueue(change, userId: userId) {
            let offline = !sync.isOnline()
            queue(change, userId: userId, announce: offline)
            // Online, it only waited its turn; send it with the earlier change now.
            if !offline {
                await sync.flush(userId: userId)
                await refresh(userId: userId)
            }
            return .queued
        }
        do {
            if let timeout, sync.isEnabled() {
                guard try await Self.finishes(send, within: timeout) else {
                    queue(change, userId: userId, announce: true, stillSending: true)
                    Task {
                        await sync.flush(userId: userId)
                        await refresh(userId: userId)
                    }
                    return .queued
                }
            } else {
                try await send()
            }
            if sync.isEnabled() { Self.applyToSavedMonth(change, userId: userId) }
            return .sent
        } catch where sync.isEnabled() && OfflineSync.shouldRetryLater(error) {
            // No connection, or a server hiccup: kept on the device and sent again later.
            queue(change, userId: userId, announce: true, retrying: true)
            return .queued
        }
    }

    /// Changes parts of this month's saved copy, leaving the rest as it was.
    private func updateSavedCopy(userId: UUID, _ change: (inout OfflineSnapshot) -> Void) {
        guard sync.isEnabled(), currentUserId == userId,
              var saved = OfflineCache.load(OfflineSnapshot.self, key: period.offlineCacheKey, userId: userId)
        else { return }
        change(&saved)
        OfflineCache.save(saved, key: period.offlineCacheKey, userId: userId)
    }

    /// Puts a change the server has taken into its month's copy on the device, so the next launch
    /// shows it even if the reload after it never finishes.
    static func applyToSavedMonth(_ change: PendingChange, userId: UUID) {
        let spentAt: Date
        switch change {
        case let .saveExpense(expense, _, _), let .deleteExpense(expense, _), let .respondToShare(expense, _), let .markRefunded(expense, _):
            spentAt = expense.spentAt
        case .repayment:
            return
        }
        let month = DatePeriod(from: spentAt)
        guard var saved = OfflineCache.load(OfflineSnapshot.self, key: month.offlineCacheKey, userId: userId) else { return }
        saved.expenses = PendingChange.apply([change], to: saved.expenses, userId: userId, period: month)
        OfflineCache.save(saved, key: month.offlineCacheKey, userId: userId)
    }

    /// False when `work` is still running after `timeout`; it is left to finish on its own.
    private static func finishes(_ work: @escaping () async throws -> Void, within timeout: Duration) async throws -> Bool {
        let box = TimeoutRace()
        return try await withCheckedThrowingContinuation { continuation in
            box.continuation = continuation
            Task {
                do {
                    try await work()
                    box.finish(.success(true))
                } catch {
                    box.finish(.failure(error))
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                box.finish(.success(false))
            }
        }
    }

    /// Resumes its continuation once, for whichever of the work or the timer ends first.
    @MainActor
    private final class TimeoutRace {
        var continuation: CheckedContinuation<Bool, Error>?

        func finish(_ result: Result<Bool, Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    private func queue(_ change: PendingChange, userId: UUID, announce: Bool, retrying: Bool = false, stillSending: Bool = false) {
        sync.enqueue(change, userId: userId, announce: announce, retrying: retrying, stillSending: stillSending)
        guard currentUserId == userId else { return }
        expenses = PendingChange.apply([change], to: expenses, userId: userId, period: period)
        proposalExpenses = PendingChange.apply([change], to: proposalExpenses, userId: userId, period: nil, addsMissing: false)
        detachedExpenses = PendingChange.apply([change], to: detachedExpenses, userId: userId, period: nil, addsMissing: false)
        updateSpotlightForDetached(userId: userId)
        // A change can land in last month too (an expense dated then), which the comparison counts.
        if let previous = previousMonth {
            previousMonth = (period: previous.period, expenses: PendingChange.apply([change], to: previous.expenses, userId: userId, period: previous.period))
            if sync.isEnabled(), let updated = previousMonth {
                ExpenseSpotlight.replace(updated.expenses, userId: userId, period: updated.period)
            }
        }
        summary = makeSummary(expenses, userId: userId)
        saveCopy(userId: userId)
    }

    private enum WriteOutcome {
        case sent
        case queued
    }

    func expense(forProposal proposal: ExpenseEditProposal) -> ExpenseRecord? {
        knownExpense(id: proposal.expenseId)
    }

    /// The freshest loaded copy of an expense, wherever it was loaded from.
    func knownExpense(id: UUID) -> ExpenseRecord? {
        expenses.first(where: { $0.id == id })
            ?? proposalExpenses.first(where: { $0.id == id })
            ?? detachedExpenses.first(where: { $0.id == id })
    }

    /// Used by Activity after an event is selected; a missing row is expected for deleted/inaccessible history.
    func fetchExpense(id: UUID, userId: UUID) async -> ExpenseRecord? {
        if case .delete? = stagedChanges[id]?.kind { return nil }
        if let cached = expenses.first(where: { $0.id == id }) { return cached }
        guard let fetched = try? await primaryRepository.fetchExpenses(ids: [id]).first(where: { $0.shareRecord(for: userId) != nil }) else {
            detachedExpenses.removeAll { $0.id == id }
            return nil
        }
        detachedExpenses.removeAll { $0.id == id }
        guard let shown = withStagedChanges([fetched]).first else { return nil }
        detachedExpenses.append(shown)
        return shown
    }

    /// Opens the notified charge if it has been generated, or the latest earlier
    /// occurrence, whose details also show the recurrence schedule.
    func fetchRecurringExpense(for reminder: NotificationRoute.RecurringReminder, userId: UUID) async -> ExpenseRecord? {
        do {
            guard let fetched = try await primaryRepository.fetchLatestRecurringExpense(
                recurringId: reminder.ruleId, through: reminder.chargeDay, for: userId
            ), !Task.isCancelled,
                  let shown = withStagedChanges([fetched]).first else { return nil }
            if currentUserId == userId {
                detachedExpenses.removeAll { $0.id == shown.id }
                detachedExpenses.append(shown)
            }
            return shown
        } catch {
            guard currentUserId == userId, !Task.isCancelled else { return nil }
            let calendar = AppPreferences.calendar
            return (expenses + detachedExpenses).lazy.filter {
                $0.recurringId == reminder.ruleId && $0.createdBy == userId
                    && calendar.startOfDay(for: $0.spentAt) <= reminder.chargeDay
            }.max { $0.spentAt < $1.spentAt }
        }
    }

    /// Loads expenses Activity refers to that aren't loaded yet (e.g. outside the
    /// active period), so their pending requests can be answered from there.
    func loadDetachedExpenses(ids: [UUID], userId: UUID) async {
        guard currentUserId == userId else { return }
        let missing = Array(Set(ids.filter { knownExpense(id: $0) == nil }))
        guard !missing.isEmpty,
              let fetched = try? await primaryRepository.fetchExpenses(ids: missing),
              currentUserId == userId else { return }
        detachedExpenses.append(contentsOf: withStagedChanges(fetched).filter { $0.shareRecord(for: userId) != nil && knownExpense(id: $0.id) == nil })
    }

    /// Reloads one expense and the pending proposals so its detail screen shows
    /// answers and suggestions that arrived since the last full refresh.
    func reloadForDetail(expenseId: UUID, userId: UUID) async {
        guard currentUserId == userId else { return }
        if let proposals = try? await primaryRepository.fetchPendingProposals(for: userId) {
            hasFetchedProposals = true
            pendingProposals = proposals
            proposalExpenses = withStagedChanges(await resolveProposalExpenses(proposals: proposals, periodExpenses: expenses))
        }
        // A change waiting on Undo stays as shown until it is saved.
        guard stagedChanges[expenseId] == nil,
              let rows = try? await primaryRepository.fetchExpenses(ids: [expenseId]),
              currentUserId == userId else { return }
        guard let server = rows.first, server.shareRecord(for: userId) != nil else {
            // Confirmed gone (or no longer shared with this user): drop it from Search too.
            if rows.isEmpty, !expenses.contains(where: { $0.id == expenseId }) {
                detachedExpenses.removeAll { $0.id == expenseId }
                ExpenseSpotlight.remove(expenseId: expenseId)
                spotlightDetachedIds.remove(expenseId)
            }
            return
        }
        // An edit still waiting to sync stays on top; one waiting to be deleted stays gone.
        guard let fetched = withPendingChanges([server], userId: userId, addsMissing: false).first else { return }
        if let index = expenses.firstIndex(where: { $0.id == expenseId }) {
            expenses[index] = fetched
            summary = makeSummary(expenses, userId: userId)
        } else if let index = proposalExpenses.firstIndex(where: { $0.id == expenseId }) {
            proposalExpenses[index] = fetched
        } else {
            detachedExpenses.removeAll { $0.id == expenseId }
            detachedExpenses.append(fetched)
            updateSpotlightForDetached(userId: userId)
        }
    }

    /// Pending proposals for one expense that this user can see: their own, or
    /// every proposal when they own the expense.
    func visibleProposals(forExpense expenseId: UUID, userId: UUID) -> [ExpenseEditProposal] {
        pendingProposals
            .filter { proposal in
                proposal.expenseId == expenseId
                    && proposal.status == .pending
                    && (proposal.proposedBy == userId || knownExpense(id: expenseId)?.createdBy == userId)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func addSplit(
        amountMinor: Int,
        currency: String = AppPreferences.defaultCurrencyCode,
        category: ExpenseCategory,
        customCategory: CustomCategory? = nil,
        title: String? = nil,
        merchant: String? = nil,
        note: String?,
        location: ExpenseLocation? = nil,
        spentAt: Date,
        userId: UUID,
        splitMode: SplitExpenseMode,
        paidBy: UUID,
        partnerUserIds: [UUID],
        myPercentage: Int = 50,
        myExactAmountMinor: Int? = nil,
        participantPercentages: [UUID: Int] = [:],
        participantExactAmountMinors: [UUID: Int] = [:],
        recurring: RecurringRuleRecord? = nil,
        source: ExpenseSource = .app
    ) async throws {
        let trimmedTitle = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let trimmedMerchant = ExpenseName.trimmed(merchant)
        let trimmedNote = note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }

        let calculatedShares = SplitCalculator.split(
            totalMinor: amountMinor,
            mode: splitMode,
            myUserId: userId,
            partnerUserIds: partnerUserIds,
            paidByUserId: paidBy,
            myPercentage: myPercentage,
            myExactAmountMinor: myExactAmountMinor,
            participantPercentages: participantPercentages,
            participantExactAmountMinors: participantExactAmountMinors
        )

        let draft = ExpenseRecord(
            amountMinor: amountMinor,
            currency: currency,
            category: category,
            customCategory: customCategory,
            title: trimmedTitle,
            merchant: trimmedMerchant,
            note: trimmedNote,
            location: location,
            spentAt: spentAt,
            paidBy: paidBy,
            createdBy: userId,
            shares: []
        )

        let activeRepository = repository(forSplitWith: partnerUserIds)
        let usersTrustingCreator = await usersTrustingIfOnline(
            creatorId: userId,
            partnerUserIds: partnerUserIds,
            repository: activeRepository
        )
        let shareRecords = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: calculatedShares,
            expense: draft,
            usersTrustingCreator: usersTrustingCreator
        )

        let recurringRule = makeRecurringRule(
            recurring,
            title: trimmedTitle,
            merchant: trimmedMerchant,
            note: trimmedNote,
            location: location,
            paidBy: paidBy,
            shares: shareRecords,
            seedDate: spentAt
        )

        let expense = ExpenseRecord(
            amountMinor: amountMinor,
            currency: currency,
            category: category,
            customCategory: customCategory,
            title: trimmedTitle,
            merchant: trimmedMerchant,
            note: trimmedNote,
            location: location,
            spentAt: spentAt,
            paidBy: paidBy,
            createdBy: userId,
            recurringId: recurringRule?.id,
            shares: shareRecords
        )
        let outcome = try await sendOrQueue(.saveExpense(expense, isNew: true, rule: recurringRule), userId: userId, timeout: createTimeout) {
            try await LoamErrorCapture.withCapture("expense.shared_create_failed") {
                if let recurringRule {
                    try await activeRepository.createRecurringExpenseDiscardingResult(expense, rule: recurringRule)
                } else {
                    try await activeRepository.createDiscardingResult(expense)
                }
            }
        }
        Telemetry.capture(.expenseCreated(shared: true, recurring: recurringRule != nil, participantCount: shareRecords.count, source: source))
        Telemetry.captureExpenseCreated(shared: true, source: source)
        ReviewPrompt.standard.record(.expenseSaved)
        RecentSplitPartners.record(partnerUserIds, for: userId)
        guard outcome == .sent else { return }
        await recordActivity(kind: .shared, actorId: userId, expense: expense, recipients: partnerUserIds)
        await showSaved(expense, rule: recurringRule, userId: userId)
    }

    /// Returns the new expense's id, so a notification can offer to undo it. `reloads: false`
    /// skips reloading the list, for background work that has only a few seconds to run.
    @discardableResult
    func addPersonal(
        amountMinor: Int,
        currency: String = AppPreferences.defaultCurrencyCode,
        category: ExpenseCategory,
        customCategory: CustomCategory? = nil,
        title: String? = nil,
        merchant: String? = nil,
        note: String?,
        location: ExpenseLocation? = nil,
        spentAt: Date,
        userId: UUID,
        recurring: RecurringRuleRecord? = nil,
        reloads: Bool = true,
        source: ExpenseSource = .app
    ) async throws -> UUID {
        let trimmedTitle = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let trimmedMerchant = ExpenseName.trimmed(merchant)
        let trimmedNote = note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let activeRepository = primaryRepository

        let recurringRule = makeRecurringRule(
            recurring,
            title: trimmedTitle,
            merchant: trimmedMerchant,
            note: trimmedNote,
            location: location,
            paidBy: userId,
            shares: [ExpenseShareRecord(userId: userId, amountMinor: amountMinor)],
            seedDate: spentAt
        )

        let shares = SplitCalculator.personal(totalMinor: amountMinor, userId: userId)
        let expense = ExpenseRecord(
            amountMinor: amountMinor,
            currency: currency,
            category: category,
            customCategory: customCategory,
            title: trimmedTitle,
            merchant: trimmedMerchant,
            note: trimmedNote,
            location: location,
            spentAt: spentAt,
            paidBy: userId,
            createdBy: userId,
            recurringId: recurringRule?.id,
            shares: shares.map { ExpenseShareRecord(userId: $0.userId, amountMinor: $0.amountMinor) }
        )
        let change = PendingChange.saveExpense(expense, isNew: true, rule: recurringRule)
        var savedExpense: ExpenseRecord?
        let outcome = try await sendOrQueue(change, userId: userId, timeout: createTimeout) {
            savedExpense = try await LoamErrorCapture.withCapture("expense.personal_create_failed") { () async throws -> ExpenseRecord? in
                // Only the no-reload path below uses the saved row; a refresh loads it otherwise.
                if let recurringRule {
                    if !reloads {
                        return try await activeRepository.createRecurringExpense(expense, rule: recurringRule)
                    }
                    try await activeRepository.createRecurringExpenseDiscardingResult(expense, rule: recurringRule)
                } else {
                    if !reloads {
                        return try await activeRepository.create(expense)
                    }
                    try await activeRepository.createDiscardingResult(expense)
                }
                return nil
            }
        }
        Telemetry.capture(.expenseCreated(shared: false, recurring: recurringRule != nil, participantCount: 1, source: source))
        Telemetry.captureExpenseCreated(shared: false, source: source)
        ReviewPrompt.standard.record(.expenseSaved)
        // A Wallet payment's category is a guess; only what the member chose teaches the next one.
        if source != .applePay {
            MerchantCategoryMemory.standard.remember(expense.spendCategory, for: trimmedMerchant, userId: userId)
        }
        if !reloads {
            changedInBackground = true
            if outcome == .sent, let savedExpense, currentUserId == userId, UIApplication.shared.applicationState == .active {
                let saved = PendingChange.saveExpense(savedExpense, isNew: true, rule: recurringRule)
                expenses = PendingChange.apply([saved], to: expenses, userId: userId, period: period)
                summary = makeSummary(expenses, userId: userId)
                searchRevision += 1
                saveCopy(userId: userId)
            }
        }
        guard outcome == .sent else { return expense.id }
        if reloads {
            await showSaved(expense, rule: recurringRule, userId: userId)
        } else if recurringRule != nil {
            try await materializeDueRecurring(userId: userId, repository: activeRepository)
        }
        return expense.id
    }

    /// Shows an expense the server has just saved and reloads behind it, so Save doesn't wait for
    /// the reload, which also adds whatever occurrences a new recurring rule already owes.
    private func showSaved(_ expense: ExpenseRecord, rule: RecurringRuleRecord?, userId: UUID) async {
        guard currentUserId == userId else {
            // A store that has loaded nothing yet, as in a Siri launch, has nothing to add it to.
            // One that has moved on to another account keeps that account's expenses.
            if currentUserId == nil { await refresh(userId: userId) }
            return
        }
        // A load already running may have read the month before this was saved.
        refreshID = UUID()
        let change = PendingChange.saveExpense(expense, isNew: true, rule: rule)
        if let rule { recurringStartDatesById[rule.id] = rule.startDate }
        // Before the first rows of a month arrive, `expenses` can still hold another month's.
        // Only this month's are kept, so a reload that fails still has the new one to show.
        if !hasMonthRows { expenses = expenses.filter { period.contains($0.spentAt) } }
        expenses = PendingChange.apply([change], to: expenses, userId: userId, period: period)
        summary = makeSummary(expenses, userId: userId)
        if let previous = previousMonth {
            previousMonth = (period: previous.period, expenses: PendingChange.apply([change], to: previous.expenses, userId: userId, period: previous.period))
            if sync.isEnabled(), let updated = previousMonth {
                ExpenseSpotlight.replace(updated.expenses, userId: userId, period: updated.period)
            }
            updateSpendComparison()
        }
        searchRevision += 1
        // Balances are worked out by the server, so they are out of date from now on.
        onExpensesReloaded?()
        Task {
            guard currentUserId == userId else { return }
            await refresh(userId: userId)
        }
    }

    /// Returns false when the correction couldn't be sent and is worth trying again later; true once
    /// the server answered, whether it applied the correction or refused it.
    @discardableResult
    func correctWalletMerchant(id: UUID, userId: UUID, correction: WalletTitleCorrection) async -> Bool {
        // The name and the category of one payment can be ready at the same time; they go one after another.
        while let running = walletCorrectionTasks[id] { _ = await running.value }
        guard stagedChanges[id] == nil, commitTasks[id] == nil,
              !sync.pendingChanges(for: userId).contains(where: { $0.expenseId == id }) else { return false }
        let repository = primaryRepository
        let task = Task {
            // Cleared before the task ends, so whoever waits for it finds it gone.
            defer { walletCorrectionTasks[id] = nil }
            return try? await repository.correctWalletMerchant(id: id, userId: userId, correction: correction)
        }
        walletCorrectionTasks[id] = task
        let corrected = await task.value
        guard let corrected else { return false }
        guard corrected else { return true }

        changedInBackground = true
        guard currentUserId == userId else { return true }
        // Apply exactly what the correction saved, so an edit made next starts from its version
        // even when the app is in the background or offline. A copy that has moved on is left alone.
        func apply(to list: inout [ExpenseRecord]) {
            guard let index = list.firstIndex(where: { $0.id == id }), stagedChanges[id] == nil,
                  list[index].merchant == correction.previousTitle else { return }
            list[index].merchant = correction.correctedTitle
            list[index].merchantCorrectedByAI = correction.usedAppleIntelligence == true
            list[index].version = (list[index].version ?? 1) + 1
            list[index].aiCorrectionCount = (list[index].aiCorrectionCount ?? 0) + 1
            list[index].updatedAt = correction.occurredAt
        }
        apply(to: &expenses)
        apply(to: &detachedExpenses)
        summary = makeSummary(expenses, userId: userId)
        searchRevision += 1
        saveCopy(userId: userId)
        return true
    }

    /// Files an Apple Pay expense under the category Apple Intelligence chose, once, while nobody has
    /// edited it. Same rules as the merchant correction; the history records what it replaced.
    func correctWalletCategory(id: UUID, userId: UUID, correction: WalletCategoryCorrection, to category: SpendCategory) async {
        // The name and the category of one payment can be ready at the same time; they go one after another.
        while let running = walletCorrectionTasks[id] { _ = await running.value }
        guard stagedChanges[id] == nil, commitTasks[id] == nil,
              !sync.pendingChanges(for: userId).contains(where: { $0.expenseId == id }) else { return }
        let repository = primaryRepository
        let task = Task {
            // Cleared before the task ends, so whoever waits for it finds it gone.
            defer { walletCorrectionTasks[id] = nil }
            return try? await repository.correctWalletCategory(id: id, userId: userId, correction: correction)
        }
        walletCorrectionTasks[id] = task
        let corrected = await task.value
        guard corrected == true else { return }

        changedInBackground = true
        guard currentUserId == userId else { return }
        func apply(to list: inout [ExpenseRecord]) {
            guard let index = list.firstIndex(where: { $0.id == id }), stagedChanges[id] == nil,
                  list[index].spendCategory.id == correction.previousCategoryId else { return }
            list[index].spendCategory = category
            list[index].categoryCorrectedByAI = correction.usedAppleIntelligence == true
            list[index].version = (list[index].version ?? 1) + 1
            list[index].aiCorrectionCount = (list[index].aiCorrectionCount ?? 0) + 1
            list[index].updatedAt = correction.occurredAt
        }
        apply(to: &expenses)
        apply(to: &detachedExpenses)
        summary = makeSummary(expenses, userId: userId)
        searchRevision += 1
        saveCopy(userId: userId)
    }

    /// Puts back what Apple Intelligence changed. Returns false when the field has been changed since.
    @discardableResult
    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async -> Bool {
        await settleStagedChange(for: id)
        _ = await walletCorrectionTasks[id]?.value
        do {
            guard try await primaryRepository.revertWalletCorrection(id: id, userId: userId, field: field) else { return false }
        } catch {
            LoamErrorCapture.capture("expense.revert_ai_failed")
            lastError = UserFacingError.message(for: error)
            return false
        }
        await refresh(userId: userId)
        return true
    }

    func update(
        expenseId: UUID,
        amountMinor: Int,
        category: ExpenseCategory,
        customCategory: CustomCategory? = nil,
        title: String? = nil,
        merchant: String? = nil,
        note: String?,
        location: ExpenseLocation? = nil,
        spentAt: Date,
        userId: UUID,
        splitMode: SplitExpenseMode,
        paidBy: UUID,
        partnerUserIds: [UUID],
        myPercentage: Int = 50,
        myExactAmountMinor: Int? = nil,
        participantPercentages: [UUID: Int] = [:],
        participantExactAmountMinors: [UUID: Int] = [:],
        undoable: Bool = false
    ) async throws {
        await settleStagedChange(for: expenseId)
        _ = await walletCorrectionTasks[expenseId]?.value
        guard var expense = knownExpense(id: expenseId) else {
            throw ExpenseRepositoryError.notFound
        }
        let originalExpense = expense
        // Captured before any await below, so a month the user picks mid-save isn't used for
        // the "did this edit move months?" / reveal decision.
        let periodAtStart = period
        guard expense.createdBy == userId else {
            throw ExpenseRepositoryError.notFound
        }
        guard !expense.isRefunded else {
            throw ExpenseRepositoryError.isRefunded
        }

        // Resolve storage from the original expense before mutating shares/partners,
        // so DEBUG local-vs-Supabase routing cannot flip mid-update.
        let activeRepository = repository(for: expense)

        let trimmedTitle = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let trimmedMerchant = ExpenseName.trimmed(merchant)
        let trimmedNote = note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }

        expense.amountMinor = amountMinor
        expense.spendCategory = customCategory.map(SpendCategory.custom) ?? .builtIn(category)
        expense.title = trimmedTitle
        expense.merchant = trimmedMerchant
        expense.note = trimmedNote
        expense.location = location
        expense.spentAt = AppPreferences.calendar.startOfDay(for: spentAt)
        expense.paidBy = paidBy
        expense.updatedAt = Date()

        if partnerUserIds.isEmpty {
            expense.paidBy = userId
            expense.shares = SplitCalculator.personal(totalMinor: amountMinor, userId: userId).map {
                ExpenseShareRecord(userId: $0.userId, amountMinor: $0.amountMinor)
            }
        } else {
            let calculatedShares = SplitCalculator.split(
                totalMinor: amountMinor,
                mode: splitMode,
                myUserId: userId,
                partnerUserIds: partnerUserIds,
                paidByUserId: paidBy,
                myPercentage: myPercentage,
                myExactAmountMinor: myExactAmountMinor,
                participantPercentages: participantPercentages,
                participantExactAmountMinors: participantExactAmountMinors
            )
            let usersTrustingCreator = await usersTrustingIfOnline(
                creatorId: userId,
                partnerUserIds: partnerUserIds,
                repository: activeRepository
            )
            expense.shares = ExpenseShareAcceptance.sharesWithAcceptance(
                calculatedShares: calculatedShares,
                expense: expense,
                usersTrustingCreator: usersTrustingCreator
            )
        }

        let updated = expense
        let persist: @MainActor () async throws -> Void = { [self] in
            let outcome = try await sendOrQueue(.saveExpense(updated, isNew: false, rule: nil), userId: userId) {
                try await LoamErrorCapture.withCapture("expense.update_failed") {
                    try await activeRepository.updateDiscardingResult(updated)
                }
            }
            // The next Apple Pay payment at this merchant goes to the category chosen here, unless
            // this is still Apple Intelligence's pick, which isn't the member's choice. Only once the
            // edit is kept: an undone or failed one leaves what the merchant had learned.
            if updated.categoryCorrectedByAI != true {
                MerchantCategoryMemory.standard.remember(
                    updated.spendCategory, for: trimmedMerchant, userId: userId,
                    correction: updated.spendCategory != originalExpense.spendCategory
                )
            }
            guard outcome == .sent else { return }
            // An edit that moved months must also leave the old month's saved copy, or it shows twice.
            if sync.isEnabled(), DatePeriod(from: originalExpense.spentAt) != DatePeriod(from: updated.spentAt) {
                Self.applyToSavedMonth(.deleteExpense(originalExpense, recurringMode: nil), userId: userId)
            }
            if updated.isShared || originalExpense.isShared {
                let removed = Set(originalExpense.shares.map(\.userId)).subtracting(updated.shares.map(\.userId))
                await recordActivity(kind: .edited, actorId: userId, expense: updated, recipients: updated.shares.map(\.userId).filter { $0 != userId })
                for participant in removed {
                    await recordActivity(kind: .participantRemoved, actorId: userId, expense: originalExpense, recipients: [participant])
                }
            }
        }

        // Only a real date-month change needs an immediate persist + reveal. Editing a detached
        // expense (or one outside the loaded month) without changing its month still uses Undo.
        let movedMonth = DatePeriod(from: originalExpense.spentAt) != DatePeriod(from: updated.spentAt)
        if undoable && !movedMonth {
            stage(
                StagedChange(
                    kind: .save(updated),
                    original: originalExpense,
                    index: nil,
                    failureMessage: String(localized: "Couldn't save your changes to \u{201C}\(updated.displayTitle)\u{201D}."),
                    persist: persist
                ),
                message: String(localized: "Expense updated"),
                userId: userId
            )
        } else {
            try await persist()
            if movedMonth {
                let target = DatePeriod(from: updated.spentAt)
                // Don't yank Home if the user already changed month while this save ran.
                if period == periodAtStart, period != target {
                    await revealMonth(containing: updated.spentAt, userId: userId)
                } else {
                    await refresh(userId: userId)
                }
            } else {
                await refresh(userId: userId)
            }
        }
    }

    func delete(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        await settleStagedChange(for: id)
        do {
            try await performDelete(expense: knownExpense(id: id), id: id, userId: userId, recurringMode: recurringMode)
            await refresh(userId: userId)
        } catch {
            LoamErrorCapture.capture("expense.delete_failed")
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Deletes an expense this screen may never have loaded, such as one a Wallet automation saved
    /// in the background. One still waiting on the device is dropped from the queue, so it never
    /// reaches the server. Skips the reload, which a background notification action has no time
    /// for; the caller refreshes when the app is on screen. Returns false when it couldn't be deleted.
    @discardableResult
    func deleteSaved(id: UUID, userId: UUID) async -> Bool {
        await settleStagedChange(for: id)
        if sync.isEnabled() {
            let waiting = sync.pendingChanges(for: userId).last { change in
                if case let .saveExpense(expense, _, _) = change { return expense.id == id }
                return false
            }
            if case let .saveExpense(expense, _, _)? = waiting {
                sync.enqueue(.deleteExpense(expense, recurringMode: nil), userId: userId, announce: false)
                forget(expense, userId: userId)
                return true
            }
        }
        guard let expense = await fetchExpense(id: id, userId: userId) else { return false }
        do {
            try await performDelete(expense: expense, id: id, userId: userId, recurringMode: nil)
            forget(expense, userId: userId)
            return true
        } catch {
            LoamErrorCapture.capture("expense.delete_failed")
            lastError = UserFacingError.message(for: error)
            return false
        }
    }

    /// Drops a deleted expense from the loaded lists and from the saved copy of its month, which
    /// may not be the month loaded. Otherwise an offline refresh would show it again.
    private func forget(_ expense: ExpenseRecord, userId: UUID) {
        changedInBackground = true
        ExpenseSpotlight.remove(expenseId: expense.id)
        if currentUserId == userId {
            expenses.removeAll { $0.id == expense.id }
            proposalExpenses.removeAll { $0.id == expense.id }
            detachedExpenses.removeAll { $0.id == expense.id }
            summary = makeSummary(expenses, userId: userId)
            saveCopy(userId: userId)
        }
        guard sync.isEnabled() else { return }
        let key = DatePeriod(from: expense.spentAt).offlineCacheKey
        guard var saved = OfflineCache.load(OfflineSnapshot.self, key: key, userId: userId),
              saved.expenses.contains(where: { $0.id == expense.id }) else { return }
        saved.expenses.removeAll { $0.id == expense.id }
        OfflineCache.save(saved, key: key, userId: userId)
    }

    /// Hides the expense at once and deletes it when its Undo toast goes away.
    func deleteWithUndo(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        await settleStagedChange(for: id)
        guard let expense = knownExpense(id: id) else {
            await delete(id: id, userId: userId, recurringMode: recurringMode)
            return
        }
        let message = recurringMode == .stopRecurring ? String(localized: "Expense deleted and stopped repeating") : String(localized: "Expense deleted")
        stage(
            StagedChange(
                kind: .delete,
                original: expense,
                index: expenses.firstIndex(where: { $0.id == id }),
                failureMessage: String(localized: "Couldn't delete \u{201C}\(expense.displayTitle)\u{201D}."),
                persist: { [self] in
                    do {
                        try await performDelete(expense: expense, id: id, userId: userId, recurringMode: recurringMode)
                    } catch {
                        LoamErrorCapture.capture("expense.delete_failed")
                        throw error
                    }
                }
            ),
            message: message,
            userId: userId
        )
    }

    private func performDelete(
        expense: ExpenseRecord?,
        id: UUID,
        userId: UUID,
        recurringMode: RecurringDeletionMode?
    ) async throws {
        if let expense {
            let activeRepository = repository(for: expense)
            let outcome = try await sendOrQueue(.deleteExpense(expense, recurringMode: recurringMode), userId: userId) {
                try await activeRepository.delete(id: id)
            }
            // Sent or saved to send: the expense may sit in a month that isn't loaded, so no reload would drop it.
            ExpenseSpotlight.remove(expenseId: id)
            guard outcome == .sent else { return }
            if expense.isShared { await recordActivity(kind: .deleted, actorId: userId, expense: expense, recipients: expense.shares.map(\.userId).filter { $0 != userId }) }
            if let recurringId = expense.recurringId, let mode = recurringMode {
                try await Self.applyRecurringDeletion(
                    recurringId: recurringId,
                    occurrenceDate: expense.spentAt,
                    mode: mode,
                    repository: activeRepository
                )
                await rescheduleRecurringReminders(userId: userId)
            }
        } else {
            try await primaryRepository.delete(id: id)
            ExpenseSpotlight.remove(expenseId: id)
        }
    }

    #if DEBUG
    /// Deletes expenses (and recurring rules) this user created. Shared rows created by others remain.
    func clearAllExpenses(userId: UUID) async {
        do {
            try await primaryRepository.deleteAllCreatedBy(userId)
            await refresh(userId: userId)
            if !expenses.isEmpty {
                lastError = String(localized: "Cleared expenses you created. \(expenses.count) shared expenses from others remain.")
            }
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }
    #endif

    func fetchRecurringRule(for expense: ExpenseRecord) async -> RecurringRuleRecord? {
        guard let recurringId = expense.recurringId else { return nil }
        let activeRepository = repository(for: expense)
        return try? await activeRepository.fetchRecurringRule(id: recurringId)
    }

    /// True only for the seed occurrence of a recurring series (`spentAt` on the rule's `startDate`).
    func isInitialRecurringOccurrence(_ expense: ExpenseRecord) -> Bool {
        guard let recurringId = expense.recurringId,
              let startDate = recurringStartDatesById[recurringId] else {
            return false
        }
        return AppPreferences.calendar.isDate(expense.spentAt, inSameDayAs: startDate)
    }

    /// Also replays a deletion made offline, once it syncs.
    static func applyRecurringDeletion(
        recurringId: UUID,
        occurrenceDate: Date,
        mode: RecurringDeletionMode,
        repository: ExpenseRepository
    ) async throws {
        guard var rule = try await repository.fetchRecurringRule(id: recurringId) else { return }
        switch mode {
        case .occurrenceOnly:
            rule.skipOccurrence(on: occurrenceDate)
        case .stopRecurring:
            rule.isActive = false
            rule.endDate = occurrenceDate
            try await repository.deleteFutureRecurringExpenses(
                recurringId: recurringId,
                after: occurrenceDate
            )
        }
        rule = try await repository.updateRecurringRule(rule)
    }

    func applySplit(
        to expenseId: UUID,
        userId: UUID,
        splitMode: SplitExpenseMode,
        paidBy: UUID,
        partnerUserIds: [UUID],
        myPercentage: Int = 50,
        myExactAmountMinor: Int? = nil,
        participantPercentages: [UUID: Int] = [:],
        participantExactAmountMinors: [UUID: Int] = [:],
        undoable: Bool = false
    ) async throws {
        await settleStagedChange(for: expenseId)
        guard var expense = knownExpense(id: expenseId), expense.createdBy == userId else {
            throw ExpenseRepositoryError.notFound
        }
        guard !expense.isRefunded else {
            throw ExpenseRepositoryError.isRefunded
        }
        let originalExpense = expense

        let shares = SplitCalculator.split(
            totalMinor: expense.amountMinor,
            mode: splitMode,
            myUserId: userId,
            partnerUserIds: partnerUserIds,
            paidByUserId: paidBy,
            myPercentage: myPercentage,
            myExactAmountMinor: myExactAmountMinor,
            participantPercentages: participantPercentages,
            participantExactAmountMinors: participantExactAmountMinors
        )

        expense.paidBy = paidBy
        let activeRepository = repository(forSplitWith: partnerUserIds)
        let usersTrustingCreator = await usersTrustingIfOnline(
            creatorId: userId,
            partnerUserIds: partnerUserIds,
            repository: activeRepository
        )
        expense.shares = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: shares,
            expense: expense,
            usersTrustingCreator: usersTrustingCreator
        )
        expense.updatedAt = Date()

        let updated = expense
        let persist: @MainActor () async throws -> Void = { [self] in
            let outcome = try await sendOrQueue(.saveExpense(updated, isNew: false, rule: nil), userId: userId) {
                try await LoamErrorCapture.withCapture("expense.split_setup_failed") {
                    try await activeRepository.updateDiscardingResult(updated)
                }
            }
            guard outcome == .sent else { return }
            await recordActivity(kind: .edited, actorId: userId, expense: updated, recipients: updated.shares.map(\.userId).filter { $0 != userId })
        }
        RecentSplitPartners.record(partnerUserIds, for: userId)

        if undoable {
            stage(
                StagedChange(
                    kind: .save(updated),
                    original: originalExpense,
                    index: nil,
                    failureMessage: String(localized: "Couldn't save the split for \u{201C}\(updated.displayTitle)\u{201D}."),
                    persist: persist
                ),
                message: originalExpense.isShared ? String(localized: "Split updated") : String(localized: "Expense split"),
                userId: userId
            )
        } else {
            try await persist()
            await refresh(userId: userId)
        }
    }

    // MARK: - Undo

    /// The loaded copies as people see them, with changes waiting on Undo applied.
    private func withStagedChanges(_ list: [ExpenseRecord]) -> [ExpenseRecord] {
        guard !stagedChanges.isEmpty else { return list }
        return list.compactMap { expense in
            switch stagedChanges[expense.id]?.kind {
            case .delete?: return nil
            case let .save(updated)?: return updated
            case nil: return expense
            }
        }
    }

    private func stage(_ change: StagedChange, message: String, userId: UUID) {
        let id = change.original.id
        var change = change
        change.period = period
        change.isCommitting = false
        stagedChanges[id] = change
        expenses = withStagedChanges(expenses)
        proposalExpenses = withStagedChanges(proposalExpenses)
        detachedExpenses = withStagedChanges(detachedExpenses)
        summary = makeSummary(expenses, userId: userId)
        ToastCenter.shared.show(.undoable(
            message,
            undo: { [weak self] in self?.undoStagedChange(id: id, userId: userId) },
            commit: { [weak self] in self?.commitStagedChange(id: id, userId: userId) }
        ))
    }

    private func undoStagedChange(id: UUID, userId: UUID) {
        guard let change = stagedChanges[id], !change.isCommitting else { return }
        stagedChanges[id] = nil
        let original = change.original
        switch change.kind {
        case .delete:
            if let index = change.index {
                // Another month may be on screen by now; the next refresh finds it there.
                if change.period == period { expenses.insert(original, at: min(index, expenses.count)) }
            } else {
                detachedExpenses.append(original)
            }
        case .save:
            if let index = expenses.firstIndex(where: { $0.id == id }) { expenses[index] = original }
            if let index = proposalExpenses.firstIndex(where: { $0.id == id }) { proposalExpenses[index] = original }
            if let index = detachedExpenses.firstIndex(where: { $0.id == id }) { detachedExpenses[index] = original }
        }
        if currentUserId == userId {
            summary = makeSummary(expenses, userId: userId)
            // A refresh while Undo was showing may have taken the expense out of Search.
            updateSpotlightIndex()
            updateSpotlightForDetached(userId: userId)
        }
        LoamFeedback.tap()
    }

    /// Saves the change. It stays on screen while saving, then the refresh shows the saved copy.
    private func commitStagedChange(id: UUID, userId: UUID) {
        guard let change = stagedChanges[id], !change.isCommitting else { return }
        stagedChanges[id]?.isCommitting = true
        let previous = commitTasks[id]
        let task = Task { [weak self] in
            await previous?.value
            // Finishes the save if the app moves to the background meanwhile.
            let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save expense change")
            defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
            var failure: Error?
            do {
                try await change.persist()
            } catch {
                failure = error
            }
            guard let self else { return }
            self.stagedChanges[id] = nil
            // Shows the expense as saved, or as it was when the save failed. A store
            // that has moved on to another account keeps that account's expenses.
            if self.currentUserId == userId { await self.refresh(userId: userId) }
            if let failure {
                let reason = UserFacingError.message(for: failure) ?? UserFacingError.fallback
                // The sheet is closed by now, so Retry keeps the change instead of losing it.
                ToastCenter.shared.showError("\(change.failureMessage) \(reason)", action: Toast.Action(title: String(localized: "Retry")) { [weak self] in
                    guard let self, self.currentUserId == userId, self.stagedChanges[id] == nil else { return }
                    self.retry(change, userId: userId)
                })
            }
        }
        commitTasks[id] = task
        Task { [weak self] in
            await task.value
            if self?.commitTasks[id] == task { self?.commitTasks[id] = nil }
        }
    }

    /// Saves a change whose first save failed, showing it again until the save finishes.
    private func retry(_ change: StagedChange, userId: UUID) {
        let id = change.original.id
        var change = change
        change.isCommitting = false
        stagedChanges[id] = change
        expenses = withStagedChanges(expenses)
        proposalExpenses = withStagedChanges(proposalExpenses)
        detachedExpenses = withStagedChanges(detachedExpenses)
        summary = makeSummary(expenses, userId: userId)
        commitStagedChange(id: id, userId: userId)
    }

    /// A change waiting on Undo or still saving, which leaving Loam must not lose.
    var hasUnsavedChanges: Bool { !stagedChanges.isEmpty || !commitTasks.isEmpty }

    /// Saves every change still waiting on Undo and waits for every save in flight.
    func settleStagedChanges() async {
        for id in Array(stagedChanges.keys) { await settleStagedChange(for: id) }
        for task in Array(commitTasks.values) { await task.value }
    }

    /// Saves a change still waiting on Undo, and any save in flight, before the
    /// expense changes again, so the next save starts from the saved version.
    private func settleStagedChange(for id: UUID) async {
        if let change = stagedChanges[id], !change.isCommitting {
            // Only the toast on screen can hold a change, so ending it commits this one.
            ToastCenter.shared.expireCurrent()
            if let userId = currentUserId { commitStagedChange(id: id, userId: userId) }
        }
        await commitTasks[id]?.value
    }

    func respondToShare(
        expenseId: UUID,
        userId: UUID,
        action: ExpenseShareResponseAction
    ) async {
        await respondToShares(expenseIds: [expenseId], userId: userId, action: action)
    }

    /// Accepts or rejects multiple pending shares, refreshing once at the end.
    func respondToShares(
        expenseIds: [UUID],
        userId: UUID,
        action: ExpenseShareResponseAction
    ) async {
        for id in expenseIds { await settleStagedChange(for: id) }
        var targets: [(id: UUID, expense: ExpenseRecord)] = expenseIds.compactMap { id in
            guard let expense = knownExpense(id: id),
                  expense.isPendingAcceptance(for: userId) else { return nil }
            return (id, expense)
        }
        guard !targets.isEmpty else { return }

        // Refreshing clears `lastError`, so the lookup warning is restored after it.
        var lookupWarning: String?

        // Trusting a creator also accepts everything else they are still waiting on you for,
        // including months other than the one on screen.
        if action == .acceptWithTrust {
            let trustedCreators = Set(targets.map(\.expense.createdBy))
            var candidates = expenses + detachedExpenses
            do {
                if let lookup = pendingAcceptanceLookup {
                    candidates += try await lookup(userId)
                } else {
                    candidates += try await primaryRepository.fetchPendingAcceptance(for: userId)
                }
            } catch {
                // The chosen expenses are still answered; only the older ones can't be found.
                LoamErrorCapture.capture("expense.pending_lookup_failed")
                lookupWarning = String(localized: "Couldn't check for older requests from this person. They are still waiting for your answer.")
            }
            var handled = Set(targets.map(\.id))
            for expense in candidates where trustedCreators.contains(expense.createdBy)
                && expense.isPendingAcceptance(for: userId)
                && handled.insert(expense.id).inserted {
                targets.append((expense.id, expense))
            }
        }

        for (id, _) in targets {
            applyOptimisticShareResponse(expenseId: id, userId: userId, action: action)
        }
        summary = makeSummary(expenses, userId: userId)

        do {
            var trustedScopes: Set<String> = []
            for target in targets {
                // Trust once per creator when bulk-accepting with trust.
                let itemAction: ExpenseShareResponseAction
                if action == .acceptWithTrust {
                    let scopeKey = target.expense.createdBy.uuidString
                    if trustedScopes.contains(scopeKey) {
                        itemAction = .accept
                    } else {
                        itemAction = .acceptWithTrust
                        trustedScopes.insert(scopeKey)
                    }
                } else {
                    itemAction = action
                }
                let activeRepository = repository(for: target.expense)
                let outcome = try await sendOrQueue(.respondToShare(target.expense, action: itemAction), userId: userId) {
                    try await activeRepository.respondToShare(
                        expenseId: target.id,
                        userId: userId,
                        action: itemAction
                    )
                }
                guard outcome == .sent else { continue }
                await recordActivity(kind: itemAction == .reject ? .rejected : .accepted, actorId: userId, expense: target.expense, recipients: [target.expense.createdBy])
            }
            await refresh(userId: userId)
        } catch {
            LoamErrorCapture.capture("expense.share_response_failed")
            lastError = UserFacingError.message(for: error)
            await refresh(userId: userId)
        }
        if let lookupWarning, lastError == nil { lastError = lookupWarning }
    }

    private func applyOptimisticShareResponse(
        expenseId: UUID,
        userId: UUID,
        action: ExpenseShareResponseAction
    ) {
        guard let expenseIndex = expenses.firstIndex(where: { $0.id == expenseId }),
              let shareIndex = expenses[expenseIndex].shares.firstIndex(where: { $0.userId == userId }),
              expenses[expenseIndex].shares[shareIndex].status == .pending
        else { return }

        var expense = expenses[expenseIndex]
        switch action {
        case .reject:
            expense.shares[shareIndex].status = .rejected
            expense.shares[shareIndex].respondedAt = Date()
        case .accept, .acceptWithTrust:
            expense.shares[shareIndex].status = .accepted
            expense.shares[shareIndex].respondedAt = Date()
        }
        expenses[expenseIndex] = expense
    }

    func proposeEdit(
        for expense: ExpenseRecord,
        userId: UUID,
        amountMinor: Int,
        category: ExpenseCategory,
        title: String? = nil,
        merchant: String? = nil,
        note: String?,
        location: ExpenseLocation? = nil,
        spentAt: Date,
        paidBy: UUID,
        shares: [ExpenseShareRecord],
        message: String?,
        clearsCustomCategory: Bool = false
    ) async throws {
        // A suggestion is checked against the version it was made on, so it needs a connection.
        guard isUsableOnline else { throw OfflineError.requiresConnection }
        let proposal = ExpenseEditProposal(
            expenseId: expense.id,
            proposedBy: userId,
            baseVersion: expense.version ?? 1,
            amountMinor: amountMinor,
            category: category,
            title: title,
            merchant: ExpenseName.trimmed(merchant),
            note: note,
            location: location,
            spentAt: spentAt,
            paidBy: paidBy,
            shares: shares,
            message: message,
            clearsCustomCategory: clearsCustomCategory
        )
        let activeRepository = repository(for: expense)
        try await LoamErrorCapture.withCapture("expense.edit_proposal_create_failed") {
            try await activeRepository.createEditProposalDiscardingResult(proposal, expenseId: expense.id)
        }
        await recordActivity(kind: .proposalCreated, actorId: userId, expense: expense, recipients: [expense.createdBy])
        let partnerIds = shares.map(\.userId).filter { $0 != userId }
        RecentSplitPartners.record(partnerIds, for: userId)
        await refresh(userId: userId)
    }

    func respondToProposal(proposalId: UUID, userId: UUID, accept: Bool) async {
        guard isUsableOnline else {
            lastError = OfflineError.requiresConnection.localizedDescription
            return
        }
        if let expenseId = pendingProposals.first(where: { $0.id == proposalId })?.expenseId {
            await settleStagedChange(for: expenseId)
        }
        do {
            let expenseId = pendingProposals.first(where: { $0.id == proposalId })?.expenseId
            let expense = expenseId.flatMap { knownExpense(id: $0) }
            let activeRepository = expense.map { repository(for: $0) } ?? primaryRepository
            try await LoamErrorCapture.withCapture("expense.edit_proposal_response_failed") {
                try await activeRepository.respondToProposal(proposalId: proposalId, accept: accept)
            }
            if let expense {
                let proposer = pendingProposals.first(where: { $0.id == proposalId })?.proposedBy
                await recordActivity(kind: accept ? .proposalAccepted : .proposalRejected, actorId: userId, expense: expense, recipients: proposer.map { [$0] } ?? [])
            }
            // Answered, even if the reload below can't fetch the list again.
            // Accepting one edit withdraws the others waiting on the same expense.
            func isAnswered(_ proposal: ExpenseEditProposal) -> Bool {
                proposal.id == proposalId || (accept && proposal.expenseId == expenseId)
            }
            pendingProposals.removeAll(where: isAnswered)
            // Saved now, or a reload that loses its connection would bring it back from the copy.
            updateSavedCopy(userId: userId) { $0.proposals.removeAll(where: isAnswered) }
            await refresh(userId: userId)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    func incomingProposals(for userId: UUID) -> [ExpenseEditProposal] {
        pendingProposals.filter { proposal in
            guard proposal.status == .pending else { return false }
            guard let expense = expense(forProposal: proposal) else { return false }
            return expense.createdBy == userId
        }
    }

    private func refreshDetachedExpenses(userId: UUID) async -> [ExpenseRecord] {
        let periodIds = Set(expenses.map(\.id)).union(proposalExpenses.map(\.id))
        let ids = detachedExpenses.map(\.id).filter { !periodIds.contains($0) }
        guard !ids.isEmpty else { return [] }
        guard let fetched = try? await primaryRepository.fetchExpenses(ids: ids) else { return detachedExpenses }
        return fetched.filter { $0.shareRecord(for: userId) != nil }
    }

    private func resolveProposalExpenses(
        proposals: [ExpenseEditProposal],
        periodExpenses: [ExpenseRecord]
    ) async -> [ExpenseRecord] {
        let knownIds = Set(periodExpenses.map(\.id))
        let missingIds = Array(Set(proposals.map(\.expenseId)).subtracting(knownIds))
        guard !missingIds.isEmpty else { return [] }

        // A failed lookup keeps the ones already there, so their suggestions don't disappear.
        return (try? await primaryRepository.fetchExpenses(ids: missingIds))
            ?? proposalExpenses.filter { missingIds.contains($0.id) }
    }

    private func recordActivity(kind: ActivityEventKind, actorId: UUID, expense: ExpenseRecord, recipients: [UUID]) async {
        guard ExpenseRepositoryFactory.usesLocalStorage else { return }
        let audience = Array(Set(recipients + [actorId]))
        // Refund history is written for solo expenses too (creator-only audience).
        let allowsSolo = kind == .refunded || kind == .refundUndone
        guard !recipients.isEmpty || allowsSolo else { return }
        let event = ActivityEvent(
            kind: kind,
            actorId: actorId,
            actorName: SplitPartnerOption.displayName(for: actorId, fallback: String(localized: "You")),
            recipientId: recipients.count == 1 ? recipients[0] : nil,
            recipientName: recipients.count == 1 ? SplitPartnerOption.displayName(for: recipients[0]) : nil,
            recipientNames: recipients.map { SplitPartnerOption.displayName(for: $0) },
            recipientIds: recipients,
            expenseId: expense.id,
            expenseTitle: expense.displayTitle,
            category: expense.category,
            affectedShareMinor: recipients.isEmpty
                ? expense.amountMinor
                : recipients.reduce(0) { $0 + (expense.shareRecord(for: $1)?.amountMinor ?? 0) },
            expenseTotalMinor: expense.amountMinor,
            currency: expense.currency
        )
        try? await ActivityRepositoryFactory.make().record(event, audience: audience)
    }

    /// Marks or clears a merchant refund. Creator or payer. Balances drop the obligation; repayments stay.
    func markRefunded(id: UUID, refunded: Bool, userId: UUID) async {
        await settleStagedChange(for: id)
        guard var expense = knownExpense(id: id), expense.canMarkRefund(by: userId) else {
            lastError = UserFacingError.message(for: ExpenseRepositoryError.notFound)
            return
        }
        if expense.isRefunded == refunded { return }
        let activeRepository = repository(for: expense)
        let expectedVersion = expense.version ?? 1
        expense.refundedAt = refunded ? Date() : nil
        let outcome: WriteOutcome
        do {
            outcome = try await sendOrQueue(.markRefunded(expense, refunded: refunded), userId: userId) {
                try await LoamErrorCapture.withCapture("expense.refund_failed") {
                    try await activeRepository.markRefundedDiscardingResult(id: id, refunded: refunded, expectedVersion: expectedVersion)
                }
            }
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        guard outcome == .sent || outcome == .queued else { return }
        await recordActivity(
            kind: refunded ? .refunded : .refundUndone,
            actorId: userId,
            expense: expense,
            recipients: expense.shares.map(\.userId).filter { $0 != userId }
        )
        await refresh(userId: userId)
        LoamFeedback.success()
    }

    /// The rule is saved with its seed expense, already advanced past it.
    private func makeRecurringRule(
        _ recurring: RecurringRuleRecord?,
        title: String?,
        merchant: String?,
        note: String?,
        location: ExpenseLocation?,
        paidBy: UUID,
        shares: [ExpenseShareRecord],
        seedDate: Date
    ) -> RecurringRuleRecord? {
        guard var rule = recurring else { return nil }
        rule.title = title
        rule.merchant = merchant
        rule.note = note
        rule.location = location
        rule.paidBy = paidBy
        rule.shares = shares
        rule.nextOccurrence = rule.nextOccurrence(after: seedDate, calendar: AppPreferences.calendar)
        return rule
    }

    /// Creates expense rows for every due occurrence of active rules through today.
    /// Adds recurring expenses that came due, without reloading the month on screen.
    func materializeDueRecurring(userId: UUID) async throws {
        try await materializeDueRecurring(userId: userId, repository: primaryRepository)
    }

    func rescheduleRecurringReminders(userId: UUID) async {
        guard let active = try? await fetchActiveRules(for: userId) else { return }
        await RecurringExpenseNotifier.shared.reschedule(rules: active, userId: userId)
    }

    private func fetchActiveRules(for userId: UUID) async throws -> [RecurringRuleRecord] {
        if let activeRulesLookup { return try await activeRulesLookup(userId) }
        return try await primaryRepository.fetchActiveRecurringRules(for: userId)
    }

    private func rescheduleRecurringReminders(userId: UUID, rules: [RecurringRuleRecord]) async {
        await RecurringExpenseNotifier.shared.reschedule(rules: rules, userId: userId)
    }

    /// Returns how many expenses it created.
    @discardableResult
    private func materializeDueRecurring(userId: UUID, repository: ExpenseRepository) async throws -> Int {
        startedGenerations += 1
        runningGenerations += 1
        defer { runningGenerations -= 1 }

        if let recurringGeneration { return try await recurringGeneration() }
        let today = AppPreferences.calendar.startOfDay(for: Date())
        if let created = try await repository.materializeRecurringRules(through: today) { return created }

        let rules = try await repository.fetchActiveRecurringRules(for: userId)
        var created = 0

        for var rule in rules {
            let calendar = AppPreferences.calendar
            let dueDates = RecurringMaterializer.dueDates(for: rule, through: today, calendar: calendar)
            guard !dueDates.isEmpty else { continue }

            let partnerIds = rule.shares.map(\.userId)
                .filter { $0 != rule.ownerUserId }
            let trusting: Set<UUID>
            if !partnerIds.isEmpty {
                trusting = await usersTrusting(
                    creatorId: rule.ownerUserId,
                    partnerUserIds: partnerIds,
                    repository: repository
                )
            } else {
                trusting = []
            }

            var createdAny = false
            for date in dueDates {
                var occurrence = RecurringMaterializer.occurrenceExpense(
                    rule: rule,
                    spentAt: date
                )
                if occurrence.isShared {
                    let calculated = occurrence.shares.map {
                        SplitCalculator.Share(userId: $0.userId, amountMinor: $0.amountMinor)
                    }
                    occurrence.shares = ExpenseShareAcceptance.sharesWithAcceptance(
                        calculatedShares: calculated,
                        expense: occurrence,
                        usersTrustingCreator: trusting
                    )
                }
                let materialized = try await repository.createRecurringOccurrence(occurrence)
                createdAny = materialized.id == occurrence.id
                if createdAny { created += 1 }
            }

            if let last = dueDates.last {
                let advanced = rule.nextOccurrence(after: last, calendar: calendar)
                if advanced != rule.nextOccurrence || createdAny {
                    rule.nextOccurrence = advanced
                    rule = try await repository.updateRecurringRule(rule)
                }
            }
        }
        return created
    }

    /// Only on-device storage can read a partner's trust: the server's rules hide it, and it
    /// applies the trust itself when it saves. Until then, partners show as waiting.
    private func usersTrustingIfOnline(
        creatorId: UUID,
        partnerUserIds: [UUID],
        repository: ExpenseRepository
    ) async -> Set<UUID> {
        guard ExpenseRepositoryFactory.usesLocalStorage, isUsableOnline else { return [] }
        return await usersTrusting(creatorId: creatorId, partnerUserIds: partnerUserIds, repository: repository)
    }

    private func usersTrusting(
        creatorId: UUID,
        partnerUserIds: [UUID],
        repository: ExpenseRepository
    ) async -> Set<UUID> {
        var trusting: Set<UUID> = []
        for partnerId in partnerUserIds where partnerId != creatorId {
            let trustedCreators = (try? await repository.fetchTrustedUserIds(for: partnerId)) ?? []
            if trustedCreators.contains(creatorId) {
                trusting.insert(partnerId)
            }
        }
        return trusting
    }

    private var primaryRepository: ExpenseRepository {
        makeExpenseRepository()
    }

    private func repository(forSplitWith partnerUserIds: [UUID]) -> ExpenseRepository {
        _ = partnerUserIds
        return primaryRepository
    }

    private func repository(for expense: ExpenseRecord) -> ExpenseRepository {
        if usesLocalRepository(for: expense) {
            return ExpenseRepositoryFactory.localRepository
        }
        return primaryRepository
    }

    private func usesLocalRepository(for expense: ExpenseRecord) -> Bool {
        _ = expense
        return ExpenseRepositoryFactory.usesLocalStorage
    }

    private func loadRecurringStartDates(for expenses: [ExpenseRecord]) async -> [UUID: Date] {
        let recurringIds = Set(expenses.compactMap(\.recurringId))
        guard !recurringIds.isEmpty else { return [:] }

        // One lookup per rule, all in flight at once instead of one round trip after another.
        let repository = primaryRepository
        return await withTaskGroup(of: (UUID, Date)?.self) { group in
            for id in recurringIds {
                group.addTask {
                    guard let rule = try? await repository.fetchRecurringRule(id: id) else { return nil }
                    return (id, rule.startDate)
                }
            }
            var startDates: [UUID: Date] = [:]
            for await entry in group {
                if let entry { startDates[entry.0] = entry.1 }
            }
            return startDates
        }
    }

    /// Recomputes totals for the loaded month, e.g. after the default currency or the rates change.
    func recomputeSummary() {
        guard let userId = currentUserId else { return }
        summary = makeSummary(expenses, userId: userId)
    }

    private func makeSummary(_ expenses: [ExpenseRecord], userId: UUID) -> MonthSpendSummary {
        Self.makeSummary(expenses: expenses, userId: userId, rates: ExchangeRateStore.shared.rates)
    }

    /// Totals are in `currency`. Expenses in another currency convert at the rate of the day
    /// they were spent; those without a loaded rate are left out and counted instead.
    nonisolated static func makeSummary(
        expenses: [ExpenseRecord],
        userId: UUID,
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        calendar: Calendar = AppPreferences.calendar
    ) -> MonthSpendSummary {
        var total = 0
        var shared = 0
        var fronted = 0
        var converted = 0
        var unconverted = 0
        var byCategory: [SpendCategory: Int] = [:]
        for expense in expenses {
            let original = expense.acceptedShareMinor(for: userId)
            let frontedOriginal = expense.frontedForOthersMinor(by: userId)
            guard original != 0 || frontedOriginal != 0 else { continue }
            func convert(_ amount: Int) -> Int? {
                amount == 0 ? 0 : rates.convert(amount, from: expense.currency, to: currency, on: expense.spentAt, calendar: calendar)
            }
            guard let mine = convert(original), let frontedHere = convert(frontedOriginal) else {
                unconverted += 1
                continue
            }
            if expense.currency.uppercased() != currency.uppercased() { converted += 1 }
            fronted += frontedHere
            total += mine
            if mine > 0 {
                byCategory[expense.spendCategory(for: userId), default: 0] += mine
            }
            if expense.isSharedWithOthers(for: userId) {
                shared += mine
            }
        }
        let categoryBreakdown = byCategory
            .map { CategorySpendSlice(category: $0.key, amountMinor: $0.value) }
            .sorted { lhs, rhs in
                if lhs.amountMinor != rhs.amountMinor {
                    return lhs.amountMinor > rhs.amountMinor
                }
                return lhs.category.displayName < rhs.category.displayName
            }
        return MonthSpendSummary(
            totalMine: Money(amountMinor: total, currencyCode: currency),
            sharedShare: Money(amountMinor: shared, currencyCode: currency),
            frontedForOthers: Money(amountMinor: fronted, currencyCode: currency),
            categoryBreakdown: categoryBreakdown,
            convertedCount: converted,
            unconvertedCount: unconverted
        )
    }
}

/// One month as last loaded, kept for opening Loam offline.
private struct OfflineSnapshot: Codable {
    var expenses: [ExpenseRecord]
    var proposals: [ExpenseEditProposal]
    var proposalExpenses: [ExpenseRecord]
    /// Nil in copies saved by earlier versions.
    var timeZone: String? = AppPreferences.timeZone.identifier
}
