import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Lets iPhone Search find expenses by name or shop, and opens the one that was tapped.
///
/// Only months Loam has loaded are indexed, one domain per account and month, so a reload replaces
/// a month's items wholesale and an expense deleted on another phone drops out. Nothing is indexed
/// while the app lock is on, because Search shows amounts on a locked phone.
@MainActor
enum ExpenseSpotlight {
    static let preferenceKey = "loam.spotlightExpenses"

    private static let rootDomain = "app.loam.expense"
    private static let cleanupPendingKey = "loam.spotlightCleanupPending"
    private static let notesClearedKey = "loam.spotlightNotesCleared"
    private static let legacyClearedKey = "loam.spotlightDefaultIndexCleared"
    /// Apple advises against the default index in production because it has no data protection. This
    /// named one is protected with `.complete`, so its contents can't be read while the phone is locked.
    private static let index = CSSearchableIndex(name: "app.loam.expenses", protectionClass: .complete)
    /// Index changes run one after another, so a slow delete can never land after a newer reindex.
    private static var lastChange: Task<Void, Never>?
    /// Counts the clear-outs asked for, so one finishing can't erase the retry marker of a newer one.
    private static var cleanupGeneration = 0
    /// The account whose expenses may be listed: the signed-in one, set by `AuthSession` and cleared when it ends.
    static var activeUserId: UUID?

    /// Whether this phone may list expenses in Search: the person's switch (on unless turned off),
    /// and no app lock. Never in tests.
    static func isAllowed(defaults: UserDefaults = .standard) -> Bool {
        guard !LaunchEnvironment.isAutomatedTest else { return false }
        let switchedOn = defaults.object(forKey: preferenceKey) as? Bool ?? true
        return switchedOn && !defaults.bool(forKey: AppLock.enabledKey)
    }

    /// Replaces what Search knows about `period` with `expenses`.
    static func replace(_ expenses: [ExpenseRecord], userId: UUID, period: DatePeriod) {
        // A refresh that was still loading when its account signed out must not list that account again.
        guard userId == activeUserId else { return }
        guard isAllowed() else {
            removeAll()
            return
        }
        let domain = domain(userId: userId, period: period)
        let listed = indexable(expenses, userId: userId)
        enqueue {
            let index = Self.index
            do {
                try await index.deleteSearchableItems(withDomainIdentifiers: [domain])
            } catch {
                // Entries of expenses deleted elsewhere may be left, so the next launch clears the index.
                markCleanupNeeded()
            }
            guard !listed.isEmpty else { return }
            let items = listed.map { item(for: $0, userId: userId, domain: domain) }
            try? await Self.index.indexSearchableItems(items)
        }
    }

    /// Lists or refreshes single expenses outside the loaded months, such as an older one opened from
    /// Search and then edited. Leaves the rest of their months as they are.
    static func update(_ expenses: [ExpenseRecord], userId: UUID) {
        guard userId == activeUserId, isAllowed() else { return }
        let listed = indexable(expenses, userId: userId)
        guard !listed.isEmpty else { return }
        enqueue {
            let items = listed.map {
                item(for: $0, userId: userId, domain: domain(userId: userId, period: DatePeriod(from: $0.spentAt)))
            }
            try? await Self.index.indexSearchableItems(items)
        }
    }

    static func remove(expenseId: UUID) {
        remove(expenseIds: [expenseId])
    }

    static func remove(expenseIds: Set<UUID>) {
        guard !LaunchEnvironment.isAutomatedTest, !expenseIds.isEmpty else { return }
        let identifiers = expenseIds.map(\.uuidString)
        enqueue {
            do {
                try await Self.index.deleteSearchableItems(withIdentifiers: identifiers)
            } catch {
                markCleanupNeeded()
            }
        }
    }

    /// Loam only indexes expenses, so signing out, locking the app or turning the switch off clears the lot.
    /// The account signed out or was deleted: nothing of it stays listed, even from a refresh still in flight.
    static func accountEnded() {
        activeUserId = nil
        removeAll()
    }

    static func removeAll() {
        guard !LaunchEnvironment.isAutomatedTest else { return }
        markCleanupNeeded()
        let generation = cleanupGeneration
        enqueue {
            // Stays marked when iOS can't delete, so the next launch tries again.
            guard (try? await Self.index.deleteAllSearchableItems()) != nil,
                  generation == cleanupGeneration else { return }
            UserDefaults.standard.set(false, forKey: cleanupPendingKey)
        }
    }

    /// Notes that something may still be listed that shouldn't be, until a clear-out finishes after this.
    private static func markCleanupNeeded() {
        cleanupGeneration += 1
        UserDefaults.standard.set(true, forKey: cleanupPendingKey)
    }

    /// Finishes a clear-out an earlier run couldn't complete.
    static func retryPendingCleanup() {
        clearDefaultIndexOnce()
        clearNotesOnce()
        guard UserDefaults.standard.bool(forKey: cleanupPendingKey) else { return }
        removeAll()
    }

    /// A build before the named index listed expenses in the default one, which isn't protected.
    /// Loam never put anything else there, so the first launch of this version empties it.
    private static func clearDefaultIndexOnce() {
        guard !LaunchEnvironment.isAutomatedTest,
              !UserDefaults.standard.bool(forKey: legacyClearedKey) else { return }
        enqueue {
            guard (try? await CSSearchableIndex.default().deleteAllSearchableItems()) != nil else { return }
            UserDefaults.standard.set(true, forKey: legacyClearedKey)
        }
    }

    /// Builds before this one listed notes with each expense. Emptying the named index once drops them;
    /// it runs at launch, before the first sign-in refresh lists the expenses again without notes.
    private static func clearNotesOnce() {
        guard !LaunchEnvironment.isAutomatedTest,
              !UserDefaults.standard.bool(forKey: notesClearedKey) else { return }
        enqueue {
            guard (try? await index.deleteAllSearchableItems()) != nil else { return }
            UserDefaults.standard.set(true, forKey: notesClearedKey)
        }
    }

    /// The expense a tapped Search result stands for.
    static func expenseId(from userActivity: NSUserActivity) -> UUID? {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return UUID(uuidString: identifier)
    }

    /// Expenses waiting on an answer aren't part of the person's spending yet, so Search doesn't list them.
    nonisolated static func indexable(_ expenses: [ExpenseRecord], userId: UUID) -> [ExpenseRecord] {
        expenses.filter { !$0.isPendingAcceptance(for: userId) }
    }

    nonisolated static func domain(userId: UUID, period: DatePeriod) -> String {
        "\(rootDomain).\(userId.uuidString).\(period.offlineCacheKey)"
    }

    nonisolated static func item(for expense: ExpenseRecord, userId: UUID, domain: String) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = expense.displayTitle
        attributes.contentDescription = details(of: expense, userId: userId)
        attributes.contentCreationDate = expense.spentAt
        attributes.keywords = keywords(of: expense, userId: userId)
        return CSSearchableItem(uniqueIdentifier: expense.id.uuidString, domainIdentifier: domain, attributeSet: attributes)
    }

    /// The line under the title: shop, what this person owes (or the whole amount), category and day.
    nonisolated static func details(of expense: ExpenseRecord, userId: UUID, locale: Locale = .current) -> String {
        let money = expense.shareRecord(for: userId) == nil ? expense.money : expense.share(for: userId)
        // Expenses are stored as midnight in the app's time zone, which may differ from the phone's.
        let dayFormat = Date.FormatStyle(
            date: .abbreviated, time: .omitted, locale: locale,
            calendar: AppPreferences.calendar, timeZone: AppPreferences.timeZone
        )
        let day = expense.spentAt.formatted(dayFormat)
        return [
            expense.merchantSubtitle,
            MoneyFormatter.string(from: money, locale: locale),
            expense.spendCategory(for: userId).displayName,
            day,
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    nonisolated static func keywords(of expense: ExpenseRecord, userId: UUID) -> [String] {
        var seen = Set<String>()
        return [expense.title, expense.merchant]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private static func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = lastChange
        lastChange = Task {
            await previous?.value
            await work()
        }
    }
}
