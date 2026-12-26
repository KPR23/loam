import XCTest
@testable import Loam

final class SpendingQueryEngineTests: XCTestCase {
    private let user = TestUser.alice
    private let calendar = AppPreferences.calendar
    private let categories: [SpendCategory] = [.builtIn(.groceries), .builtIn(.dining)]

    private func answer(_ query: SpendingQuery, _ expenses: [ExpenseRecord]) throws -> SpendingAnswer {
        try SpendingQueryEngine.answer(
            query, expenses: expenses, userId: user, categories: categories, currency: "PLN", calendar: calendar
        )
    }

    func testDecemberAgainstPreviousDecember() throws {
        let expenses = [
            personalExpense(10000, spentAt: day(2025, 12, 1)),
            personalExpense(5000, category: .dining, spentAt: day(2025, 12, 31)),
            personalExpense(9000, spentAt: day(2024, 12, 15)),
            personalExpense(7000, spentAt: day(2025, 11, 30)),
            personalExpense(7000, spentAt: day(2026, 1, 1)),
        ]
        let result = try answer(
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
        let result = try answer(SpendingQuery(period: .year(2025)), expenses)
        XCTAssertEqual(result.current.total.amountMinor, 300)
        XCTAssertNil(result.comparison)
        XCTAssertNil(result.differencePercent)
    }

    func testCategoryLimitsTheTotalAndMatchesWithoutDiacritics() throws {
        let expenses = [
            personalExpense(100, category: .groceries, spentAt: day(2025, 5, 2)),
            personalExpense(900, category: .dining, spentAt: day(2025, 5, 3)),
        ]
        let name = ExpenseCategory.dining.displayName.uppercased()
        let result = try answer(SpendingQuery(period: .month(year: 2025, month: 5), categoryName: name), expenses)
        XCTAssertEqual(result.current.total.amountMinor, 900)
    }

    func testUnknownCategoryThrowsInsteadOfGuessing() {
        XCTAssertThrowsError(
            try answer(SpendingQuery(period: .year(2025), categoryName: "Spaceships"), [])
        ) { error in
            XCTAssertEqual(error as? SpendingQueryError, .unknownCategory("Spaceships"))
        }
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
        let result = try answer(SpendingQuery(period: .month(year: 2025, month: 3)), [split, refunded])
        XCTAssertEqual(result.current.total.amountMinor, 400)
    }

    func testEmptyComparisonHasNoPercent() throws {
        let result = try answer(
            SpendingQuery(period: .month(year: 2025, month: 3), comparison: .month(year: 2024, month: 3)),
            [personalExpense(100, spentAt: day(2025, 3, 1))]
        )
        XCTAssertEqual(result.differenceMinor, 100)
        XCTAssertNil(result.differencePercent)
    }

    func testUnconvertedForeignExpenseIsCountedNotGuessed() throws {
        let result = try answer(
            SpendingQuery(period: .month(year: 2025, month: 3)),
            [personalExpense(1000, currency: "USD", spentAt: day(2025, 3, 1))]
        )
        XCTAssertEqual(result.current.total.amountMinor, 0)
        XCTAssertEqual(result.current.unconvertedCount, 1)
    }

    func testAccentedCategoriesAreToldApartAndFoldedNamesAreAmbiguous() throws {
        let cafe = CustomCategory(id: UUID(), ownerId: user, name: "Cafe", symbol: "cup.and.saucer", colorHex: "#FFFFFF")
        let accented = CustomCategory(id: UUID(), ownerId: user, name: "Café", symbol: "cup.and.saucer", colorHex: "#FFFFFF")
        let both: [SpendCategory] = [.custom(cafe), .custom(accented)]
        func total(_ name: String) throws -> SpendingAnswer {
            try SpendingQueryEngine.answer(
                SpendingQuery(period: .year(2025), categoryName: name), expenses: [],
                userId: user, categories: both, currency: "PLN", calendar: calendar
            )
        }
        XCTAssertEqual(try total("Café").categoryName, "Café")
        XCTAssertThrowsError(try total("CAFE")) { error in
            XCTAssertEqual(error as? SpendingQueryError, .ambiguousCategory("CAFE"))
        }
    }

    func testUnaccentedNameFindsAnAccentedCategory() throws {
        let accented = CustomCategory(id: UUID(), ownerId: user, name: "Żółć", symbol: "drop", colorHex: "#FFFFFF")
        let result = try SpendingQueryEngine.answer(
            SpendingQuery(period: .year(2025), categoryName: "zolc"), expenses: [],
            userId: user, categories: [.custom(accented)], currency: "PLN", calendar: calendar
        )
        XCTAssertEqual(result.categoryName, "Żółć")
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
