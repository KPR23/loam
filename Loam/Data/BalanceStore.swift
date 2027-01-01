import Foundation

@MainActor
final class BalanceStore: ObservableObject {
    @Published private(set) var snapshot = BalanceSnapshot.empty
    /// Whether the first load for this account has finished, so views show a placeholder rather
    /// than an empty state in the gap before it starts and while it runs.
    @Published private(set) var hasLoaded = false
    @Published var lastError: String? {
        // Every failure reaches the person as a toast, wherever they are in the app.
        didSet { if let lastError { ToastCenter.shared.showError(lastError) } }
    }
    private var accountId: UUID?
    /// Keeps repayments made offline until they sync; tests use their own.
    var sync: OfflineSync = .shared

    private static let cacheKey = "balances"

    /// Loads once per account; later visits keep what is on screen until a pull to refresh.
    func loadIfNeeded(userId: UUID?) async {
        guard !(hasLoaded && accountId == userId && !isStale) else { return }
        await refresh(userId: userId)
    }

    /// A person's history as last loaded in this run, shown at once while a newer one loads.
    func cachedHistory(with personId: UUID) -> [BalanceHistoryEntry]? { historyCache[personId] }
    private var historyCache: [UUID: [BalanceHistoryEntry]] = [:]
    private var staleHistoryIds: Set<UUID> = []
    /// Goes up when expenses change. A balance screen that is open loads again, any other on its next visit, with the old balances still showing.
    @Published private(set) var staleEpoch = 0
    private var loadedEpoch = 0
    private var isStale: Bool { staleEpoch != loadedEpoch }

    /// Expenses changed (an edit, an accepted share), so balances and histories are out of date.
    func markStale() {
        guard hasLoaded else { return }
        staleEpoch += 1
        staleHistoryIds = Set(historyCache.keys)
    }

    func isHistoryStale(for personId: UUID) -> Bool { staleHistoryIds.contains(personId) }

    func refresh(userId: UUID?) async {
        // Never show one account's balances to the next one on this device.
        if userId != accountId { snapshot = .empty; hasLoaded = false; lastError = nil; accountId = userId; historyCache = [:] }
        guard let userId else { return }
        let epoch = staleEpoch
        // A load cancelled by leaving the tab hasn't finished, so the placeholder stays for the next one.
        defer { if accountId == userId, !Task.isCancelled { hasLoaded = true } }
        // Repayments made offline go first, so the balances below include them.
        await sync.flush(userId: userId)
        guard !sync.isEnabled() || sync.isOnline() else { return showSavedCopy(userId: userId) }
        do {
            let fetched = try await BalanceRepositoryFactory.make().fetchBalances(for: userId)
            guard accountId == userId else { return }
            snapshot = fetched; lastError = nil
            // Only a finished load clears the flag; one cancelled by leaving the tab leaves it set.
            // Histories can have changed whether or not the totals did, so they load again on their next visit.
            loadedEpoch = epoch
            staleHistoryIds = Set(historyCache.keys)
            if sync.isEnabled() { OfflineCache.save(fetched, key: Self.cacheKey, userId: userId) }
            loadRatesIfNeeded()
        } catch where sync.isEnabled() && Connectivity.isOfflineError(error) {
            guard accountId == userId else { return }
            showSavedCopy(userId: userId)
        } catch {
            // Leaving the tab cancels the load; that is not a failure.
            guard accountId == userId, !UserFacingError.isCancellation(error) else { return }
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Offsetting debts, and repaying them in the default currency, needs today's rates. Balances
    /// don't wait: the lines merge once rates arrive.
    private func loadRatesIfNeeded() {
        guard snapshot.balances.contains(where: { $0.currencyCode.uppercased() != AppPreferences.defaultCurrencyCode }) else { return }
        Task { await ExchangeRateStore.shared.ensureRates(for: .currentMonth) }
    }

    /// Balances as last loaded. Repayments made offline count once they sync.
    private func showSavedCopy(userId: UUID) {
        if let saved = OfflineCache.load(BalanceSnapshot.self, key: Self.cacheKey, userId: userId) { snapshot = saved }
        lastError = nil
    }

    /// Every shared expense and repayment between the viewer and one person, newest first.
    func history(with personId: UUID, userId: UUID) async throws -> [BalanceHistoryEntry] {
        let key = "history-\(personId.uuidString.lowercased())"
        do {
            let history = try await BalanceRepositoryFactory.make().fetchHistory(for: userId, personId: personId)
            if sync.isEnabled() { OfflineCache.save(history, key: key, userId: userId) }
            if accountId == userId { historyCache[personId] = history; staleHistoryIds.remove(personId) }
            return history
        } catch where sync.isEnabled() && Connectivity.isOfflineError(error) {
            guard let saved = OfflineCache.load([BalanceHistoryEntry].self, key: key, userId: userId) else { throw error }
            if accountId == userId { historyCache[personId] = saved }
            return saved
        }
    }

    /// Records a payment one way or the other, or keeps it on the device when there's no connection.
    /// Its operation ID goes with it, so a retry after a lost answer can't record it twice.
    func record(_ repayment: PendingRepayment, userId: UUID) async throws {
        try checkSettlement(repayment)
        let shownAccount = accountId
        let delivery: OfflineSync.Delivery
        do {
            delivery = try await sync.submit(.repayment(repayment), userId: userId, failureEvent: "balance.repayment_create_failed")
        } catch {
            // Refused, most likely because the balances changed: show the current ones for the next try.
            if accountId == shownAccount { await refresh(userId: userId) }
            throw error
        }
        Telemetry.capture(.repaymentRecorded)
        if userId != DemoAccount.userId { ReviewPrompt.standard.record(.repaymentRecorded) }
        guard delivery == .sent else { return }
        await recordLocalActivity(repayment, userId: userId)
        // The server answers for whoever is signed in now, so never load again for an account left meanwhile.
        if accountId == shownAccount { await refresh(userId: userId) }
    }

    /// Checked before sending too, so a settlement recorded offline isn't refused only once it syncs.
    private func checkSettlement(_ repayment: PendingRepayment) throws {
        guard let settlement = repayment.settlement else { return }
        // It is based on the balances shown, which leave out what still waits to sync. The server would refuse it.
        let isWaiting = sync.changes.contains {
            if case let .repayment(earlier) = $0.change { return earlier.personId == repayment.personId }
            return false
        }
        if isWaiting { throw BalanceRepositoryError.earlierRepaymentWaiting }
        let paid = Money(amountMinor: repayment.amountMinor, currencyCode: repayment.currencyCode)
        if settlement.changes(paying: paid, isReceived: repayment.isReceived).isEmpty { throw BalanceRepositoryError.paymentTooSmall }
    }

    /// The backend records repayment activity itself; demo storage needs a local row.
    private func recordLocalActivity(_ repayment: PendingRepayment, userId: UUID) async {
        guard ExpenseRepositoryFactory.usesLocalStorage else { return }
        let event = ActivityEvent(
            kind: repayment.isReceived ? .repaymentReceived : .repaymentRecorded,
            actorId: userId,
            actorName: SplitPartnerOption.displayName(for: userId, fallback: String(localized: "You")),
            recipientId: repayment.personId,
            recipientName: SplitPartnerOption.displayName(for: repayment.personId),
            expenseTitle: ExpenseName.trimmed(repayment.note) ?? String(localized: "Repayment"),
            category: .other,
            affectedShareMinor: repayment.amountMinor,
            expenseTotalMinor: repayment.amountMinor,
            currency: repayment.currencyCode
        )
        try? await ActivityRepositoryFactory.make().record(event, audience: [userId, repayment.personId])
    }
}
