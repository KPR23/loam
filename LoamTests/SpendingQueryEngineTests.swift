import XCTest
@testable import Loam

final class SpendingQueryEngineTests: XCTestCase {
    private let user = TestUser.alice
    private let calendar = AppPreferences.calendar

    /// 17 December 2026 unless a test says otherwise.
    private func answer(_ query: SpendingQuery, _ expenses: [ExpenseRecord], now: Date = day(2026, 12, 17)) -> SpendingAnswer {
        SpendingQueryEngine.answer(query, expenses: expenses, userId: user, currency: "PLN", now: now, calendar: calendar)
    }

    private func expense(
        _ amount: Int, _ title: String, at merchant: String? = nil, _ category: ExpenseCategory = .groceries, on date: Date
    ) -> ExpenseRecord {
        var expense = personalExpense(amount, category: category, spentAt: date)
        expense.title = title
        expense.merchant = merchant
        return expense
    }

    func testDecemberAgainstPreviousDecember() throws {
        let expenses = [
            personalExpense(10000, spentAt: day(2025, 12, 1)),
            personalExpense(5000, category: .dining, spentAt: day(2025, 12, 31)),
            personalExpense(9000, spentAt: day(2024, 12, 15)),
            personalExpense(7000, spentAt: day(2025, 11, 30)),
            personalExpense(7000, spentAt: day(2026, 1, 1)),
        ]
        let result = answer(
            SpendingQuery(period: .month(year: 2025, month: 12), comparison: .month(year: 2024, month: 12)),
            expenses
        )
        XCTAssertEqual(result.current.total.amountMinor, 15000)
        XCTAssertEqual(result.comparison?.total.amountMinor, 9000)
        XCTAssertEqual(result.differenceMinor, 6000)
        XCTAssertEqual(try XCTUnwrap(result.differencePercent), 66.666, accuracy: 0.01)
    }

    func testMonthsAreFetchedTogetherAndTheNewestCopyOfAMovedExpenseWins() async throws {
        let months = SpendingQuery(period: .year(2025), comparison: .year(2024)).months
        XCTAssertEqual(months.count, 24)
        var stale = personalExpense(100, spentAt: day(2025, 1, 31))
        stale.updatedAt = day(2025, 2, 1)
        var moved = stale
        moved.spentAt = day(2025, 2, 1)
        moved.updatedAt = day(2025, 2, 2)
        let january = months[0], february = months[1]
        let (old, new) = (stale, moved)
        let gate = Gate(expected: months.count)

        let loaded = try await SpendingQueryEngine.load(months) { month in
            // Returns only once every month has been asked for, so one-at-a-time fetching would time out.
            try await gate.arrive()
            return month == january ? [old] : month == february ? [new] : []
        }

        XCTAssertEqual(loaded.map(\.spentAt), [new.spentAt])
    }

    func testYearSumsEveryMonthOfThatYear() throws {
        let expenses = [
            personalExpense(100, spentAt: day(2025, 1, 1)),
            personalExpense(200, spentAt: day(2025, 12, 31)),
            personalExpense(400, spentAt: day(2024, 12, 31)),
        ]
        let result = answer(SpendingQuery(period: .year(2025)), expenses)
        XCTAssertEqual(result.current.total.amountMinor, 300)
        XCTAssertNil(result.comparison)
        XCTAssertNil(result.differencePercent)
    }

    func testCategoryLimitsTheTotal() {
        let expenses = [
            personalExpense(100, category: .groceries, spentAt: day(2025, 5, 2)),
            personalExpense(900, category: .dining, spentAt: day(2025, 5, 3)),
        ]
        let filter = SpendingFilter(categories: [.builtIn(.dining)])
        let result = answer(SpendingQuery(period: .month(year: 2025, month: 5), filter: filter), expenses)
        XCTAssertEqual(result.current.total.amountMinor, 900)
    }

    func testOnlyTheMembersOwnAcceptedShareCounts() throws {
        let split = sharedExpense(
            1000,
            shares: [
                ExpenseShareRecord(userId: user, amountMinor: 400),
                ExpenseShareRecord(userId: TestUser.bob, amountMinor: 600),
            ],
            spentAt: day(2025, 3, 10)
        )
        var refunded = personalExpense(5000, spentAt: day(2025, 3, 11))
        refunded.refundedAt = day(2025, 3, 12)
        let result = answer(SpendingQuery(period: .month(year: 2025, month: 3)), [split, refunded])
        XCTAssertEqual(result.current.total.amountMinor, 400)
    }

    func testEmptyComparisonHasNoPercent() throws {
        let result = answer(
            SpendingQuery(period: .month(year: 2025, month: 3), comparison: .month(year: 2024, month: 3)),
            [personalExpense(100, spentAt: day(2025, 3, 1))]
        )
        XCTAssertEqual(result.differenceMinor, 100)
        XCTAssertNil(result.differencePercent)
    }

    func testUnconvertedForeignExpenseIsCountedNotGuessed() throws {
        let result = answer(
            SpendingQuery(period: .month(year: 2025, month: 3)),
            [personalExpense(1000, currency: "USD", spentAt: day(2025, 3, 1))]
        )
        XCTAssertEqual(result.current.total.amountMinor, 0)
        XCTAssertEqual(result.current.unconvertedCount, 1)
    }

    // MARK: Statistics

    private let december = SpendingPeriod.month(year: 2026, month: 12)
    private let november = SpendingPeriod.month(year: 2026, month: 11)

    func testTotalsMatchHome() {
        let split = sharedExpense(
            1001,
            shares: [ExpenseShareRecord(userId: user, amountMinor: 501), ExpenseShareRecord(userId: TestUser.bob, amountMinor: 500)],
            spentAt: day(2026, 12, 2)
        )
        let expenses = [split, personalExpense(333, category: .dining, spentAt: day(2026, 12, 3)), personalExpense(50, spentAt: day(2026, 12, 4))]
        let home = ExpenseStore.makeSummary(expenses: expenses, userId: user, currency: "PLN", calendar: calendar)
        let result = answer(SpendingQuery(period: december, kind: .ranking(.category)), expenses)
        XCTAssertEqual(result.current.total, home.totalMine)
        XCTAssertEqual(result.rows.map(\.amountMinor), home.categoryBreakdown.map(\.amountMinor))
    }

    func testWordsMatchTitleOrMerchantAndShowWhatWasCounted() {
        let expenses = [
            expense(100, "Zakupy", at: "Biedronka", on: day(2026, 12, 1)),
            expense(300, "Biedronka Express", on: day(2026, 12, 2)),
            expense(900, "Zakupy", at: "Lidl", on: day(2026, 12, 3)),
        ]
        let result = answer(SpendingQuery(period: december, filter: SpendingFilter(names: ["Biedronce"]), kind: .count), expenses)
        XCTAssertEqual(result.current.total.amountMinor, 400)
        XCTAssertEqual(result.current.count, 2)
        XCTAssertEqual(result.matchedNames, ["Biedronka Express", "Biedronka"])
        let without = answer(SpendingQuery(period: december, filter: SpendingFilter(excludedNames: ["Biedronki"])), expenses)
        XCTAssertEqual(without.current.total.amountMinor, 900)
    }

    func testMerchantsGroupStoreNumbersAndSortByAmount() {
        let result = answer(SpendingQuery(period: december, kind: .ranking(.merchant)), [
            expense(100, "Paliwo", at: "ORLEN 123", on: day(2026, 12, 1)),
            expense(200, "Paliwo", at: "Orlen 456", on: day(2026, 12, 2)),
            expense(250, "Kino", on: day(2026, 12, 3)),
        ])
        XCTAssertEqual(result.rows.map(\.title), ["Orlen 456", "Kino"])
        XCTAssertEqual(result.rows.map(\.amountMinor), [300, 250])
        XCTAssertEqual(result.rows.first?.count, 2)
    }

    func testLargestExpensesFollowTheLimit() {
        let expenses = (1...8).map { expense($0 * 100, "E\($0)", on: day(2026, 12, $0)) }
        XCTAssertEqual(answer(SpendingQuery(period: december, kind: .largest), expenses).rows.count, 5)
        let three = answer(SpendingQuery(period: december, kind: .largest, limit: 3), expenses)
        XCTAssertEqual(three.rows.map(\.title), ["E8", "E7", "E6"])
    }

    func testAMonthInProgressIsComparedWithTheSameDays() {
        let expenses = [
            personalExpense(300, spentAt: day(2026, 12, 10)),
            personalExpense(50, category: .housing, spentAt: day(2026, 12, 30)),
            personalExpense(200, spentAt: day(2026, 11, 17)),
            personalExpense(5000, spentAt: day(2026, 11, 18)),
        ]
        let result = answer(SpendingQuery(period: december, comparison: november), expenses)
        XCTAssertEqual(result.comparison?.total.amountMinor, 5200)
        XCTAssertEqual(result.comparisonSoFar?.total.amountMinor, 200)
        // The 30th is entered already but hasn't come, so it isn't part of the difference.
        XCTAssertEqual(result.current.total.amountMinor, 350)
        XCTAssertEqual(result.differenceMinor, 100)
        let changes = answer(SpendingQuery(period: december, comparison: november, kind: .changes), expenses)
        XCTAssertEqual(changes.rows.map(\.changeMinor), [100])
        let finished = answer(SpendingQuery(period: december, comparison: november), expenses, now: day(2026, 12, 31))
        XCTAssertNil(finished.comparisonSoFar)
        XCTAssertEqual(finished.differenceMinor, -4850)
    }

    func testAShorterMonthIsComparedWholeWithTheDaysSoFar() {
        let expenses = [
            personalExpense(200, spentAt: day(2026, 2, 28)), personalExpense(300, spentAt: day(2026, 3, 30)),
            personalExpense(5000, spentAt: day(2026, 3, 31)),
        ]
        let query = SpendingQuery(period: .month(year: 2026, month: 3), comparison: .month(year: 2026, month: 2), kind: .changes)
        let result = answer(query, expenses, now: day(2026, 3, 30))
        XCTAssertEqual(result.differenceMinor, 100)
        XCTAssertEqual(result.rows.map(\.changeMinor), [100])
        XCTAssertNil(result.comparisonSoFar)
    }

    func testAQuarterInProgressIsComparedWithTheSamePartOfAnother() {
        // A zloty a day from October to 10 February.
        let expenses = (0..<133).map { personalExpense(100, spentAt: calendar.date(byAdding: .day, value: $0, to: day(2026, 10, 1))!) }
        let first = SpendingPeriod.days(from: SpendingDay(year: 2027, month: 1, day: 1), through: SpendingDay(year: 2027, month: 3, day: 31))
        let result = answer(SpendingQuery(period: first, comparison: first.previous(calendar: calendar)), expenses, now: day(2027, 2, 10))
        XCTAssertEqual(result.current.total.amountMinor, 4100)
        XCTAssertEqual(result.differenceMinor, 0)
    }

    func testAForecastSaysWhenItsHistoryMissesARate() {
        let abroad = personalExpense(1000, currency: "USD", spentAt: day(2026, 11, 20))
        let expenses = [personalExpense(500, spentAt: day(2026, 12, 1)), abroad]
        XCTAssertTrue(answer(SpendingQuery(period: december, kind: .forecast), expenses).isMissingRates)
        XCTAssertFalse(answer(SpendingQuery(period: december), expenses).isMissingRates)
    }

    func testTheSameDaysAreComparedWhicheverMonthComesFirst() {
        let expenses = [
            personalExpense(100, spentAt: day(2026, 11, 5)), personalExpense(900, spentAt: day(2026, 11, 25)),
            personalExpense(300, spentAt: day(2026, 12, 5)), personalExpense(700, spentAt: day(2026, 12, 30)),
        ]
        let forward = answer(SpendingQuery(period: december, comparison: november, kind: .changes), expenses)
        let backward = answer(SpendingQuery(period: november, comparison: december, kind: .changes), expenses)
        XCTAssertEqual(forward.differenceMinor, 200)
        XCTAssertEqual(backward.differenceMinor, -200)
        XCTAssertEqual(forward.rows.map(\.changeMinor), [200])
        XCTAssertEqual(backward.rows.map(\.changeMinor), [-200])
    }

    func testEstimatesShowOnlyWhatIsSpentSoFar() {
        let expenses = [personalExpense(1700, spentAt: day(2026, 12, 1)), personalExpense(9000, spentAt: day(2026, 12, 30))]
        for kind in [SpendingQuery.Kind.average(.day), .forecast] {
            XCTAssertEqual(answer(SpendingQuery(period: december, kind: kind), expenses).currentSoFar?.total.amountMinor, 1700)
        }
    }

    func testChangesListTheBiggestDifferencesFirst() {
        let result = answer(SpendingQuery(period: november, comparison: .month(year: 2026, month: 10), kind: .changes), [
            personalExpense(500, category: .dining, spentAt: day(2026, 11, 2)),
            personalExpense(100, category: .dining, spentAt: day(2026, 10, 2)),
            personalExpense(700, category: .travel, spentAt: day(2026, 10, 3)),
            personalExpense(50, category: .health, spentAt: day(2026, 10, 3)),
            personalExpense(50, category: .health, spentAt: day(2026, 11, 3)),
        ])
        XCTAssertEqual(result.rows.map(\.changeMinor), [-700, 400])
    }

    func testAverages() {
        let expenses = [
            personalExpense(1700, spentAt: day(2026, 12, 1)),
            personalExpense(9000, spentAt: day(2026, 12, 30)),
            personalExpense(3000, spentAt: day(2026, 11, 5)),
            personalExpense(1000, spentAt: day(2026, 10, 5)),
        ]
        // 17 days so far; what is entered for the 30th hasn't happened.
        XCTAssertEqual(answer(SpendingQuery(period: december, kind: .average(.day)), expenses).estimate?.amountMinor, 100)
        // Three days of a week are three sevenths of it, not a whole one.
        let week = SpendingPeriod.days(from: SpendingDay(year: 2026, month: 12, day: 15), through: SpendingDay(year: 2026, month: 12, day: 21))
        XCTAssertEqual(answer(SpendingQuery(period: week, kind: .average(.week)), [personalExpense(3000, spentAt: day(2026, 12, 16))]).estimate?.amountMinor, 7000)
        // October is the first month with anything and December isn't over.
        let halfYear = SpendingPeriod.lastMonths(6, now: day(2026, 12, 17), calendar: calendar)
        let monthly = answer(SpendingQuery(period: halfYear, kind: .average(.month)), expenses)
        XCTAssertEqual(monthly.estimate?.amountMinor, 2000)
        XCTAssertEqual(monthly.query.period.months, [.month(year: 2026, month: 10), .month(year: 2026, month: 11)])
        // The month in progress on its own is all there is to average, still without what is entered for later.
        XCTAssertEqual(answer(SpendingQuery(period: december, kind: .average(.month)), expenses).estimate?.amountMinor, 1700)
        XCTAssertNil(answer(SpendingQuery(period: .year(2024), kind: .average(.purchase)), expenses).estimate)
    }

    func testForecastAddsWhatUsuallyComesLaterInTheMonth() {
        let rentAndFood = [
            personalExpense(100_000, spentAt: day(2026, 12, 1)),
            personalExpense(100_000, spentAt: day(2026, 11, 1)), personalExpense(2000, spentAt: day(2026, 11, 20)),
            personalExpense(100_000, spentAt: day(2026, 10, 1)), personalExpense(4000, spentAt: day(2026, 10, 25)),
        ]
        let query = SpendingQuery(period: december, kind: .forecast)
        XCTAssertEqual(query.months.count, 4)
        XCTAssertEqual(answer(query, rentAndFood).estimate?.amountMinor, 103_000)
        // With no history the month so far is all there is to go by.
        XCTAssertEqual(answer(query, [personalExpense(1700, spentAt: day(2026, 12, 1))]).estimate?.amountMinor, 3100)
        // What is entered for the 30th is added once, not multiplied by the days left.
        let upcoming = [personalExpense(10_000, spentAt: day(2026, 12, 30))]
        XCTAssertEqual(answer(query, upcoming, now: day(2026, 12, 1)).estimate?.amountMinor, 10_000)
    }

    func testMonthsAndWeekdaysKeepTheirOrderAndEmptyOnes() {
        let expenses = [personalExpense(300, spentAt: day(2026, 12, 14)), personalExpense(100, spentAt: day(2026, 10, 5))]
        let months = answer(SpendingQuery(period: .year(2026), kind: .ranking(.month)), expenses)
        XCTAssertEqual(months.rows.map(\.amountMinor), [100, 0, 300])
        var monday = calendar
        monday.firstWeekday = 2
        let weekdays = SpendingQueryEngine.answer(
            SpendingQuery(period: .year(2026), kind: .ranking(.weekday)), expenses: expenses, userId: user,
            currency: "PLN", now: day(2026, 12, 17), calendar: monday
        )
        XCTAssertEqual(weekdays.rows.map(\.amountMinor), [400, 0, 0, 0, 0, 0, 0])
    }

    func testLastTimeSkipsWhatHasNotHappenedYet() {
        let result = answer(SpendingQuery(period: .year(2026), filter: SpendingFilter(names: ["Ikei"]), kind: .lastTime), [
            expense(100, "Półka", at: "IKEA", on: day(2026, 3, 1)),
            expense(200, "Biurko", at: "IKEA", on: day(2026, 6, 1)),
            expense(300, "Szafa", at: "IKEA", on: day(2026, 12, 28)),
        ])
        XCTAssertEqual(result.rows.map(\.title), ["Biurko"])
    }

    func testCountsAndTheLastTimeDoNotNeedAnExchangeRate() {
        var abroad = expense(5000, "Regał", at: "IKEA", on: day(2026, 12, 10))
        abroad.currency = "SEK"
        let expenses = [expense(200, "Biurko", at: "IKEA", on: day(2026, 6, 1)), abroad]
        let filter = SpendingFilter(names: ["IKEA"])

        let last = answer(SpendingQuery(period: .year(2026), filter: filter, kind: .lastTime), expenses)
        XCTAssertEqual(last.rows.map(\.title), ["Regał"])
        XCTAssertEqual(last.rows.first?.amountMinor, 5000)
        XCTAssertEqual(last.rows.first?.currencyCode, "SEK")

        let count = answer(SpendingQuery(period: .year(2026), filter: filter, kind: .count), expenses)
        XCTAssertEqual(count.current.count, 2)
        XCTAssertEqual(count.current.unconvertedCount, 1)
        XCTAssertEqual(count.current.total.amountMinor, 200)

        let average = answer(SpendingQuery(period: .year(2026), filter: filter, kind: .average(.purchase)), expenses)
        XCTAssertEqual(average.estimate?.amountMinor, 200)
    }

    func testFollowUpsOfferSomethingElseAboutTheSameExpenses() {
        let now = day(2026, 12, 17)
        let transport = SpendingFilter(categories: [.builtIn(.transport)])
        for query in SpendingSuggestion.starters(now: now, calendar: calendar).map(\.query) + [SpendingQuery(period: november, filter: transport)] {
            for offer in SpendingSuggestion.following(query, now: now, calendar: calendar) {
                XCTAssertNotEqual(offer.query.kind, query.kind, offer.title)
                XCTAssertEqual(offer.query.filter, query.filter, offer.title)
            }
        }
        XCTAssertFalse(
            SpendingSuggestion.following(SpendingQuery(period: november, filter: transport), now: now, calendar: calendar)
                .contains { $0.query.kind == .ranking(.category) }
        )
        let shop = SpendingFilter(names: ["Biedronka"])
        XCTAssertFalse(
            SpendingSuggestion.following(SpendingQuery(period: november, filter: shop), now: now, calendar: calendar)
                .contains { $0.query.kind == .ranking(.merchant) }
        )
    }

    func testVeryLongPeriodsAreRefused() {
        XCTAssertFalse(SpendingQuery(period: .lastMonths(36, now: day(2026, 12, 17), calendar: calendar)).isTooLong)
        XCTAssertTrue(SpendingQuery(period: .lastMonths(37, now: day(2026, 12, 17), calendar: calendar)).isTooLong)
    }
}

/// Holds every caller until `expected` of them are waiting at the same time.
private actor Gate {
    private let expected: Int
    private var arrived = 0

    init(expected: Int) {
        self.expected = expected
    }

    func arrive() async throws {
        arrived += 1
        for _ in 0..<500 where arrived < expected {
            try await Task.sleep(for: .milliseconds(10))
        }
        if arrived < expected { throw CancellationError() }
    }
}
