import Foundation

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
    @Published private(set) var isLoading = false
    @Published private var monthContent = MonthContent.waiting
    @Published var lastError: String? {
        // Every failure reaches the person as a toast, wherever they are in the app.
        didSet { if let lastError { ToastCenter.shared.showError(lastError) } }
    }
    @Published private(set) var period: DatePeriod = .currentMonth
    /// Direction of the last period change for Home's transition: `-1` earlier, `1` later, `0` none.
    @Published private(set) var lastPeriodChangeDirection: Int = 0
    /// Bumps whenever a delete, edit or split is staged, undone or saved, so an open search can refresh.
    @Published private(set) var searchRevision = 0

    /// A share answer can already look accepted when its history row is finally written.
    @Published var historyRevision = 0

    /// Keeps changes made offline until they sync, and knows the backend; tests use their own.
    var sync: OfflineSync = .shared
    /// Files the member's share of other people's expenses under their own categories once it is
    /// accepted. Tests turn it on for themselves, since it changes what they load.
    var filesShareCategories = !LaunchEnvironment.isAutomatedTest
    /// How long a new expense waits for the server before it is saved on the device and sent in the background.
    var createTimeout: Duration = .seconds(5)
    /// Called whenever expenses were reloaded, so screens built on them (Balances) can catch up on their next visit.
    var onExpensesReloaded: (@MainActor () -> Void)?

    /// What `expenses` holds of the active month.
    private enum MonthContent {
        /// Another month's rows, or none.
        case waiting
        /// This month's, from the saved copy or the server, while the rest of the refresh runs.
        case rows
        /// Loaded for the signed-in account. Later visits to Expenses show it as is; only a pull to
        /// refresh (or a change of month or account) loads it again.
        case loaded
    }

    private enum MonthLoad { case server, savedCopy, failed }

    /// A newer refresh took over, so this one must not touch what is on screen.
    private struct Superseded: Error {}

    private(set) var currentUserId: UUID?
    /// Tells a store that was signed out from one that has loaded nothing yet; neither has a `currentUserId`.
    private var isSignedOut = false
    private var refreshID: UUID?
    /// The month before `period`, loaded only to compare against.
    private var previousMonth: (period: DatePeriod, expenses: [ExpenseRecord])?
    /// The detached expenses Search lists, to drop the ones a later load no longer returns.
    private var spotlightDetachedIds: Set<UUID> = []
    /// True once proposals came from the server for this account; a saved copy of them is then older.
    private var hasFetchedProposals = false
    private let recurringGeneration = RecurringGeneration()
    var shareFiling = ShareFiling.idle
    /// `recurringId` → rule `startDate` for expenses in the active period (drives first-occurrence highlight).
    private var recurringStartDatesById: [UUID: Date] = [:]
    /// Set by background writes that skipped the reload, so the list catches up once Loam is open.
    var changedInBackground = false
    /// Counts the reloads that got as far as rescheduling the recurring reminders.
    private var reloadReminderReschedules = 0
    private(set) lazy var stagedChanges = StagedExpenseChanges(store: self)
    /// Wallet corrections in flight. An edit waits for one so it starts from the corrected version.
    var walletCorrectionTasks: [UUID: Task<Bool, Error>] = [:]

    var repository: any ExpenseRepository { sync.makeExpenseRepository() }
    /// Whether to reach the server now. Demo storage is always reachable.
    var isUsableOnline: Bool { !sync.isEnabled() || sync.isOnline() }

    var hasLoadedPeriod: Bool { monthContent == .loaded }
    /// Whether Home shows its skeleton instead of the month.
    var isLoadingMonth: Bool { isLoading && monthContent == .waiting }
    /// Whether the month on screen may be out of date while a fetch is under way.
    var isUpdatingShownMonth: Bool { isLoading && monthContent != .waiting }

    var pendingAcceptanceExpenses: [ExpenseRecord] {
        guard let currentUserId else { return [] }
        return expenses.filter { $0.isPendingAcceptance(for: currentUserId) }
    }

    /// A change waiting on Undo or still saving, which leaving Loam must not lose.
    var hasUnsavedChanges: Bool { !stagedChanges.isEmpty }

    /// Saves every change still waiting on Undo and waits for every save in flight.
    func settleStagedChanges() async { await stagedChanges.settleAll() }

    // MARK: Month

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
        lastPeriodChangeDirection = newPeriod.anchorDate > period.anchorDate ? 1 : -1
        period = newPeriod
        refreshID = UUID()
        monthContent = .waiting
        isLoading = true
        return true
    }

    /// Moves Home to the month of `date` when a saved expense landed outside the month on screen.
    func revealMonth(containing date: Date, userId: UUID?) async {
        await setPeriod(DatePeriod(from: date), userId: userId)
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
        monthContent = .waiting
        await refresh(userId: userId)
    }

    // MARK: Loading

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
        if hasLoadedPeriod, currentUserId == userId {
            await refreshIfChangedInBackground(userId: userId)
        } else {
            await refresh(userId: userId)
        }
    }

    func refresh(userId: UUID?) async {
        let requestID = UUID()
        refreshID = requestID
        changedInBackground = false
        let sameAccount = currentUserId == userId
        switchAccount(to: userId)
        guard let userId else {
            isLoading = false
            ExpenseSpotlight.removeAll()
            await RecurringExpenseNotifier.shared.clearAll()
            return
        }

        isLoading = true
        lastError = nil
        // Before anything waits on the network.
        showSavedMonth(userId: userId)
        // Changes made offline go first, so the fetch below already includes them.
        await sync.flush(userId: userId)

        var load = MonthLoad.failed
        do {
            try ensureCurrent(requestID)
            load = try await loadMonth(userId: userId, sameAccount: sameAccount, requestID: requestID)
            if load == .savedCopy {
                await loadPreviousMonth(userId: userId, online: false, requestID: requestID)
            } else {
                try await loadRest(after: load, userId: userId, requestID: requestID)
            }
        } catch {
            // Superseded: the newer refresh finishes the job.
        }
        guard refreshID == requestID else { return }
        // Leaving Expenses mid-load cancels the later requests (proposals, say), which would otherwise be skipped for good.
        if load != .failed, !Task.isCancelled { monthContent = .loaded }
        isLoading = false
        onExpensesReloaded?()
    }

    private func ensureCurrent(_ requestID: UUID) throws {
        if refreshID != requestID { throw Superseded() }
    }

    /// Nothing of one account may stay on screen, wait on Undo or stand in for last month under another.
    private func switchAccount(to userId: UUID?) {
        guard userId == nil || userId != currentUserId else { return }
        stagedChanges.removeAll()
        previousMonth = nil
        monthContent = .waiting
        hasFetchedProposals = false
        // Before the first load there can only be expenses this account opened from outside Home.
        if currentUserId != nil || userId == nil {
            expenses = []
            pendingProposals = []
            proposalExpenses = []
            detachedExpenses = []
            failingRecurringRules = []
            recurringStartDatesById = [:]
            summary = .zero(currency: AppPreferences.defaultCurrencyCode)
        }
        currentUserId = userId
        isSignedOut = userId == nil
    }

    private func loadMonth(userId: UUID, sameAccount: Bool, requestID: UUID) async throws -> MonthLoad {
        guard isUsableOnline else {
            showSavedCopy(userId: userId, sameAccount: sameAccount)
            return .savedCopy
        }
        do {
            let fetched = try await fetchMonth(userId: userId, requestID: requestID)
            expenses = overlay(fetched, userId: userId, period: period)
            recomputeSummary()
            // A total still missing another currency's rate waits for it below.
            if monthContent != .loaded { monthContent = summary.unconvertedCount == 0 ? .rows : .waiting }
            let startDates = await loadRecurringStartDates(for: fetched)
            try ensureCurrent(requestID)
            recurringStartDatesById = startDates
            lastError = nil
            return .server
        } catch {
            try ensureCurrent(requestID)
            let isOffline = sync.isEnabled() && Connectivity.isOfflineError(error)
            if isOffline || !hasLoadedPeriod { showSavedCopy(userId: userId, sameAccount: sameAccount) }
            if isOffline { return .savedCopy }
            lastError = UserFacingError.message(for: error)
            return .failed
        }
    }

    /// Usually nothing is due, so the month is fetched while recurring expenses are added,
    /// and fetched again only if that may have changed it.
    private func fetchMonth(userId: UUID, requestID: UUID) async throws -> [ExpenseRecord] {
        let repository = repository
        let period = period
        async let alongside = repository.fetchExpenses(for: userId, in: period)
        let mayHaveAdded = try await recurringGeneration.run(for: userId, in: repository)
        try ensureCurrent(requestID)
        let fetched = mayHaveAdded
            ? try await repository.fetchExpenses(for: userId, in: period)
            : try await alongside
        try ensureCurrent(requestID)
        return fetched
    }

    /// Everything that can follow the month's rows: rates, last month, reminders and suggestions.
    private func loadRest(after load: MonthLoad, userId: UUID, requestID: UUID) async throws {
        // Other currencies convert at their day's rate, which may need downloading first.
        await ExchangeRateStore.shared.ensureRates(for: period)
        try ensureCurrent(requestID)
        recomputeSummary()
        if load == .server, monthContent == .waiting { monthContent = .rows }

        // Independent of each other, so all are requested before any is applied.
        let repository = repository
        async let previousMonthLoad: Void = loadPreviousMonth(userId: userId, online: true, requestID: requestID)
        async let rulesLoad = repository.fetchActiveRecurringRules(for: userId)
        async let proposalsLoad = repository.fetchPendingProposals(for: userId)

        if let rules = try? await rulesLoad {
            try ensureCurrent(requestID)
            failingRecurringRules = rules.filter { $0.generationFailure != nil }
            await RecurringExpenseNotifier.shared.reschedule(rules: rules, userId: userId)
            reloadReminderReschedules += 1
        }
        let proposals = try? await proposalsLoad
        try ensureCurrent(requestID)
        // A failed fetch keeps what is already there, rather than saving a copy without any.
        if let proposals { showProposals(proposals) }
        let forProposals = await fetchProposalExpenses()
        try ensureCurrent(requestID)
        proposalExpenses = overlay(forProposals, userId: userId)
        let detached = await fetchDetachedExpenses(userId: userId)
        try ensureCurrent(requestID)
        detachedExpenses = overlay(detached, userId: userId)
        updateSpotlightForDetached(userId: userId)
        await previousMonthLoad
        try ensureCurrent(requestID)
        // Without the month from the server there is nothing new to keep, and saving an empty
        // list for a month never loaded would show it as empty next time.
        if load == .server {
            saveCopy(userId: userId, holdsServerRows: true)
        } else if hasLoadedPeriod, sync.isEnabled() {
            // The saved rows already hold every confirmed write, which the ones on screen may not.
            OfflineSnapshot.update(period, userId: userId) {
                $0.proposals = pendingProposals
                $0.proposalExpenses = proposalExpenses
            }
        }
        scheduleShareFiling(userId: userId)
    }

    private func showProposals(_ proposals: [ExpenseEditProposal]) {
        hasFetchedProposals = true
        pendingProposals = proposals
    }

    func removeProposals(where isAnswered: (ExpenseEditProposal) -> Bool, userId: UUID) {
        pendingProposals.removeAll(where: isAnswered)
        // Saved now, or a reload that loses its connection would bring them back from the copy.
        if sync.isEnabled() { OfflineSnapshot.update(period, userId: userId) { $0.proposals.removeAll(where: isAnswered) } }
    }

    /// The expenses pending suggestions are about that the month doesn't hold.
    private func fetchProposalExpenses() async -> [ExpenseRecord] {
        let missingIds = Set(pendingProposals.map(\.expenseId)).subtracting(expenses.map(\.id))
        guard !missingIds.isEmpty else { return [] }
        // A failed lookup keeps the ones already there, so their suggestions don't disappear.
        return (try? await repository.fetchExpenses(ids: Array(missingIds)))
            ?? proposalExpenses.filter { missingIds.contains($0.id) }
    }

    private func fetchDetachedExpenses(userId: UUID) async -> [ExpenseRecord] {
        let ids = Set(detachedExpenses.map(\.id)).subtracting(expenses.map(\.id)).subtracting(proposalExpenses.map(\.id))
        guard !ids.isEmpty else { return [] }
        guard let fetched = try? await repository.fetchExpenses(ids: Array(ids)) else { return detachedExpenses }
        return fetched.filter { $0.shareRecord(for: userId) != nil }
    }

    /// One lookup per rule, all in flight at once instead of one round trip after another.
    private func loadRecurringStartDates(for expenses: [ExpenseRecord]) async -> [UUID: Date] {
        let repository = repository
        return await withTaskGroup(of: (UUID, Date)?.self) { group in
            for id in Set(expenses.compactMap(\.recurringId)) {
                group.addTask { (try? await repository.fetchRecurringRule(id: id)).map { (id, $0.startDate) } }
            }
            return await group.reduce(into: [:]) { dates, entry in
                if let entry { dates[entry.0] = entry.1 }
            }
        }
    }
}

// MARK: What is on screen

extension ExpenseStore {
    /// Every list an expense can be shown from, the freshest first.
    private static let lists: [ReferenceWritableKeyPath<ExpenseStore, [ExpenseRecord]>] = [\.expenses, \.proposalExpenses, \.detachedExpenses]

    /// Rows as people should see them: with changes waiting to sync on top, then ones waiting on Undo.
    /// Only a list of a whole `period` gains expenses added there meanwhile.
    private func overlay(_ rows: [ExpenseRecord], userId: UUID, period: DatePeriod? = nil) -> [ExpenseRecord] {
        let waiting = sync.isEnabled() ? sync.pendingChanges(for: userId) : []
        return stagedChanges.apply(to: PendingChange.apply(waiting, to: rows, userId: userId, period: period, addsMissing: period != nil))
    }

    /// Puts changes waiting on Undo on top of every list.
    func showStagedChanges() {
        for list in Self.lists { self[keyPath: list] = stagedChanges.apply(to: self[keyPath: list]) }
        recomputeSummary()
    }

    func stagedChangesDidChange() { searchRevision += 1 }

    /// Shows an expense as it was before a change that was undone.
    func putBack(_ change: StagedExpenseChanges.Change, userId: UUID) {
        let original = change.original
        switch change.kind {
        case let .delete(index?, month):
            // Another month may be on screen by now; the next refresh finds it there.
            if month == period { expenses.insert(original, at: min(index, expenses.count)) }
        case .delete(nil, _): detachedExpenses.append(original)
        case .save: updateLoaded(original.id) { $0 = original }
        }
        guard currentUserId == userId else { return }
        recomputeSummary()
        // A refresh while Undo was showing may have taken the expense out of Search.
        updateSpotlightIndex()
        updateSpotlightForDetached(userId: userId)
    }

    /// Shows a change that was sent or kept on the device, in every list and in the copies on the device.
    func show(_ change: PendingChange, userId: UUID) {
        // Before the first rows of a month arrive, `expenses` can still hold another month's.
        if monthContent == .waiting { expenses = expenses.filter { period.contains($0.spentAt) } }
        expenses = PendingChange.apply([change], to: expenses, userId: userId, period: period)
        proposalExpenses = PendingChange.apply([change], to: proposalExpenses, userId: userId, period: nil, addsMissing: false)
        detachedExpenses = PendingChange.apply([change], to: detachedExpenses, userId: userId, period: nil, addsMissing: false)
        // A change can land in last month too (an expense dated then), which the comparison counts.
        if let previous = previousMonth {
            previousMonth?.expenses = PendingChange.apply([change], to: previous.expenses, userId: userId, period: previous.period)
            indexPreviousMonth(userId: userId)
        }
        listsDidChange(userId: userId)
    }

    /// Changes one expense wherever it is loaded.
    func updateLoaded(_ id: UUID, _ change: (inout ExpenseRecord) -> Void) {
        for list in Self.lists {
            if let index = self[keyPath: list].firstIndex(where: { $0.id == id }) { change(&self[keyPath: list][index]) }
        }
        recomputeSummary()
    }

    func listsDidChange(userId: UUID) {
        recomputeSummary()
        searchRevision += 1
        saveCopy(userId: userId)
        updateSpotlightForDetached(userId: userId)
    }

    /// Recomputes totals for the loaded month, e.g. after the default currency or the rates change.
    func recomputeSummary() {
        guard let userId = currentUserId else { return }
        summary = Self.makeSummary(expenses: expenses, userId: userId, rates: ExchangeRateStore.shared.rates)
    }

    private func updateSpendComparison(now: Date = Date()) {
        guard let userId = currentUserId, let previousMonth, let window = period.comparisonWindow(now: now),
              previousMonth.period == window.previousPeriod else {
            spendComparison = nil
            return
        }
        spendComparison = Self.makeSpendComparison(
            current: expenses, previous: previousMonth.expenses, window: window, userId: userId, rates: ExchangeRateStore.shared.rates
        )
    }

    /// Loads the month before the active one for `spendComparison`: from the server when online (saving
    /// a copy for offline use), otherwise its saved copy. Fails quietly, since the comparison then just stays hidden.
    private func loadPreviousMonth(userId: UUID, online: Bool, requestID: UUID) async {
        guard let month = period.comparisonWindow()?.previousPeriod else {
            previousMonth = nil
            updateSpendComparison()
            return
        }
        var loaded: [ExpenseRecord]?
        if online {
            loaded = try? await repository.fetchExpenses(for: userId, in: month)
            await ExchangeRateStore.shared.ensureRates(for: month)
        }
        // The month or account may have changed while this loaded.
        guard refreshID == requestID else { return }
        let saved = OfflineSnapshot.load(month, userId: userId)
        if let loaded, sync.isEnabled() {
            OfflineSnapshot(
                expenses: loaded, proposals: saved?.proposals ?? pendingProposals, proposalExpenses: saved?.proposalExpenses ?? proposalExpenses
            ).save(month, userId: userId)
        }
        previousMonth = (loaded ?? saved?.expenses).map { (period: month, expenses: overlay($0, userId: userId, period: month)) }
        indexPreviousMonth(userId: userId)
        updateSpendComparison()
    }

    // MARK: Copies on the device

    /// Shows the month as saved on the device while the server is asked for it. Requests waiting
    /// for an answer are left out until then, since answering accepts the server's current amount.
    private func showSavedMonth(userId: UUID) {
        guard monthContent == .waiting, sync.isEnabled(), let saved = OfflineSnapshot.load(period, userId: userId),
              // Its days were read in another time zone, so they could show a day off.
              saved.timeZone == nil || saved.timeZone == AppPreferences.timeZone.identifier
        else { return }
        expenses = overlay(saved.expenses, userId: userId, period: period).filter { !$0.isPendingAcceptance(for: userId) }
        if !hasFetchedProposals { showSavedProposals(saved, userId: userId) }
        recomputeSummary()
        // As with the fetched month, a total missing a currency's rate isn't shown yet.
        if summary.unconvertedCount == 0 { monthContent = .rows }
    }

    /// The month as last loaded, with what was changed offline on top.
    private func showSavedCopy(userId: UUID, sameAccount: Bool) {
        let saved = OfflineSnapshot.load(period, userId: userId)
        // A month never loaded before keeps whatever of it is already on screen.
        let fallback = sameAccount ? expenses.filter { period.contains($0.spentAt) } : []
        expenses = overlay(saved?.expenses ?? fallback, userId: userId, period: period)
        if let saved { showSavedProposals(saved, userId: userId) }
        detachedExpenses = overlay(detachedExpenses, userId: userId)
        recomputeSummary()
        if monthContent == .waiting { monthContent = .rows }
        lastError = nil
        updateSpotlightIndex()
    }

    private func showSavedProposals(_ saved: OfflineSnapshot, userId: UUID) {
        pendingProposals = saved.proposals
        proposalExpenses = overlay(saved.proposalExpenses, userId: userId)
    }

    private func saveCopy(userId: UUID, holdsServerRows: Bool = false) {
        // Until this month's rows are in, the ones in memory can be another month's.
        guard sync.isEnabled(), currentUserId == userId, monthContent != .waiting else { return }
        var snapshot = OfflineSnapshot(expenses: expenses, proposals: pendingProposals, proposalExpenses: proposalExpenses)
        // Rows shown from the saved copy leave out requests waiting for an answer, which must stay saved.
        if !holdsServerRows, !hasLoadedPeriod, let saved = OfflineSnapshot.load(period, userId: userId) {
            let shown = Set(snapshot.expenses.map(\.id))
            snapshot.expenses += saved.expenses.filter { $0.isPendingAcceptance(for: userId) && !shown.contains($0.id) }
        }
        snapshot.save(period, userId: userId)
        ExpenseSpotlight.replace(expenses, userId: userId, period: period)
    }

    /// Keeps Search's entries for expenses opened from outside the loaded months in step with their edits.
    private func updateSpotlightForDetached(userId: UUID) {
        guard sync.isEnabled(), currentUserId == userId else { return }
        // One that is gone, or no longer listable, leaves Search too, unless a loaded month still holds it.
        let listed = Set(ExpenseSpotlight.indexable(detachedExpenses, userId: userId).map(\.id))
        let loaded = Set(expenses.map(\.id)).union(previousMonth?.expenses.map(\.id) ?? [])
        // One waiting on Undo keeps its entry; the accepted delete removes it.
        let staged = stagedChanges.ids
        ExpenseSpotlight.remove(expenseIds: spotlightDetachedIds.subtracting(listed).subtracting(loaded).subtracting(staged))
        spotlightDetachedIds = listed.union(spotlightDetachedIds.intersection(staged))
        ExpenseSpotlight.update(detachedExpenses, userId: userId)
    }

    /// Lists the loaded months in iPhone Search again, such as after the app lock is turned off.
    func updateSpotlightIndex() {
        guard let userId = currentUserId, sync.isEnabled() else { return }
        // Until this month's rows are in, the ones in memory can be another month's.
        if monthContent != .waiting { ExpenseSpotlight.replace(expenses, userId: userId, period: period) }
        indexPreviousMonth(userId: userId)
    }

    private func indexPreviousMonth(userId: UUID) {
        guard sync.isEnabled(), let previousMonth else { return }
        ExpenseSpotlight.replace(previousMonth.expenses, userId: userId, period: previousMonth.period)
    }
}

// MARK: Single expenses

extension ExpenseStore {
    func expense(forProposal proposal: ExpenseEditProposal) -> ExpenseRecord? {
        knownExpense(id: proposal.expenseId)
    }

    /// The freshest loaded copy of an expense, wherever it was loaded from.
    func knownExpense(id: UUID) -> ExpenseRecord? {
        Self.lists.lazy.compactMap { list in self[keyPath: list].first { $0.id == id } }.first
    }

    private func setDetached(_ expense: ExpenseRecord) {
        detachedExpenses.removeAll { $0.id == expense.id }
        detachedExpenses.append(expense)
    }

    /// Used by Activity after an event is selected; a missing row is expected for deleted/inaccessible history.
    func fetchExpense(id: UUID, userId: UUID) async -> ExpenseRecord? {
        if case .delete? = stagedChanges[id]?.kind { return nil }
        if let cached = expenses.first(where: { $0.id == id }) { return cached }
        let fetched = try? await repository.fetchExpenses(ids: [id]).first { $0.shareRecord(for: userId) != nil }
        guard let shown = stagedChanges.apply(to: fetched.map { [$0] } ?? []).first else {
            detachedExpenses.removeAll { $0.id == id }
            return nil
        }
        if isOpen(for: userId) { setDetached(shown) }
        return shown
    }

    /// Opens the notified charge if it has been generated, or the latest earlier
    /// occurrence, whose details also show the recurrence schedule.
    func fetchRecurringExpense(for reminder: NotificationRoute.RecurringReminder, userId: UUID) async -> ExpenseRecord? {
        do {
            guard let fetched = try await repository.fetchLatestRecurringExpense(
                recurringId: reminder.ruleId, through: reminder.chargeDay, for: userId
            ), !Task.isCancelled, let shown = stagedChanges.apply(to: [fetched]).first else { return nil }
            if currentUserId == userId { setDetached(shown) }
            return shown
        } catch {
            guard currentUserId == userId, !Task.isCancelled else { return nil }
            return (expenses + detachedExpenses).filter {
                $0.recurringId == reminder.ruleId && $0.createdBy == userId
                    && AppPreferences.calendar.startOfDay(for: $0.spentAt) <= reminder.chargeDay
            }.max { $0.spentAt < $1.spentAt }
        }
    }

    /// Loads expenses Activity refers to that aren't loaded yet (e.g. outside the
    /// active period), so their pending requests can be answered from there.
    func loadDetachedExpenses(ids: [UUID], userId: UUID) async {
        guard currentUserId == userId else { return }
        let missing = Set(ids.filter { knownExpense(id: $0) == nil })
        guard !missing.isEmpty, let fetched = try? await repository.fetchExpenses(ids: Array(missing)),
              currentUserId == userId else { return }
        detachedExpenses += stagedChanges.apply(to: fetched).filter { $0.shareRecord(for: userId) != nil && knownExpense(id: $0.id) == nil }
    }

    /// Reloads one expense and the pending proposals so its detail screen shows
    /// answers and suggestions that arrived since the last full refresh.
    func reloadForDetail(expenseId: UUID, userId: UUID) async {
        guard currentUserId == userId else { return }
        if let proposals = try? await repository.fetchPendingProposals(for: userId), currentUserId == userId {
            showProposals(proposals)
            let forProposals = await fetchProposalExpenses()
            guard currentUserId == userId else { return }
            proposalExpenses = stagedChanges.apply(to: forProposals)
        }
        // A change waiting on Undo stays as shown until it is saved.
        guard stagedChanges[expenseId] == nil,
              let rows = try? await repository.fetchExpenses(ids: [expenseId]),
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
        guard let fetched = overlay([server], userId: userId).first else { return }
        if knownExpense(id: expenseId) == nil { detachedExpenses.append(fetched) }
        updateLoaded(expenseId) { $0 = fetched }
        updateSpotlightForDetached(userId: userId)
    }

    /// Pending proposals for one expense that this user can see: their own, or
    /// every proposal when they own the expense.
    func visibleProposals(forExpense expenseId: UUID, userId: UUID) -> [ExpenseEditProposal] {
        let isOwner = knownExpense(id: expenseId)?.createdBy == userId
        return pendingProposals
            .filter { $0.expenseId == expenseId && $0.status == .pending && (isOwner || $0.proposedBy == userId) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func incomingProposals(for userId: UUID) -> [ExpenseEditProposal] {
        pendingProposals.filter { $0.status == .pending && expense(forProposal: $0)?.createdBy == userId }
    }

    /// Searches the signed-in account's expenses across all months. Staged (not yet saved)
    /// deletes and edits are applied so results match what Home shows.
    func search(_ query: String, userId: UUID?) async -> [ExpenseRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let userId, trimmed.count >= 2 else { return [] }
        do {
            let found = try await repository.searchExpenses(matching: trimmed, for: userId, limit: 50)
            return stagedChanges.apply(to: found).filter { !$0.isPendingAcceptance(for: userId) }
        } catch {
            lastError = UserFacingError.message(for: error)
            return []
        }
    }
}

// MARK: Writing

extension ExpenseStore {
    /// Sends a change, or keeps it on the device when it can't go now, and shows it. True when the server has it.
    func submit(_ change: PendingChange, userId: UUID, failureEvent: String, timeout: Duration? = nil) async throws -> Bool {
        let delivery = try await sync.submit(change, userId: userId, failureEvent: failureEvent, timeout: timeout)
        if delivery != .sent, currentUserId == userId { show(change, userId: userId) }
        switch delivery {
        case .sent: return true
        case .kept: break
        // Online, it only waited its turn; send it with the earlier change now.
        case .behindEarlier: await flushAndRefresh(userId: userId)
        case .slow: Task { await flushAndRefresh(userId: userId) }
        }
        return false
    }

    private func flushAndRefresh(userId: UUID) async {
        await sync.flush(userId: userId)
        await refreshUnlessSwitched(userId: userId)
    }

    /// A store that has loaded nothing yet, as in a Siri launch, can load this account.
    /// One that has moved on to another account, or signed out, stays there.
    func isOpen(for userId: UUID) -> Bool {
        currentUserId == userId || (currentUserId == nil && !isSignedOut)
    }

    /// The reload after a write, during which the member may have signed out.
    func refreshUnlessSwitched(userId: UUID) async {
        if isOpen(for: userId) { await refresh(userId: userId) }
    }

    /// Shows an expense the server has just saved and reloads behind it, so Save doesn't wait for
    /// the reload, which also adds whatever occurrences a new recurring rule already owes.
    func showSaved(_ change: PendingChange, userId: UUID) async {
        guard currentUserId == userId else { return await refreshUnlessSwitched(userId: userId) }
        // A load already running may have read the month before this was saved.
        refreshID = UUID()
        if case let .saveExpense(_, _, rule?) = change { recurringStartDatesById[rule.id] = rule.startDate }
        show(change, userId: userId)
        // Balances are worked out by the server, so they are out of date from now on.
        onExpensesReloaded?()
        Task { await refreshUnlessSwitched(userId: userId) }
    }

    // MARK: Recurring

    /// Adds recurring expenses that came due, without reloading the month on screen.
    func materializeDueRecurring(userId: UUID) async throws {
        _ = try await recurringGeneration.run(for: userId, in: repository)
    }

    func rescheduleRecurringReminders(userId: UUID) async {
        guard let active = try? await repository.fetchActiveRecurringRules(for: userId) else { return }
        await RecurringExpenseNotifier.shared.reschedule(rules: active, userId: userId)
    }

    func fetchRecurringRule(for expense: ExpenseRecord) async -> RecurringRuleRecord? {
        guard let recurringId = expense.recurringId else { return nil }
        return try? await repository.fetchRecurringRule(id: recurringId)
    }

    /// True only for the seed occurrence of a recurring series (`spentAt` on the rule's `startDate`).
    func isInitialRecurringOccurrence(_ expense: ExpenseRecord) -> Bool {
        guard let startDate = expense.recurringId.flatMap({ recurringStartDatesById[$0] }) else { return false }
        return AppPreferences.calendar.isDate(expense.spentAt, inSameDayAs: startDate)
    }
}
