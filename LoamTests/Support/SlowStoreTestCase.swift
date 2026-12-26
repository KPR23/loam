import XCTest
@testable import Loam

/// A store that syncs like a signed-in account's, over a `SlowExpenseRepository` and its own offline cache.
class SlowStoreTestCase: LocalStorageTestCase {
    let me = TestUser.alice
    let partner = TestUser.bob
    var repository: SlowExpenseRepository!
    private var cacheDirectory: URL!
    private var savedCacheDirectory: URL!

    override func setUp() {
        super.setUp()
        savedCacheDirectory = OfflineCache.directory
        cacheDirectory = FileManager.default.temporaryDirectory.appending(path: "SlowStoreTests-\(UUID().uuidString)")
        OfflineCache.directory = cacheDirectory
        repository = SlowExpenseRepository()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        OfflineCache.directory = savedCacheDirectory
        repository = nil
        super.tearDown()
    }

    /// A new store is what a cold launch has: nothing in memory, only what is on the device.
    @MainActor
    func makeStore() async -> ExpenseStore {
        // Real exchange rates are downloaded once, so that request isn't part of any timing.
        await ExchangeRateStore.shared.ensureRates(for: .currentMonth)
        await ExchangeRateStore.shared.ensureRates(for: DatePeriod(from: lastMonth))
        let sync = OfflineSync()
        sync.isEnabled = { true }
        sync.isOnline = { true }
        let repository = repository!
        sync.makeExpenseRepository = { repository }
        sync.makeBalanceRepository = { LocalBalanceRepository() }
        let store = ExpenseStore()
        store.sync = sync
        store.makeExpenseRepository = { repository }
        return store
    }

    var lastMonth: Date {
        AppPreferences.calendar.date(byAdding: .day, value: -1, to: DatePeriod.currentMonth.anchorDate)!
    }

    func expense(_ amountMinor: Int, title: String, spentAt: Date = Date()) -> ExpenseRecord {
        var expense = personalExpense(amountMinor, currency: AppPreferences.defaultCurrencyCode, spentAt: spentAt)
        expense.title = title
        return expense
    }

    /// Milliseconds until `condition` holds, or nil if it still doesn't after `limit`.
    @MainActor
    func milliseconds(since start: ContinuousClock.Instant, until condition: () -> Bool, limit: Duration = .seconds(4)) async -> Int? {
        while !condition() {
            if ContinuousClock.now - start > limit { return nil }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return Int((ContinuousClock.now - start) / .milliseconds(1))
    }

    func report(_ label: String, _ milliseconds: Int?, calls: [String]) {
        let time = milliseconds.map { "\($0) ms" } ?? "never (gave up after 4000 ms)"
        print("LOAMPERF \(label): \(time) | calls: \(calls.joined(separator: " "))")
    }
}
