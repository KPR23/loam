// swiftlint:disable file_length - Older than the limit.
import Foundation
import UIKit

@MainActor
final class ExpenseStore: ObservableObject { // swiftlint:disable:this type_body_length - Older than the limit.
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

    /// A change shown with Undo.
    private struct StagedChange {
        enum Kind {
            /// `index` is where it sat in `expenses` of `period`, to put it back on Undo; nil for one from outside it.
            case delete(index: Int?, period: DatePeriod)
            case save(ExpenseRecord)
        }

        let kind: Kind
        let original: ExpenseRecord
        let failureMessage: String
        /// Writes the change; the refresh after it is the store's.
        let persist: @MainActor () async throws -> Void
        var isCommitting = false
    }

    /// What an edit changes. The rest stays as last known, not as it was when the screen opened.
    enum Edit {
        case details(ExpenseDraft)
        case split(ExpenseDraft.Split, items: [ExpenseItemRecord])

        fileprivate func apply(to expense: inout ExpenseRecord) {
            switch self {
            case let .details(draft): expense.apply(draft)
            case let .split(split, items): expense.apply(split, items: items)
            }
        }

        fileprivate var failureEvent: String {
            switch self {
            case .details: "expense.update_failed"
            case .split: "expense.split_setup_failed"
            }
        }

        fileprivate func message(for original: ExpenseRecord) -> String {
            switch self {
            case .details: String(localized: "Expense updated")
            case .split where original.isShared: String(localized: "Split updated")
            case .split: String(localized: "Expense split")
            }
        }

        fileprivate func failureMessage(for expense: ExpenseRecord) -> String {
            switch self {
            case .details: String(localized: "Couldn't save your changes to \u{201C}\(expense.displayTitle)\u{201D}.")
            case .split: String(localized: "Couldn't save the split for \u{201C}\(expense.displayTitle)\u{201D}.")
            }
        }
    }

    private var currentUserId: UUID?
    /// Tells a store that was signed out from one that has loaded nothing yet; neither has a `currentUserId`.
    private var isSignedOut = false
    private var refreshID: UUID?
    /// The month before `period`, loaded only to compare against.
    private var previousMonth: (period: DatePeriod, expenses: [ExpenseRecord])?
    /// The detached expenses Search lists, to drop the ones a later load no longer returns.
    private var spotlightDetachedIds: Set<UUID> = []
    /// True once proposals came from the server for this account; a saved copy of them is then older.
    private var hasFetchedProposals = false
    /// Recurring generations started and still running, so `refresh` can tell when another one overlapped its own.
    private var startedGenerations = 0
    private var runningGenerations = 0
    private var isFilingShares = false
    /// A refresh asked for filing while a pass was running; one more pass follows it.
    private var needsAnotherFilingPass = false
    /// `recurringId` → rule `startDate` for expenses in the active period (drives first-occurrence highlight).
    private var recurringStartDatesById: [UUID: Date] = [:]
    /// Set by background writes that skipped the reload, so the list catches up once Loam is open.
    private var changedInBackground = false
    /// Counts the reloads that got as far as rescheduling the recurring reminders.
    private var reloadReminderReschedules = 0
    /// Changes shown with Undo, keyed by expense. Nothing reaches the backend until
    /// their toast goes away, so an undone change never notifies anyone.
    private var stagedChanges: [UUID: StagedChange] = [:] {
        didSet { searchRevision += 1 }
    }
    /// Saves in flight, so the next change to the same expense waits for its version.
    private var commitTasks: [UUID: Task<Void, Never>] = [:]
    /// Wallet corrections in flight. An edit waits for one so it starts from the corrected version.
    private var walletCorrectionTasks: [UUID: Task<Bool, Error>] = [:]

    private var repository: any ExpenseRepository { sync.makeExpenseRepository() }
    /// Whether to reach the server now. Demo storage is always reachable.
    private var isUsableOnline: Bool { !sync.isEnabled() || sync.isOnline() }

    var hasLoadedPeriod: Bool { monthContent == .loaded }
    /// Whether Home shows its skeleton instead of the month.
    var isLoadingMonth: Bool { isLoading && monthContent == .waiting }
    /// Whether the month on screen may be out of date while a fetch is under way.
    var isUpdatingShownMonth: Bool { isLoading && monthContent != .waiting }

    var pendingAcceptanceExpenses: [ExpenseRecord] {
        guard let currentUserId else { return [] }
        return expenses.filter { $0.isPendingAcceptance(for: currentUserId) }
    }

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
        stagedChanges = [:]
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
        let overlapsEarlier = runningGenerations > 0
        let startedBefore = startedGenerations
        async let alongside = repository.fetchExpenses(for: userId, in: period)
        let created = try await generateDueRecurring(userId: userId)
        try ensureCurrent(requestID)
        // Another generation running at the same time may have created the rows this one didn't count.
        // This one returns only after those are saved, so fetching again now includes them.
        let overlapped = overlapsEarlier || startedGenerations > startedBefore + 1
        let fetched = created > 0 || overlapped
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

    // MARK: What is on screen

    /// Every list an expense can be shown from, the freshest first.
    private static let lists: [ReferenceWritableKeyPath<ExpenseStore, [ExpenseRecord]>] = [\.expenses, \.proposalExpenses, \.detachedExpenses]

    /// Rows as people should see them: with changes waiting to sync on top, then ones waiting on Undo.
    /// Only a list of a whole `period` gains expenses added there meanwhile.
    private func overlay(_ rows: [ExpenseRecord], userId: UUID, period: DatePeriod? = nil) -> [ExpenseRecord] {
        let waiting = sync.isEnabled() ? sync.pendingChanges(for: userId) : []
        return withStagedChanges(PendingChange.apply(waiting, to: rows, userId: userId, period: period, addsMissing: period != nil))
    }

    private func withStagedChanges(_ rows: [ExpenseRecord]) -> [ExpenseRecord] {
        rows.compactMap { expense in
            switch stagedChanges[expense.id]?.kind {
            case .delete: nil
            case let .save(updated): updated
            case nil: expense
            }
        }
    }

    /// Shows a change that was sent or kept on the device, in every list and in the copies on the device.
    private func show(_ change: PendingChange, userId: UUID) {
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
    private func updateLoaded(_ id: UUID, _ change: (inout ExpenseRecord) -> Void) {
        for list in Self.lists {
            if let index = self[keyPath: list].firstIndex(where: { $0.id == id }) { change(&self[keyPath: list][index]) }
        }
        recomputeSummary()
    }

    private func listsDidChange(userId: UUID) {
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
        let staged = Set(stagedChanges.keys)
        ExpenseSpotlight.remove(expenseIds: spotlightDetachedIds.subtracting(listed).subtracting(loaded).subtracting(staged))
        spotlightDetachedIds = listed.union(spotlightDetachedIds.intersection(staged))
        ExpenseSpotlight.update(detachedExpenses, userId: userId)
    }

    /// Lists the loaded months in iPhone Search again, such as after its switch is turned on.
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

    // MARK: Single expenses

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
        guard let shown = withStagedChanges(fetched.map { [$0] } ?? []).first else {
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
            ), !Task.isCancelled, let shown = withStagedChanges([fetched]).first else { return nil }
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
        detachedExpenses += withStagedChanges(fetched).filter { $0.shareRecord(for: userId) != nil && knownExpense(id: $0.id) == nil }
    }

    /// Reloads one expense and the pending proposals so its detail screen shows
    /// answers and suggestions that arrived since the last full refresh.
    func reloadForDetail(expenseId: UUID, userId: UUID) async {
        guard currentUserId == userId else { return }
        if let proposals = try? await repository.fetchPendingProposals(for: userId), currentUserId == userId {
            showProposals(proposals)
            let forProposals = await fetchProposalExpenses()
            guard currentUserId == userId else { return }
            proposalExpenses = withStagedChanges(forProposals)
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
            return withStagedChanges(found).filter { !$0.isPendingAcceptance(for: userId) }
        } catch {
            lastError = UserFacingError.message(for: error)
            return []
        }
    }

    // MARK: Writing

    /// Sends a change, or keeps it on the device when it can't go now, and shows it. True when the server has it.
    private func submit(_ change: PendingChange, userId: UUID, failureEvent: String, timeout: Duration? = nil) async throws -> Bool {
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

    /// Returns the new expense's id, so a notification can offer to undo it. `reloads: false`
    /// skips reloading the list, for background work that has only a few seconds to run.
    @discardableResult
    func add(
        _ draft: ExpenseDraft, userId: UUID, recurring: RecurringRuleRecord? = nil, reloads: Bool = true, source: ExpenseSource = .app
    ) async throws -> UUID {
        var expense = ExpenseRecord(draft, createdBy: userId)
        let rule = recurring?.repeating(expense)
        expense.recurringId = rule?.id
        let change = PendingChange.saveExpense(expense, isNew: true, rule: rule)
        let failureEvent = expense.isShared ? "expense.shared_create_failed" : "expense.personal_create_failed"
        let isSent = try await submit(change, userId: userId, failureEvent: failureEvent, timeout: createTimeout)

        Telemetry.capture(.expenseCreated(shared: expense.isShared, recurring: rule != nil, participantCount: expense.shares.count, source: source))
        Telemetry.captureExpenseCreated(shared: expense.isShared, source: source)
        ReviewPrompt.standard.record(.expenseSaved)
        if expense.isShared {
            RecentSplitPartners.record(expense.participants(besides: userId), for: userId)
        } else if source != .applePay {
            // A Wallet payment's category is a guess; only what the member chose teaches the next one.
            MerchantCategoryMemory.standard.remember(expense.spendCategory, for: expense.merchant, userId: userId)
        }
        if !reloads { changedInBackground = true }
        guard isSent else { return expense.id }

        if expense.isShared { await recordActivity(.shared, expense: expense, userId: userId, recipients: expense.participants(besides: userId)) }
        if reloads {
            await showSaved(change, userId: userId)
        } else {
            if currentUserId == userId, UIApplication.shared.applicationState == .active { show(change, userId: userId) }
            if rule != nil { try await materializeDueRecurring(userId: userId) }
        }
        return expense.id
    }

    /// Shows an expense the server has just saved and reloads behind it, so Save doesn't wait for
    /// the reload, which also adds whatever occurrences a new recurring rule already owes.
    private func showSaved(_ change: PendingChange, userId: UUID) async {
        guard currentUserId == userId else { return await refreshUnlessSwitched(userId: userId) }
        // A load already running may have read the month before this was saved.
        refreshID = UUID()
        if case let .saveExpense(_, _, rule?) = change { recurringStartDatesById[rule.id] = rule.startDate }
        show(change, userId: userId)
        // Balances are worked out by the server, so they are out of date from now on.
        onExpensesReloaded?()
        Task { await refreshUnlessSwitched(userId: userId) }
    }

    func update(_ id: UUID, _ edit: Edit, userId: UUID, undoable: Bool = false) async throws {
        await settleStagedChange(for: id)
        _ = try? await walletCorrectionTasks[id]?.value
        guard let original = knownExpense(id: id), original.createdBy == userId else { throw ExpenseRepositoryError.notFound }
        guard !original.isRefunded else { throw ExpenseRepositoryError.isRefunded }
        var edited = original
        edit.apply(to: &edited)
        edited.updatedAt = Date()
        // Before Undo is offered, so the screen stays open when the amount changed under the split.
        try edited.validate()
        let updated = edited
        let target = DatePeriod(from: updated.spentAt)
        let movedMonth = DatePeriod(from: original.spentAt) != target
        if case .split = edit { RecentSplitPartners.record(updated.participants(besides: userId), for: userId) }

        let persist: @MainActor () async throws -> Void = { [self] in
            let isSent = try await submit(.saveExpense(updated, isNew: false, rule: nil), userId: userId, failureEvent: edit.failureEvent)
            // The next Apple Pay payment at this merchant goes to the category chosen here, unless
            // this is still Apple Intelligence's pick, which isn't the member's choice. Only once the
            // edit is kept: an undone or failed one leaves what the merchant had learned.
            if case .details = edit, updated.categoryCorrectedByAI != true {
                MerchantCategoryMemory.standard.remember(
                    updated.spendCategory, for: updated.merchant, userId: userId,
                    correction: updated.spendCategory != original.spendCategory
                )
            }
            guard isSent else { return }
            // An edit that moved months must also leave the old month's saved copy, or it shows twice.
            if movedMonth, sync.isEnabled() { OfflineSnapshot.apply(.deleteExpense(original, recurringMode: nil), userId: userId) }
            let participants = updated.participants(besides: userId)
            await recordActivity(.edited, expense: updated, userId: userId, recipients: participants)
            for removed in Set(original.participants(besides: userId)).subtracting(participants) {
                await recordActivity(.participantRemoved, expense: original, userId: userId, recipients: [removed])
            }
        }

        // Only a real date-month change needs an immediate persist + reveal. Editing a detached
        // expense (or one outside the loaded month) without changing its month still uses Undo.
        if undoable, !movedMonth {
            let change = StagedChange(kind: .save(updated), original: original, failureMessage: edit.failureMessage(for: updated), persist: persist)
            return stage(change, message: edit.message(for: original), userId: userId)
        }
        let periodAtStart = period
        try await persist()
        // Don't yank Home if the user already changed month while this save ran.
        if movedMonth, period == periodAtStart, isOpen(for: userId) { applyPeriod(target) }
        await refreshUnlessSwitched(userId: userId)
    }

    /// Marks or clears a merchant refund. Creator or payer. Balances drop the obligation; repayments stay.
    func markRefunded(id: UUID, refunded: Bool, userId: UUID) async {
        await settleStagedChange(for: id)
        guard var expense = knownExpense(id: id), expense.canMarkRefund(by: userId) else {
            lastError = UserFacingError.message(for: ExpenseRepositoryError.notFound)
            return
        }
        if expense.isRefunded == refunded { return }
        expense.refundedAt = refunded ? Date() : nil
        do {
            _ = try await submit(.markRefunded(expense, refunded: refunded), userId: userId, failureEvent: "expense.refund_failed")
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        await recordActivity(
            refunded ? .refunded : .refundUndone, expense: expense, userId: userId, recipients: expense.participants(besides: userId)
        )
        await refreshUnlessSwitched(userId: userId)
        LoamFeedback.success()
    }

    // MARK: Deleting

    func delete(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        await settleStagedChange(for: id)
        do {
            var expense = knownExpense(id: id)
            if expense == nil { expense = await fetchExpense(id: id, userId: userId) }
            guard let expense else { throw ExpenseRepositoryError.notFound }
            try await performDelete(expense, userId: userId, recurringMode: recurringMode)
            await refreshUnlessSwitched(userId: userId)
        } catch {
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
        let waiting = sync.isEnabled() ? sync.pendingChanges(for: userId) : []
        for case let .saveExpense(expense, _, _) in waiting.reversed() where expense.id == id {
            sync.enqueue(.deleteExpense(expense, recurringMode: nil), userId: userId, announce: false)
            forget(expense, userId: userId)
            return true
        }
        guard let expense = await fetchExpense(id: id, userId: userId) else { return false }
        do {
            try await performDelete(expense, userId: userId, recurringMode: nil)
            forget(expense, userId: userId)
            return true
        } catch {
            lastError = UserFacingError.message(for: error)
            return false
        }
    }

    /// Drops a deleted expense from the loaded lists and from the saved copy of its month, which
    /// may not be the month loaded. Otherwise an offline refresh would show it again.
    private func forget(_ expense: ExpenseRecord, userId: UUID) {
        changedInBackground = true
        ExpenseSpotlight.remove(expenseId: expense.id)
        let change = PendingChange.deleteExpense(expense, recurringMode: nil)
        if currentUserId == userId { show(change, userId: userId) }
        if sync.isEnabled() { OfflineSnapshot.apply(change, userId: userId) }
    }

    /// Hides the expense at once and deletes it when its Undo toast goes away.
    func deleteWithUndo(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        await settleStagedChange(for: id)
        guard let expense = knownExpense(id: id) else {
            return await delete(id: id, userId: userId, recurringMode: recurringMode)
        }
        stage(
            StagedChange(
                kind: .delete(index: expenses.firstIndex { $0.id == id }, period: period),
                original: expense,
                failureMessage: String(localized: "Couldn't delete \u{201C}\(expense.displayTitle)\u{201D}."),
                persist: { [self] in try await performDelete(expense, userId: userId, recurringMode: recurringMode) }
            ),
            message: recurringMode == .stopRecurring ? String(localized: "Expense deleted and stopped repeating") : String(localized: "Expense deleted"),
            userId: userId
        )
    }

    private func performDelete(_ expense: ExpenseRecord, userId: UUID, recurringMode: RecurringDeletionMode?) async throws {
        let isSent = try await submit(
            .deleteExpense(expense, recurringMode: recurringMode), userId: userId, failureEvent: "expense.delete_failed"
        )
        // Sent or saved to send: the expense may sit in a month that isn't loaded, so no reload would drop it.
        ExpenseSpotlight.remove(expenseId: expense.id)
        guard isSent else { return }
        await recordActivity(.deleted, expense: expense, userId: userId, recipients: expense.participants(besides: userId))
        if expense.isRecurring, recurringMode != nil { await rescheduleRecurringReminders(userId: userId) }
    }

    #if DEBUG
    /// Deletes expenses (and recurring rules) this user created. Shared rows created by others remain.
    func clearAllExpenses(userId: UUID) async {
        do {
            try await repository.deleteAllCreatedBy(userId)
            await refreshUnlessSwitched(userId: userId)
            if !expenses.isEmpty {
                lastError = String(localized: "Cleared expenses you created. \(expenses.count) shared expenses from others remain.")
            }
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }
    #endif

    // MARK: Undo

    private func stage(_ change: StagedChange, message: String, userId: UUID) {
        let id = change.original.id
        showStaged(change)
        ToastCenter.shared.show(.undoable(
            message,
            undo: { [weak self] in self?.undoStagedChange(id: id, userId: userId) },
            commit: { [weak self] in self?.commitStagedChange(id: id, userId: userId) }
        ))
    }

    private func showStaged(_ change: StagedChange) {
        stagedChanges[change.original.id] = change
        for list in Self.lists { self[keyPath: list] = withStagedChanges(self[keyPath: list]) }
        recomputeSummary()
    }

    private func undoStagedChange(id: UUID, userId: UUID) {
        guard let change = stagedChanges[id], !change.isCommitting else { return }
        stagedChanges[id] = nil
        switch change.kind {
        case let .delete(index?, month):
            // Another month may be on screen by now; the next refresh finds it there.
            if month == period { expenses.insert(change.original, at: min(index, expenses.count)) }
        case .delete(nil, _): detachedExpenses.append(change.original)
        case .save: updateLoaded(id) { $0 = change.original }
        }
        if currentUserId == userId {
            recomputeSummary()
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
            do { try await change.persist() } catch { failure = error }
            guard let self else { return }
            stagedChanges[id] = nil
            // Shows the expense as saved, or as it was when the save failed. A store
            // that has moved on to another account keeps that account's expenses.
            if currentUserId == userId { await refresh(userId: userId) }
            if let failure { offerRetry(change, after: failure, userId: userId) }
        }
        commitTasks[id] = task
        Task { [weak self] in
            await task.value
            if self?.commitTasks[id] == task { self?.commitTasks[id] = nil }
        }
    }

    /// The sheet is closed by now, so Retry keeps the change instead of losing it.
    private func offerRetry(_ change: StagedChange, after failure: Error, userId: UUID) {
        let id = change.original.id
        let reason = UserFacingError.message(for: failure) ?? UserFacingError.fallback
        ToastCenter.shared.showError("\(change.failureMessage) \(reason)", action: Toast.Action(title: String(localized: "Retry")) { [weak self] in
            guard let self, currentUserId == userId, stagedChanges[id] == nil else { return }
            showStaged(change)
            commitStagedChange(id: id, userId: userId)
        })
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

    // MARK: Apple Intelligence corrections

    /// Applies what Apple Intelligence found for an Apple Pay expense, once, while nobody has edited it.
    /// Returns false when the correction couldn't be sent and is worth trying again later; true once
    /// the server answered, whether it applied the correction or refused it.
    @discardableResult
    func correctWallet(id: UUID, userId: UUID, correction: WalletCorrection) async -> Bool {
        // The name and the category of one payment can be ready at the same time; they go one after another.
        while let running = walletCorrectionTasks[id] { _ = try? await running.value }
        guard stagedChanges[id] == nil, commitTasks[id] == nil,
              !sync.pendingChanges(for: userId).contains(where: { $0.expenseId == id }) else { return false }
        let repository = repository
        let task = Task {
            // Cleared before the task ends, so whoever waits for it finds it gone.
            defer { walletCorrectionTasks[id] = nil }
            return try await repository.correctWallet(id: id, userId: userId, correction: correction)
        }
        walletCorrectionTasks[id] = task
        guard let isCorrected = try? await task.value else { return false }
        guard isCorrected else { return true }

        changedInBackground = true
        guard currentUserId == userId else { return true }
        // Apply exactly what the correction saved, so an edit made next starts from its version
        // even when the app is in the background or offline. A copy that has moved on is left alone.
        if stagedChanges[id] == nil { updateLoaded(id) { $0.apply(correction) } }
        listsDidChange(userId: userId)
        return true
    }

    /// Puts back what Apple Intelligence changed. Returns false when the field has been changed since.
    @discardableResult
    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async -> Bool {
        await settleStagedChange(for: id)
        _ = try? await walletCorrectionTasks[id]?.value
        do {
            guard try await repository.revertWalletCorrection(id: id, userId: userId, field: field) else { return false }
        } catch {
            LoamErrorCapture.capture("expense.revert_ai_failed")
            lastError = UserFacingError.message(for: error)
            return false
        }
        await refreshUnlessSwitched(userId: userId)
        return true
    }

    // MARK: Shares and suggestions

    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async {
        await respondToShares(expenseIds: [expenseId], userId: userId, action: action)
    }

    /// Accepts or rejects multiple pending shares, refreshing once at the end.
    func respondToShares(expenseIds: [UUID], userId: UUID, action: ExpenseShareResponseAction) async {
        for id in expenseIds { await settleStagedChange(for: id) }
        var targets = expenseIds.compactMap { knownExpense(id: $0) }.filter { $0.isPendingAcceptance(for: userId) }
        guard !targets.isEmpty else { return }

        // Refreshing clears `lastError`, so the lookup warning is restored after it.
        var lookupWarning: String?
        // Trusting a creator also accepts everything else they are still waiting on you for,
        // including months other than the one on screen.
        if action == .acceptWithTrust {
            // Taken before the lookup, during which another month can replace what is loaded.
            let loaded = expenses + detachedExpenses
            do {
                targets += otherRequests(like: targets, in: loaded + (try await repository.fetchPendingAcceptance(for: userId)), userId: userId)
            } catch {
                // The chosen expenses are still answered; only the older ones can't be found.
                LoamErrorCapture.capture("expense.pending_lookup_failed")
                lookupWarning = String(localized: "Couldn't check for older requests from this person. They are still waiting for your answer.")
                targets += otherRequests(like: targets, in: loaded, userId: userId)
            }
        }

        var failure: Error?
        do {
            try await sendAnswers(action, to: targets, userId: userId)
        } catch {
            failure = error
        }
        await refreshUnlessSwitched(userId: userId)
        if let failure { lastError = UserFacingError.message(for: failure) }
        if let lookupWarning, lastError == nil { lastError = lookupWarning }
    }

    /// What else the same people wait on `userId` for, each once.
    private func otherRequests(like targets: [ExpenseRecord], in known: [ExpenseRecord], userId: UUID) -> [ExpenseRecord] {
        let creators = Set(targets.map(\.createdBy))
        var handled = Set(targets.map(\.id))
        return known.filter {
            creators.contains($0.createdBy) && $0.isPendingAcceptance(for: userId) && handled.insert($0.id).inserted
        }
    }

    /// Shows the answers at once, then sends them one by one.
    private func sendAnswers(_ action: ExpenseShareResponseAction, to targets: [ExpenseRecord], userId: UUID) async throws {
        for expense in targets {
            updateLoaded(expense.id) { loaded in
                guard let index = loaded.shares.firstIndex(where: { $0.userId == userId && $0.status == .pending }) else { return }
                loaded.shares[index].status = action == .reject ? .rejected : .accepted
                loaded.shares[index].respondedAt = Date()
            }
        }
        var trusted: Set<UUID> = []
        for expense in targets {
            // Trust is given once per creator.
            let answer = action == .acceptWithTrust && !trusted.insert(expense.createdBy).inserted ? .accept : action
            let isSent = try await submit(
                .respondToShare(expense, action: answer), userId: userId, failureEvent: "expense.share_response_failed"
            )
            guard isSent else { continue }
            await recordActivity(answer == .reject ? .rejected : .accepted, expense: expense, userId: userId, recipients: [expense.createdBy])
        }
        if action != .reject { AppIconStore.shared.refreshSoon() }
    }

    func proposeEdit(_ proposal: ExpenseEditProposal, for expense: ExpenseRecord, userId: UUID) async throws {
        // A suggestion is checked against the version it was made on, so it needs a connection.
        guard isUsableOnline else { throw OfflineError.requiresConnection }
        let repository = repository
        try await LoamErrorCapture.withCapture("expense.edit_proposal_create_failed") {
            try await repository.createEditProposal(proposal)
        }
        await recordActivity(.proposalCreated, expense: expense, userId: userId, recipients: [expense.createdBy])
        RecentSplitPartners.record(proposal.shares.map(\.userId).filter { $0 != userId }, for: userId)
        await refreshUnlessSwitched(userId: userId)
    }

    func respondToProposal(proposalId: UUID, userId: UUID, accept: Bool) async {
        guard isUsableOnline else {
            lastError = OfflineError.requiresConnection.localizedDescription
            return
        }
        let proposal = pendingProposals.first { $0.id == proposalId }
        if let proposal { await settleStagedChange(for: proposal.expenseId) }
        let expense = proposal.flatMap { self.expense(forProposal: $0) }
        let repository = repository
        do {
            try await LoamErrorCapture.withCapture("expense.edit_proposal_response_failed") {
                try await repository.respondToProposal(proposalId: proposalId, accept: accept)
            }
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        if let expense, let proposal {
            await recordActivity(accept ? .proposalAccepted : .proposalRejected, expense: expense, userId: userId, recipients: [proposal.proposedBy])
        }
        // Answered, even if the reload below can't fetch the list again.
        // Accepting one edit withdraws the others waiting on the same expense.
        func isAnswered(_ other: ExpenseEditProposal) -> Bool {
            other.id == proposalId || (accept && other.expenseId == proposal?.expenseId)
        }
        if currentUserId == userId {
            pendingProposals.removeAll(where: isAnswered)
            // Saved now, or a reload that loses its connection would bring it back from the copy.
            if sync.isEnabled() { OfflineSnapshot.update(period, userId: userId) { $0.proposals.removeAll(where: isAnswered) } }
        }
        await refreshUnlessSwitched(userId: userId)
    }

    /// The backend records activity itself; demo storage needs a local row.
    private func recordActivity(_ kind: ActivityEventKind, expense: ExpenseRecord, userId: UUID, recipients: [UUID]) async {
        // Refund history is written for solo expenses too (creator-only audience).
        guard ExpenseRepositoryFactory.usesLocalStorage,
              !recipients.isEmpty || kind == .refunded || kind == .refundUndone else { return }
        let names = recipients.map { SplitPartnerOption.displayName(for: $0) }
        let event = ActivityEvent(
            kind: kind,
            actorId: userId,
            actorName: SplitPartnerOption.displayName(for: userId, fallback: String(localized: "You")),
            recipientId: recipients.count == 1 ? recipients[0] : nil,
            recipientName: names.count == 1 ? names[0] : nil,
            recipientNames: names,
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
        try? await ActivityRepositoryFactory.make().record(event, audience: Array(Set(recipients + [userId])))
    }

    // MARK: Recurring

    /// Adds recurring expenses that came due, without reloading the month on screen.
    func materializeDueRecurring(userId: UUID) async throws {
        _ = try await generateDueRecurring(userId: userId)
    }

    /// Returns how many expenses it created.
    private func generateDueRecurring(userId: UUID) async throws -> Int {
        startedGenerations += 1
        runningGenerations += 1
        defer { runningGenerations -= 1 }
        return try await repository.materializeRecurringRules(for: userId, through: AppPreferences.calendar.startOfDay(for: Date()))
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

    private static func isUnfiled(_ expense: ExpenseRecord, for userId: UUID) -> Bool {
        guard expense.createdBy != userId, let share = expense.shareRecord(for: userId) else { return false }
        return share.status == .accepted && share.ownCategory == nil
    }

    private func fileUnfiledShares(userId: UUID) async {
        var seen = Set<UUID>()
        let unfiled = (expenses + detachedExpenses).filter { Self.isUnfiled($0, for: userId) && seen.insert($0.id).inserted }
        // Custom categories must be loaded first, or a Pro member's own would never be offered.
        if CategoryCustomizer.shared.isActive { await CustomCategoryStore.shared.loadIfNeeded(userId: userId) }
        // A few per pass, so the model never keeps working for long; the rest follow on the next refresh.
        for expense in unfiled.prefix(20) {
            guard currentUserId == userId, isUsableOnline else { return }
            let category = await ShareCategoryResolver.current.resolve(expense, for: userId)
            // The member may have filed it themselves while the model was thinking.
            guard currentUserId == userId, let latest = knownExpense(id: expense.id), Self.isUnfiled(latest, for: userId) else { continue }
            do {
                let isFiled = try await repository.setShareCategory(
                    expenseId: latest.id, userId: userId, category: category, onlyIfUnfiled: true
                )
                // Skipped when the member (or another device) filed it meanwhile; the next refresh shows theirs.
                if isFiled { showShareCategory(category, expenseId: latest.id, userId: userId) }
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
        let repository = repository
        do {
            try await LoamErrorCapture.withCapture("expense.share_category_failed") {
                try await repository.setShareCategory(expenseId: expense.id, userId: userId, category: category, onlyIfUnfiled: false)
            }
            ShareCategoryMemory.standard.remember(category, forSender: expense.spendCategory, userId: userId)
            showShareCategory(category, expenseId: expense.id, userId: userId)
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

    private func showShareCategory(_ category: SpendCategory, expenseId: UUID, userId: UUID) {
        // A write that finishes after the account changed must not touch the new account's state.
        guard currentUserId == userId else { return }
        updateLoaded(expenseId) { expense in
            guard let index = expense.shares.firstIndex(where: { $0.userId == userId }) else { return }
            expense.shares[index].category = category.builtInCategory
            expense.shares[index].customCategory = category.customCategory
        }
        listsDidChange(userId: userId)
    }
}
