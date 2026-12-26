import XCTest
@testable import Loam

final class SpendingQuestionParserTests: XCTestCase {
    private let categories: [SpendCategory] = ExpenseCategory.allCases.map(SpendCategory.builtIn)
    private let now = day(2026, 12, 17)

    private func parse(_ text: String) -> SpendingQuery? {
        SpendingQuestionParser.parse(text, categories: categories, now: now, calendar: AppPreferences.calendar)
    }

    func testPolishMonthAgainstSameMonthOfEarlierYear() {
        let expected = SpendingQuery(period: .month(year: 2025, month: 12), comparison: .month(year: 2024, month: 12))
        XCTAssertEqual(parse("Ile wydałem w grudniu 2025 względem grudnia 2024?"), expected)
        XCTAssertEqual(parse("ile wydalem w grudniu 2025 wzgledem 2024"), expected)
        XCTAssertEqual(parse("How much did I spend in December 2025 vs December 2024?"), expected)
    }

    func testSingleMonthAndYear() {
        XCTAssertEqual(parse("ile wydałem w marcu 2025"), SpendingQuery(period: .month(year: 2025, month: 3)))
        XCTAssertEqual(parse("Ile wydałem w 2025?"), SpendingQuery(period: .year(2025)))
        XCTAssertEqual(parse("spending in 2025 december"), SpendingQuery(period: .month(year: 2025, month: 12)))
    }

    func testMonthWithoutYearMeansTheLatestOneThatBegan() {
        XCTAssertEqual(parse("ile wydałem w listopadzie"), SpendingQuery(period: .month(year: 2026, month: 11)))
        XCTAssertEqual(parse("ile wydałem w grudniu"), SpendingQuery(period: .month(year: 2026, month: 12)))
        XCTAssertEqual(parse("ile wydałem w styczniu"), SpendingQuery(period: .month(year: 2026, month: 1)))
        let early = SpendingQuestionParser.parse("w grudniu", categories: categories, now: day(2026, 2, 1))
        XCTAssertEqual(early, SpendingQuery(period: .month(year: 2025, month: 12)))
    }

    func testRelativePeriods() {
        XCTAssertEqual(parse("ile wydałem w tym miesiącu"), SpendingQuery(period: .month(year: 2026, month: 12)))
        XCTAssertEqual(
            parse("w tym miesiącu vs zeszłym miesiącu"),
            SpendingQuery(period: .month(year: 2026, month: 12), comparison: .month(year: 2026, month: 11))
        )
        XCTAssertEqual(
            parse("this year vs last year"),
            SpendingQuery(period: .year(2026), comparison: .year(2025))
        )
        let january = SpendingQuestionParser.parse("last month", categories: categories, now: day(2026, 1, 5))
        XCTAssertEqual(january, SpendingQuery(period: .month(year: 2025, month: 12)))
    }

    func testCategoryIsMatchedByStem() {
        let query = parse("ile wydałem na \(ExpenseCategory.transport.displayName.lowercased()) w grudniu 2025")
        XCTAssertEqual(query?.categoryName, ExpenseCategory.transport.displayName)
    }

    func testQuestionsWithoutAClearPeriodAreNotGuessed() {
        XCTAssertNil(parse("ile wydałem"))
        XCTAssertNil(parse("co słychać"))
        XCTAssertNil(parse("styczeń luty marzec"))
    }
}

final class SpendingQueryFactoryTests: XCTestCase {
    private let now = day(2026, 12, 17)

    private func make(year: Int? = nil, month: Int? = nil, compareYear: Int? = nil, compareMonth: Int? = nil) -> SpendingQuery? {
        SpendingQueryFactory.make(
            year: year, month: month, compareYear: compareYear, compareMonth: compareMonth, category: nil, now: now
        )
    }

    func testMonthComparisonInheritsWhatTheComparisonLeavesOut() {
        XCTAssertEqual(
            make(year: 2025, month: 12, compareYear: 2024),
            SpendingQuery(period: .month(year: 2025, month: 12), comparison: .month(year: 2024, month: 12))
        )
    }

    func testInvalidValuesAreRejectedNotClamped() {
        XCTAssertNil(make())
        XCTAssertNil(make(year: 1850))
        XCTAssertNil(make(year: 2025, month: 13))
        XCTAssertNil(make(year: 2025, month: 0))
        XCTAssertNil(make(year: 2025, month: 12, compareYear: 3000))
    }

    func testMonthWithoutYearUsesTheLatestOneThatBegan() {
        XCTAssertEqual(make(month: 3), SpendingQuery(period: .month(year: 2026, month: 3)))
    }

    func testBlankCategoryIsDropped() {
        let query = SpendingQueryFactory.make(
            year: 2025, month: nil, compareYear: nil, compareMonth: nil, category: "  ", now: now
        )
        XCTAssertNil(query?.categoryName)
    }
}

final class SpendingQuestionParserEdgeTests: XCTestCase {
    private let categories: [SpendCategory] = ExpenseCategory.allCases.map(SpendCategory.builtIn)
    private let now = day(2026, 12, 17)

    private func parse(_ text: String) -> SpendingQuery? {
        SpendingQuestionParser.parse(text, categories: categories, now: now, calendar: AppPreferences.calendar)
    }

    func testMonthOfARelativeYearIsOnePeriod() {
        XCTAssertEqual(parse("ile wydałem w grudniu zeszłego roku"), SpendingQuery(period: .month(year: 2025, month: 12)))
        XCTAssertEqual(parse("spending in march this year"), SpendingQuery(period: .month(year: 2026, month: 3)))
    }

    func testAnUnknownCategoryIsNotIgnored() {
        XCTAssertNil(parse("ile wydałem na kawę w 2025"))
        XCTAssertNil(parse("how much did I spend on coffee in 2025"))
        XCTAssertEqual(parse("how much did I spend on december 2025"), SpendingQuery(period: .month(year: 2025, month: 12)))
    }

    func testAnArticleBeforeAnUnknownCategoryDoesNotHideIt() {
        XCTAssertNil(parse("How much did I spend on the car in 2025?"))
        XCTAssertEqual(parse("how much did I spend in the month of december 2025"), SpendingQuery(period: .month(year: 2025, month: 12)))
        XCTAssertEqual(parse("how much did I spend for the last month"), SpendingQuery(period: .month(year: 2026, month: 11)))
    }

    func testAnUnsupportedYearIsNotReplacedByTheCurrentOne() {
        XCTAssertNil(parse("how much did I spend in december 1850"))
    }

    func testWordsOfARelativePeriodAreNotACategoryName() {
        let custom = CustomCategory(id: UUID(), ownerId: TestUser.alice, name: "This", symbol: "star", colorHex: "#FFFFFF")
        let query = SpendingQuestionParser.parse(
            "how much did I spend this month", categories: [.custom(custom)], now: now, calendar: AppPreferences.calendar
        )
        XCTAssertEqual(query, SpendingQuery(period: .month(year: 2026, month: 12)))
    }

    func testPartsOfAPeriodAndRangesAreNotAnsweredAsWholePeriods() {
        XCTAssertNil(parse("how much did I spend in the first week of December 2025"))
        XCTAssertNil(parse("spending from January to March 2025"))
        XCTAssertNil(parse("ile wydałem od stycznia do marca 2025"))
    }

    func testTheEnglishVerbDoIsNotReadAsUntil() {
        XCTAssertEqual(parse("How much do I spend in December 2025?"), SpendingQuery(period: .month(year: 2025, month: 12)))
        XCTAssertNil(parse("ile wydałem do marca 2025"))
    }

    func testShortCategoryNamesMatchInFull() {
        let food = CustomCategory(id: UUID(), ownerId: TestUser.alice, name: "Food", symbol: "fork.knife", colorHex: "#FFFFFF")
        let query = SpendingQuestionParser.parse(
            "Food spending in 2025", categories: [.custom(food)], now: now, calendar: AppPreferences.calendar
        )
        XCTAssertEqual(query, SpendingQuery(period: .year(2025), categoryName: "Food"))
    }

    func testASingleDayIsNeverAnsweredAsItsMonth() {
        for question in [
            "Ile wydałem 15 grudnia 2025?", "ile wydałem 15.12.2025", "spending on 2025-12-15",
            "how much did I spend on December 15, 2025", "how much on the 15th of December 2025", "ile wydałem wczoraj",
        ] {
            XCTAssertTrue(SpendingQuestionParser.asksForExactDay(question), question)
            XCTAssertNil(parse(question), question)
        }
    }

    func testWholeMonthControlStillWorks() {
        let question = "Ile wydałem w grudniu 2025?"
        XCTAssertFalse(SpendingQuestionParser.asksForExactDay(question))
        XCTAssertEqual(parse(question), SpendingQuery(period: .month(year: 2025, month: 12)))
        XCTAssertFalse(SpendingQuestionParser.asksForExactDay("how much did I spend in 2025"))
    }
}
