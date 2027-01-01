import XCTest
@testable import Loam

/// Thursday, 17 December 2026, with weeks that start on Monday.
private let now = day(2026, 12, 17)
private let calendar: Calendar = {
    var calendar = AppPreferences.calendar
    calendar.firstWeekday = 2
    return calendar
}()

private func custom(_ name: String) -> SpendCategory {
    .custom(CustomCategory(id: UUID(), ownerId: TestUser.alice, name: name, symbol: "star", colorHex: "#FFFFFF"))
}

private func days(_ from: (Int, Int, Int), _ through: (Int, Int, Int)) -> SpendingPeriod {
    .days(
        from: SpendingDay(year: from.0, month: from.1, day: from.2),
        through: SpendingDay(year: through.0, month: through.1, day: through.2)
    )
}

private let december = SpendingPeriod.month(year: 2026, month: 12)
private let november = SpendingPeriod.month(year: 2026, month: 11)

class SpendingQuestionTestCase: XCTestCase {
    fileprivate func read(
        _ text: String, categories: [SpendCategory] = ExpenseCategory.allCases.map(SpendCategory.builtIn), after previous: SpendingQuery? = nil,
        now: Date = now
    ) -> SpendingQuestionParser.Reading {
        SpendingQuestionParser.read(text, categories: categories, previous: previous, now: now, calendar: calendar)
    }

    fileprivate func parse(
        _ text: String, categories: [SpendCategory] = ExpenseCategory.allCases.map(SpendCategory.builtIn), after previous: SpendingQuery? = nil,
        now: Date = now
    ) -> SpendingQuery? {
        guard case let .query(query) = read(text, categories: categories, after: previous, now: now) else { return nil }
        return query
    }
}

final class SpendingQuestionPeriodTests: SpendingQuestionTestCase {
    private func assertPeriod(_ text: String, _ period: SpendingPeriod, vs comparison: SpendingPeriod? = nil, line: UInt = #line) {
        let query = parse(text)
        XCTAssertEqual(query?.period, period, text, line: line)
        XCTAssertEqual(query?.comparison, comparison, text, line: line)
        XCTAssertEqual(query?.filter, SpendingFilter(), text, line: line)
    }

    func testMonthsAndYears() {
        assertPeriod("ile wydałem w marcu 2025", .month(year: 2025, month: 3))
        assertPeriod("Ile wydałam w 2025 roku?", .year(2025))
        assertPeriod("spending in 2025 december", .month(year: 2025, month: 12))
        assertPeriod("ile wydałem w grudniu zeszłego roku", .month(year: 2025, month: 12))
        assertPeriod("spending in march this year", .month(year: 2026, month: 3))
        assertPeriod("ile wydałem w tym miesiącu", december)
        assertPeriod("how much did I spend for the last month", november)
        assertPeriod("ile wydałem w ostatnim miesiącu", november)
    }

    func testToDateStopsToday() {
        let month = days((2026, 12, 1), (2026, 12, 17)), year = days((2026, 1, 1), (2026, 12, 17))
        assertPeriod("ile wydałem od początku roku", year)
        assertPeriod("how much did I spend year to date", year)
        assertPeriod("ile wydałem od początku miesiąca", month)
        assertPeriod("spending month to date", month)
        assertPeriod("how much have I spent since the start of the month", month)
        // What it is compared with stops on the same day.
        assertPeriod("wydatki od początku roku vs zeszły rok", year, vs: days((2025, 1, 1), (2025, 12, 17)))
        assertPeriod("spending year to date vs 2025", year, vs: days((2025, 1, 1), (2025, 12, 17)))
        assertPeriod("wydatki od początku miesiąca vs zeszły miesiąc", month, vs: days((2026, 11, 1), (2026, 11, 17)))
        XCTAssertEqual(parse("co się zmieniło od początku miesiąca")?.comparison, days((2026, 11, 1), (2026, 11, 17)))
        let toDate = parse("spending month to date")
        XCTAssertEqual(parse("and why?", after: toDate)?.comparison, days((2026, 11, 1), (2026, 11, 17)))
        XCTAssertEqual(parse("and why?", after: parse("spending from 1 to 17 December"))?.comparison, days((2026, 11, 14), (2026, 11, 30)))
        XCTAssertNil(parse("and in November?", after: toDate)?.wholePeriod)
    }

    func testTheLatest29FebruaryIsFound() {
        assertPeriod("spending on 29 February", days((2024, 2, 29), (2024, 2, 29)))
        XCTAssertNil(parse("spending on 29 February 2025"))
        XCTAssertNil(parse("spending on 31 April"))
    }

    func testMonthWithoutYearMeansTheLatestOneThatBegan() {
        assertPeriod("ile wydałem w listopadzie", november)
        assertPeriod("ile wydałem w styczniu", .month(year: 2026, month: 1))
        XCTAssertEqual(parse("ile w grudniu", now: day(2026, 2, 1))?.period, .month(year: 2025, month: 12))
        XCTAssertEqual(parse("spending last month", now: day(2026, 1, 5))?.period, .month(year: 2025, month: 12))
    }

    func testWithoutAPeriodItIsTheMonthInProgress() {
        assertPeriod("ile wydałem", december)
        assertPeriod("How much have I spent so far?", december)
    }

    func testSingleDays() {
        assertPeriod("ile wydałem dzisiaj", days((2026, 12, 17), (2026, 12, 17)))
        assertPeriod("how much did I spend yesterday", days((2026, 12, 16), (2026, 12, 16)))
        for text in [
            "Ile wydałem 15 grudnia 2025?", "ile wydałem 15.12.2025", "spending on 2025-12-15",
            "how much did I spend on December 15, 2025", "how much on the 15th of December 2025",
        ] {
            assertPeriod(text, days((2025, 12, 15), (2025, 12, 15)))
        }
        assertPeriod("ile wydałem 20 grudnia", days((2025, 12, 20), (2025, 12, 20)))
        XCTAssertNil(parse("ile wydałem 31 lutego 2025"))
    }

    func testNamedWeekdaysAreTheLatestOnes() {
        assertPeriod("ile wydałem w poniedziałek", days((2026, 12, 14), (2026, 12, 14)))
        assertPeriod("ile wydałem w czwartek", days((2026, 12, 17), (2026, 12, 17)))
        assertPeriod("spending last Thursday", days((2026, 12, 10), (2026, 12, 10)))
        assertPeriod("ile wydałem od poniedziałku", days((2026, 12, 14), (2026, 12, 17)))
    }

    func testWeeksAndWeekends() {
        assertPeriod("ile wydałem w tym tygodniu", days((2026, 12, 14), (2026, 12, 20)))
        assertPeriod("how much did I spend last week", days((2026, 12, 7), (2026, 12, 13)))
        assertPeriod("ile wydałem w zeszły weekend", days((2026, 12, 12), (2026, 12, 13)))
        XCTAssertEqual(parse("ile wydałem w ten weekend", now: day(2026, 12, 20))?.period, days((2026, 12, 19), (2026, 12, 20)))
        XCTAssertEqual(parse("ile wydałem w zeszły weekend", now: day(2026, 12, 20))?.period, days((2026, 12, 12), (2026, 12, 13)))
    }

    func testRollingPeriods() {
        assertPeriod("ile wydałem przez ostatnie 7 dni", days((2026, 12, 11), (2026, 12, 17)))
        assertPeriod("spending in the last three months", days((2026, 10, 1), (2026, 12, 31)))
        assertPeriod("how much did I spend a year ago", .month(year: 2025, month: 12))
        assertPeriod("how much did I spend a month ago", november)
        assertPeriod("ile wydałem 3 miesiące temu", .month(year: 2026, month: 9))
        assertPeriod("how much did I spend two weeks ago", days((2026, 11, 30), (2026, 12, 6)))
        assertPeriod("ile wydałem dwa dni temu", days((2026, 12, 15), (2026, 12, 15)))
        assertPeriod("how much do I spend a year", .year(2026))
        assertPeriod("how much did I spend in december '25", .month(year: 2025, month: 12))
        assertPeriod("spending on Nov 5th", days((2026, 11, 5), (2026, 11, 5)))
        assertPeriod("spending December 1st to 10th", days((2026, 12, 1), (2026, 12, 10)))
        assertPeriod("ile wydałem ostatnio", days((2026, 11, 18), (2026, 12, 17)))
    }

    func testQuarters() {
        assertPeriod("ile wydałem w pierwszym kwartale 2025", days((2025, 1, 1), (2025, 3, 31)))
        assertPeriod("spending in Q4", days((2026, 10, 1), (2026, 12, 31)))
        assertPeriod("how much did I spend last quarter", days((2026, 7, 1), (2026, 9, 30)))
    }

    func testRanges() {
        assertPeriod("ile wydałem od stycznia do marca 2025", days((2025, 1, 1), (2025, 3, 31)))
        assertPeriod("spending from January to March 2025", days((2025, 1, 1), (2025, 3, 31)))
        assertPeriod("how much did I spend between November and January", days((2025, 11, 1), (2026, 1, 31)))
        assertPeriod("ile wydałem od 1 do 15 marca", days((2026, 3, 1), (2026, 3, 15)))
        assertPeriod("wydatki 1-15 marca 2025", days((2025, 3, 1), (2025, 3, 15)))
        assertPeriod("how much did I spend from March 2025 to May", days((2025, 3, 1), (2025, 5, 31)))
        assertPeriod("ile wydałem od listopada 2024 do stycznia", days((2024, 11, 1), (2025, 1, 31)))
        assertPeriod("ile wydałem od października", days((2026, 10, 1), (2026, 12, 17)))
        assertPeriod("wydatki od 01.12.2025 do 24.12.2025", days((2025, 12, 1), (2025, 12, 24)))
    }

    func testComparisons() {
        for text in [
            "Ile wydałem w grudniu 2025 względem grudnia 2024?", "ile wydalem w grudniu 2025 wzgledem 2024",
            "How much did I spend in December 2025 vs December 2024?",
        ] {
            assertPeriod(text, .month(year: 2025, month: 12), vs: .month(year: 2024, month: 12))
        }
        assertPeriod("Ten miesiąc a poprzedni miesiąc", december, vs: november)
        assertPeriod("this year vs last year", .year(2026), vs: .year(2025))
        assertPeriod("december vs last year", december, vs: .month(year: 2025, month: 12))
        assertPeriod("Compare spending from January to March 2025 with 2024", days((2025, 1, 1), (2025, 3, 31)), vs: days((2024, 1, 1), (2024, 3, 31)))
        assertPeriod("porównaj wydatki od stycznia do marca 2025 z 2024", days((2025, 1, 1), (2025, 3, 31)), vs: days((2024, 1, 1), (2024, 3, 31)))
        assertPeriod("różnica między październikiem a listopadem", .month(year: 2026, month: 10), vs: november)
        assertPeriod("what is the difference in spending between October and November", .month(year: 2026, month: 10), vs: november)
        assertPeriod("compare January to March 2025 with 2024", days((2025, 1, 1), (2025, 3, 31)), vs: days((2024, 1, 1), (2024, 3, 31)))
        assertPeriod("porównaj październik z listopadem", .month(year: 2026, month: 10), vs: november)
    }

    func testTwoPeriodsJoinedByAndAreAddedUp() {
        let both = days((2026, 11, 1), (2026, 12, 31))
        assertPeriod("Ile wydałem w listopadzie i grudniu?", both)
        assertPeriod("How much did I spend in December and November?", both)
        assertPeriod("ile wydałem w grudniu 2025 i styczniu 2026", days((2025, 12, 1), (2026, 1, 31)))
        assertPeriod("how much in October and November 2025", days((2025, 10, 1), (2025, 11, 30)))
        assertPeriod("Ile wydałem wczoraj i dzisiaj?", days((2026, 12, 16), (2026, 12, 17)))
        XCTAssertEqual(read("ile wydałem w marcu i maju"), .unsupported)
        XCTAssertEqual(read("ile wydałem w październiku, listopadzie i grudniu"), .unsupported)
        XCTAssertEqual(read("ile wydałem w zeszłym miesiącu a ile w tym"), .unsupported)
    }

    func testComparingAcrossNewYear() {
        let january = parse("porównaj grudzień ze styczniem", now: day(2027, 1, 10))
        XCTAssertEqual(january?.period, december)
        XCTAssertEqual(january?.comparison, .month(year: 2027, month: 1))
        let quarter = parse("Q1 vs Q4", now: day(2027, 2, 10))
        XCTAssertEqual(quarter?.period, days((2027, 1, 1), (2027, 3, 31)))
        XCTAssertEqual(quarter?.comparison, days((2026, 10, 1), (2026, 12, 31)))
        assertPeriod("spending on 1 March 2025 vs 2 March", days((2025, 3, 1), (2025, 3, 1)), vs: days((2025, 3, 2), (2025, 3, 2)))
        assertPeriod("from 1 December 2026 to 1 December 2026", days((2026, 12, 1), (2026, 12, 1)))
        assertPeriod("march 2025 vs april", .month(year: 2025, month: 3), vs: .month(year: 2025, month: 4))
    }

    func testComparingWithOnePeriodMeansAgainstNow() {
        assertPeriod("compare with last month", december, vs: november)
        assertPeriod("compare my spending with last month", december, vs: november)
        assertPeriod("porównaj wydatki z zeszłym miesiącem", december, vs: november)
        assertPeriod("porównaj wydatki z października", .month(year: 2026, month: 10))
        assertPeriod("did I spend more than last week", days((2026, 12, 14), (2026, 12, 20)), vs: days((2026, 12, 7), (2026, 12, 13)))
        assertPeriod("czy wydałem więcej niż wczoraj", days((2026, 12, 17), (2026, 12, 17)), vs: days((2026, 12, 16), (2026, 12, 16)))
        assertPeriod("czy wydałem więcej niż w zeszłym miesiącu", december, vs: november)
        assertPeriod("wydałem więcej od zeszłego miesiąca?", december, vs: november)
        assertPeriod("czy wydaję więcej niż rok temu", december, vs: .month(year: 2025, month: 12))
        assertPeriod("porównaj ten miesiąc z zeszłym", december, vs: november)
        assertPeriod("ile wydałem w tym miesiącu w porównaniu do zeszłego", december, vs: november)
        assertPeriod("porównaj ten rok z poprzednim", .year(2026), vs: .year(2025))
        assertPeriod("did I spend more than last year", .year(2026), vs: .year(2025))
    }

    func testPartsItCannotAnswerAreRefusedRatherThanDropped() {
        for text in [
            "how much did I spend in the first week of December 2025", "wydatki ponad 100 zł w grudniu", "ile wydałem do marca 2025",
            "expenses over 50 in November", "ile zaoszczędziłem w listopadzie", "ile nie wydałem w grudniu", "ile wydałem w weekendy", "czy wydaję za dużo", "ile mogę jeszcze wydać",
            "how much can I spend this month", "kto wydał najwięcej", "ile średnio wydaję rocznie", "average spending per year", "czy wydaję więcej niż zwykle",
        ] {
            XCTAssertEqual(read(text), .unsupported, text)
        }
        XCTAssertNil(parse("how much did I spend in december 1850"))
        XCTAssertEqual(read("styczeń luty marzec"), .unclear)
        XCTAssertEqual(read("co słychać"), .unclear)
        XCTAssertEqual(read("?!"), .unclear)
    }
}

final class SpendingQuestionKindTests: SpendingQuestionTestCase {
    private func assertKind(_ text: String, _ kind: SpendingQuery.Kind, _ period: SpendingPeriod? = nil, line: UInt = #line) {
        let query = parse(text)
        XCTAssertEqual(query?.kind, kind, text, line: line)
        XCTAssertEqual(query?.filter, SpendingFilter(), text, line: line)
        if let period { XCTAssertEqual(query?.period, period, text, line: line) }
    }

    func testTopLists() {
        assertKind("Na co wydaję najwięcej?", .ranking(.category), december)
        assertKind("What do I spend the most on?", .ranking(.category), december)
        assertKind("pokaż podział na kategorie w listopadzie", .ranking(.category), november)
        XCTAssertEqual(parse("spending by category at Lidl"), SpendingQuery(period: december, filter: SpendingFilter(names: ["Lidl"]), kind: .ranking(.category)))
        XCTAssertEqual(parse("top 3 shops: Lidl vs Biedronka vs Aldi vs Netto")?.limit, 3)
        assertKind("wydatki według kategorii", .ranking(.category), december)
        assertKind("W której kategorii wydaję najwięcej?", .ranking(.category), december)
        assertKind("spending per category in november", .ranking(.category), november)
        assertKind("W którym sklepie wydaję najwięcej?", .ranking(.merchant), december)
        assertKind("Kiedy wydałem najwięcej?", .ranking(.day), december)
        assertKind("When did I spend the most last month?", .ranking(.day), november)
        assertKind("Gdzie wydaję najwięcej w tym roku?", .ranking(.merchant), .year(2026))
        assertKind("top shops last month", .ranking(.merchant), november)
        assertKind("w jakich sklepach wydaję najwięcej", .ranking(.merchant))
        assertKind("Jakie były moje największe wydatki w listopadzie?", .largest, november)
        assertKind("most expensive purchases this year", .largest, .year(2026))
        assertKind("Co kupiłem wczoraj?", .largest, days((2026, 12, 16), (2026, 12, 16)))
        assertKind("top 3 expenses", .largest, december)
        XCTAssertEqual(parse("3 największe wydatki")?.limit, 3)
        XCTAssertEqual(parse("top 10 expenses this year")?.limit, 10)
    }

    func testAveragesAndCounts() {
        assertKind("ile średnio wydaję dziennie", .average(.day), december)
        assertKind("How much do I spend per day on average?", .average(.day))
        assertKind("ile wydaję miesięcznie", .average(.month), days((2026, 7, 1), (2026, 12, 31)))
        assertKind("what's my average monthly spending", .average(.month))
        assertKind("średni tygodniowy wydatek", .average(.week))
        assertKind("how many expenses did I have in November", .count, november)
    }

    func testOverTime() {
        assertKind("W którym miesiącu wydałem najwięcej w 2026?", .ranking(.month), .year(2026))
        assertKind("how is my spending changing month by month", .ranking(.month), days((2026, 7, 1), (2026, 12, 31)))
        assertKind("W jaki dzień tygodnia wydaję najwięcej?", .ranking(.weekday), days((2026, 10, 1), (2026, 12, 31)))
        assertKind("którego dnia wydałem najwięcej w listopadzie", .ranking(.day), november)
    }

    func testChangesAndForecast() throws {
        let why = try XCTUnwrap(parse("Dlaczego wydałem więcej niż w zeszłym miesiącu?"))
        XCTAssertEqual(why, SpendingQuery(period: december, comparison: november, kind: .changes))
        XCTAssertEqual(parse("what changed in November?")?.comparison, .month(year: 2026, month: 10))
        assertKind("Ile wydam do końca miesiąca?", .forecast, december)
        assertKind("how much will I spend by the end of the month", .forecast, december)
        XCTAssertEqual(read("ile wydam do końca roku"), .unsupported)
    }

    func testSummaryAndBalances() {
        assertKind("Podsumuj listopad", .summary, november)
        assertKind("Podsumowanie roku", .summary, .year(2026))
        assertKind("give me a summary of this month", .summary, december)
        assertKind("Kto mi wisi kasę?", .balances)
        assertKind("how much do I owe", .balances)
        XCTAssertEqual(parse("Who owes me except Tom?")?.filter, SpendingFilter(excludedNames: ["Tom"]))
        XCTAssertEqual(parse("Who owes Will?")?.filter.names, ["Will"])
        XCTAssertEqual(parse("Does May owe me?"), parse("Does Tom owe me?").map { SpendingQuery(period: $0.period, filter: SpendingFilter(names: ["May"]), kind: .balances) })
        XCTAssertEqual(parse("Ile wisi mi Jan?")?.filter.names, ["Jan"])
        XCTAssertEqual(parse("and April?", after: parse("Who owes me?"))?.filter.names, ["April"])
        XCTAssertEqual(read("What was my balance in May?"), .unsupported)
        XCTAssertEqual(read("What was my balance on 1 May?"), .unsupported)
        XCTAssertEqual(parse("Who owes me?")?.filter.names, [])
        XCTAssertEqual(read("who owes me for groceries"), .unsupported)
        XCTAssertEqual(read("kto mi wisi za listopad"), .unsupported)
        XCTAssertEqual(parse("ile wisi mi Philip")?.filter.names, ["Philip"])
    }
}

final class SpendingQuestionFilterTests: SpendingQuestionTestCase {
    func testCategoriesByNameEndingOrEverydayWord() {
        XCTAssertEqual(parse("ile wydałem na \(ExpenseCategory.transport.displayName.lowercased()) w grudniu 2025")?.filter.categories, [.builtIn(.transport)])
        XCTAssertEqual(parse("ile wydałem na restauracje")?.filter.categories, [.builtIn(.dining)])
        XCTAssertEqual(parse("ile poszło na jedzenie w listopadzie")?.filter.categories, [.builtIn(.groceries), .builtIn(.dining)])
        XCTAssertEqual(parse("ile wydałem na jedzenie na mieście")?.filter.categories, [.builtIn(.dining)])
        XCTAssertEqual(parse("spending on groceries and transport")?.filter.categories, [.builtIn(.groceries), .builtIn(.transport)])
        let coffee = custom("Kawa")
        XCTAssertEqual(parse("ile wydałem na kawę", categories: [coffee])?.filter.categories, [coffee])
        let food = custom("Food")
        XCTAssertEqual(parse("Food spending in 2025", categories: [food])?.filter.categories.first, food)
    }

    func testWordsOfAPeriodAreNotACategoryName() {
        XCTAssertEqual(parse("how much did I spend this month", categories: [custom("This")]), SpendingQuery(period: december))
    }

    func testAnythingElseIsSearchedForNeverIgnored() {
        XCTAssertEqual(parse("ile wydałem w Biedronce w listopadzie"), SpendingQuery(period: november, filter: SpendingFilter(names: ["Biedronce"])))
        XCTAssertEqual(parse("how much did I spend on the car in 2025?"), SpendingQuery(period: .year(2025), filter: SpendingFilter(names: ["car"])))
        for text in ["How much at Travel Planet this year", "how much at travel planet this year", "ile wydałem w Travel Planet w tym roku"] {
            XCTAssertEqual(parse(text)?.filter.names.map { $0.lowercased() }, ["travel planet"], text)
        }
        for text in ["How much at New Balance?", "ile wydałem w New Balance", "New Balance last month?", "spending on New Balance"] {
            XCTAssertEqual(parse(text)?.filter.names, ["New Balance"], text)
            XCTAssertEqual(parse(text)?.kind, .total, text)
        }
        XCTAssertEqual(parse("How much at The Body Shop?")?.filter.names, ["Body Shop"])
        XCTAssertEqual(parse("How much did I spend at Under Armour?")?.filter.names, ["Under Armour"])
        XCTAssertEqual(parse("ile wydałem w Under Armour w listopadzie")?.filter.names, ["Under Armour"])
        XCTAssertEqual(parse("spending without Under Armour")?.filter, SpendingFilter(excludedNames: ["Under Armour"]))
        for text in ["spending under 100 zł", "spending at Lidl under 100 zł", "spending at Under Armour under 100 zł"] { XCTAssertNil(parse(text), text) }
        XCTAssertEqual(parse("spending without New Balance")?.filter, SpendingFilter(excludedNames: ["New Balance"]))
        for text in ["What is my balance?", "Who has a balance with Tom?"] {
            XCTAssertEqual(parse(text)?.kind, .balances, text)
            XCTAssertEqual(parse(text)?.filter.categories, [], text)
        }
        XCTAssertEqual(parse("how much at Lidl on groceries")?.filter, SpendingFilter(categories: [.builtIn(.groceries)], names: ["Lidl"]))
        // A shop that starts like a word about spending is still searched for.
        XCTAssertEqual(parse("how much did I spend at Costa")?.filter.names, ["Costa"])
        XCTAssertEqual(parse("Biedronka")?.filter.names, ["Biedronka"])
        XCTAssertEqual(parse("wydatki w Media Markt w tym roku")?.filter.names, ["Media Markt"])
        XCTAssertEqual(parse("Ile razy byłem w Żabce w tym miesiącu?"), SpendingQuery(period: december, filter: SpendingFilter(names: ["Żabce"]), kind: .count))
        XCTAssertEqual(parse("When did I last shop at New Balance?")?.filter.names, ["New Balance"])
        XCTAssertEqual(parse("How many times did I shop at Lidl?")?.filter.names, ["Lidl"])
        let last = parse("Kiedy ostatnio byłem w Ikei?")
        XCTAssertEqual(last?.kind, .lastTime)
        XCTAssertEqual(last?.filter.names, ["Ikei"])
        XCTAssertEqual(last?.period, days((2026, 1, 1), (2026, 12, 31)).isEqualYear)
    }

    func testOneCategoryIsBrokenDownByShop() {
        XCTAssertEqual(parse("na co wydaję najwięcej w kategorii transport")?.kind, .ranking(.merchant))
        XCTAssertEqual(parse("gdzie wydaję najwięcej na jedzenie")?.kind, .ranking(.merchant))
    }

    func testExclusions() {
        XCTAssertEqual(parse("ile wydałem bez czynszu w listopadzie"), SpendingQuery(period: november, filter: SpendingFilter(excludedNames: ["czynszu"])))
        XCTAssertEqual(parse("how much did I spend this year except travel")?.filter.excludedCategories, [.builtIn(.travel)])
        XCTAssertEqual(parse("ile wydałem na jedzenie bez Biedronki")?.filter, SpendingFilter(
            categories: [.builtIn(.groceries), .builtIn(.dining)], excludedNames: ["Biedronki"]
        ))
        XCTAssertEqual(parse("How much did I spend in November without rent and without Netflix?")?.filter, SpendingFilter(excludedNames: ["rent", "Netflix"]))
        XCTAssertEqual(parse("spending this month without Bank of America")?.filter.excludedNames, ["Bank America"])
        XCTAssertEqual(parse("spending without rent, Netflix")?.filter.excludedNames, ["rent", "Netflix"])
        let groceries = SpendingFilter(categories: [.builtIn(.groceries)], excludedNames: ["Lidl"])
        XCTAssertEqual(parse("Without Lidl, how much did I spend on groceries in November?")?.filter, groceries)
        let shopping = SpendingFilter(excludedCategories: [.builtIn(.shopping)])
        XCTAssertEqual(parse("How much did I spend this month without shopping?")?.filter, shopping)
        XCTAssertEqual(parse("ile wydałem bez zakupów w listopadzie"), SpendingQuery(period: november, filter: shopping))
        XCTAssertEqual(parse("ile wydałem na zakupy")?.filter, SpendingFilter(categories: [.builtIn(.shopping)]))
        XCTAssertEqual(parse("how much did I spend on shopping")?.filter, SpendingFilter(categories: [.builtIn(.shopping)]))
        XCTAssertEqual(parse("without shopping, how much did I spend on transport")?.filter, SpendingFilter(
            categories: [.builtIn(.transport)], excludedCategories: [.builtIn(.shopping)]
        ))
        XCTAssertEqual(parse("spending without shopping and Netflix")?.filter, SpendingFilter(excludedCategories: [.builtIn(.shopping)], excludedNames: ["Netflix"]))
        XCTAssertEqual(parse("spending this month without shopping at Lidl")?.filter, SpendingFilter(excludedNames: ["Lidl"]))
        XCTAssertEqual(parse("bez Lidla ile wydałem na spożywcze")?.filter.categories, [.builtIn(.groceries)])
        XCTAssertEqual(parse("ile wydałem bez wydatków na transport i na podróże")?.filter, SpendingFilter(excludedCategories: [.builtIn(.transport), .builtIn(.travel)]))
    }

    func testSeveralNames() {
        XCTAssertEqual(parse("ile wydałem na kawę i herbatę")?.filter.names, ["kawę", "herbatę"])
        XCTAssertEqual(parse("ile na kawę ze Starbucksa")?.filter.names, ["kawę Starbucksa"])
        XCTAssertEqual(parse("ile wydałem bez czynszu i Media Markt")?.filter.excludedNames, ["czynszu", "Media Markt"])
    }

    func testTwoThingsComparedStandSideBySide() throws {
        for text in ["Lidl czy Biedronka, gdzie wydaję więcej?", "Lidl vs Biedronka", "porównaj Lidl i Biedronka", "Compare Lidl with Biedronka", "porównaj Lidl z Biedronka"] {
            XCTAssertEqual(parse(text), SpendingQuery(
                period: december, filter: SpendingFilter(names: ["Lidl", "Biedronka"]), kind: .ranking(.merchant)
            ), text)
        }
        let categories = try XCTUnwrap(parse("How much more did I spend on groceries than transport"))
        XCTAssertEqual(categories.filter.categories, [.builtIn(.groceries), .builtIn(.transport)])
        XCTAssertEqual(categories.kind, .ranking(.category))
        XCTAssertEqual(parse("and in November?", after: categories)?.kind, .ranking(.category))
        XCTAssertEqual(read("transport vs Netflix"), .unsupported)
        // Added up they would need one expense to be both.
        XCTAssertEqual(read("ile wydałem na transport i Netflixa"), .unsupported)
        XCTAssertEqual(parse("ile wydałem na jedzenie w Lidlu")?.filter.names, ["Lidlu"])
    }

    func testFollowUpsKeepTheYearAndTheBalances() throws {
        let march = try XCTUnwrap(parse("ile wydałem w marcu 2025"))
        XCTAssertEqual(parse("a w kwietniu?", after: march)?.period, .month(year: 2025, month: 4))
        XCTAssertEqual(parse("a 5 kwietnia?", after: march)?.period, days((2025, 4, 5), (2025, 4, 5)))
        XCTAssertEqual(parse("and Q2?", after: march)?.period, days((2025, 4, 1), (2025, 6, 30)))
        let last = try XCTUnwrap(parse("ile wydałem w grudniu 2025"))
        XCTAssertEqual(parse("a w styczniu?", after: last)?.period, .month(year: 2026, month: 1))
        let months = try XCTUnwrap(parse("compare November with September"))
        XCTAssertEqual(parse("and why?", after: months), SpendingQuery(period: november, comparison: .month(year: 2026, month: 9), kind: .changes))
        let groceries = try XCTUnwrap(parse("groceries in november"))
        XCTAssertEqual(parse("without Lidl?", after: groceries)?.filter, SpendingFilter(categories: [.builtIn(.groceries)], excludedNames: ["Lidl"]))
        XCTAssertEqual(parse("Without Lidl, how much did I spend?", after: groceries)?.filter, SpendingFilter(excludedNames: ["Lidl"]))
        let compared = parse("compare with october", after: groceries)
        XCTAssertEqual(compared?.period, november)
        XCTAssertEqual(compared?.comparison, .month(year: 2026, month: 10))
        XCTAssertEqual(compared?.filter, groceries.filter)
        let owed = try XCTUnwrap(parse("who owes me"))
        XCTAssertEqual(parse("and Tom?", after: owed)?.kind, .balances)
        XCTAssertEqual(parse("and Tom?", after: owed)?.filter.names, ["Tom"])
        let withoutTom = try XCTUnwrap(parse("and without Tom?", after: owed))
        XCTAssertEqual(withoutTom.kind, .balances)
        XCTAssertEqual(withoutTom.filter, SpendingFilter(excludedNames: ["Tom"]))
        XCTAssertEqual(parse("a bez Anny?", after: withoutTom)?.filter.excludedNames, ["Tom", "Anny"])
        XCTAssertEqual(parse("without May?", after: owed)?.filter, SpendingFilter(excludedNames: ["May"]))
        XCTAssertEqual(parse("a na jedzenie?", after: owed)?.kind, .total)
    }

    func testAFollowUpCanNarrowTheFilterItContinues() throws {
        let first = try XCTUnwrap(parse("wydatki na transport w listopadzie"))
        let second = try XCTUnwrap(parse("a bez Orlenu?", after: first))
        XCTAssertEqual(second.filter, SpendingFilter(categories: [.builtIn(.transport)], excludedNames: ["Orlenu"]))
        XCTAssertEqual(parse("a bez Ubera?", after: second)?.filter.excludedNames, ["Orlenu", "Ubera"])
    }

    func testFollowUpsKeepWhatTheyDoNotMention() throws {
        let first = try XCTUnwrap(parse("ile wydałem na transport w grudniu"))
        let second = try XCTUnwrap(parse("a w listopadzie?", after: first))
        XCTAssertEqual(second, SpendingQuery(period: november, filter: SpendingFilter(categories: [.builtIn(.transport)])))
        XCTAssertEqual(parse("a na jedzenie?", after: second)?.period, november)
        XCTAssertEqual(parse("and the biggest expenses?", after: second)?.kind, .largest)
        XCTAssertEqual(parse("and compared to October?", after: second)?.comparison, .month(year: 2026, month: 10))
        // A complete question starts over.
        XCTAssertEqual(parse("ile wydałem w tym roku", after: second), SpendingQuery(period: .year(2026)))
    }

    func testWordEndings() {
        for (written, saved) in [("biedronce", "biedronka"), ("zabce", "zabka"), ("lidlu", "lidl"), ("kawe", "kawa"), ("netflixa", "netflix"), ("aptece", "apteka")] {
            XCTAssertTrue(SpendingWords.isSame(written, saved), written)
        }
        for (one, other) in [("zabka", "zabawka"), ("train", "trail"), ("kasa", "kask"), ("netto", "netflix"), ("bp", "bpx")] {
            XCTAssertFalse(SpendingWords.isSame(one, other), one)
        }
    }
}

/// Everyday ways to ask, where the words around the question must not turn into a shop to search for.
final class SpendingQuestionPhrasingTests: SpendingQuestionTestCase {
    private func assertReads(_ text: String, _ kind: SpendingQuery.Kind, _ period: SpendingPeriod, after previous: SpendingQuery? = nil, line: UInt = #line) {
        let query = parse(text, after: previous)
        XCTAssertEqual(query?.kind, kind, text, line: line)
        XCTAssertEqual(query?.period, period, text, line: line)
        XCTAssertEqual(query?.filter, SpendingFilter(), text, line: line)
    }

    func testPolishRequests() {
        assertReads("zrób podsumowanie 2026", .summary, .year(2026))
        assertReads("Zrób mi krótkie podsumowanie wydatków za 2026 rok", .summary, .year(2026))
        assertReads("przygotuj raport za listopad", .summary, november)
        assertReads("pokaż mi zestawienie wydatków z listopada", .summary, november)
        assertReads("Mogę prosić o podsumowanie roku 2026?", .summary, .year(2026))
        assertReads("podsumuj cały rok 2025", .summary, .year(2025))
        assertReads("czy możesz pokazać, ile wydałem w listopadzie?", .total, november)
        assertReads("daj znać, ile wydałem w tym miesiącu", .total, december)
        assertReads("oblicz ile poszło w listopadzie", .total, november)
        assertReads("chciałbym zobaczyć największe wydatki w 2026", .largest, .year(2026))
        assertReads("zrób listę największych wydatków", .largest, december)
        assertReads("wygeneruj wykres wydatków w 2026", .ranking(.month), .year(2026))
        assertReads("przygotuj raport według kategorii za listopad", .ranking(.category), november)
        assertReads("Podsumuj, co się zmieniło w listopadzie", .changes, november)
        assertReads("gdzie przepuściłem najwięcej w zeszłym miechu", .ranking(.merchant), november)
    }

    func testEnglishRequests() {
        assertReads("make a summary of 2026", .summary, .year(2026))
        assertReads("Give me a quick recap of last year", .summary, .year(2025))
        assertReads("Create a report for November", .summary, november)
        assertReads("Can I see a summary of 2026?", .summary, .year(2026))
        assertReads("can you show me how much I spent in November", .total, november)
        assertReads("I'd like to know where I spent the most in 2026", .ranking(.merchant), .year(2026))
        assertReads("let me see the biggest expenses in November", .largest, november)
        assertReads("prepare a breakdown of my expenses in 2026", .ranking(.category), .year(2026))
        assertReads("generate a chart of 2026", .ranking(.month), .year(2026))
        // The English "I" doesn't go on from the last question the way the Polish "i" does.
        assertReads("I want to see a summary of 2026", .summary, .year(2026), after: parse("groceries in november"))
    }

    func testRequestsKeepWhatTheyAreAbout() {
        XCTAssertEqual(parse("zrób podsumowanie wydatków w Biedronce w 2026"), SpendingQuery(period: .year(2026), filter: SpendingFilter(names: ["Biedronce"]), kind: .summary))
        XCTAssertEqual(parse("show me a summary of transport in 2026")?.filter.categories, [.builtIn(.transport)])
        XCTAssertEqual(parse("Hej! Zrób listę, kto mi wisi kasę")?.filter, SpendingFilter())
        // Asking politely is fine; asking what may be spent still has no answer.
        XCTAssertEqual(read("can I spend more this month"), .unsupported)
        XCTAssertEqual(read("mogę wydać więcej w tym miesiącu?"), .unsupported)
    }

    func testAShopSpelledLikeARequestWordKeepsItsName() {
        XCTAssertEqual(parse("how much did I spend at Quick in November")?.filter.names, ["Quick"])
        XCTAssertEqual(parse("how much did I spend at quick in November")?.filter.names, ["quick"])
        XCTAssertEqual(parse("ile wydałem w Quick w listopadzie")?.filter.names, ["Quick"])
        XCTAssertEqual(parse("spending without Quick in November")?.filter.excludedNames, ["Quick"])
    }

    func testAReportOfTheYearIsASummary() {
        assertReads("report of the year", .summary, .year(2026))
        assertReads("zestawienie roku", .summary, .year(2026))
        assertReads("raport miesiąca", .summary, december)
    }

    func testAYearNamedTwiceIsOneYear() {
        assertReads("podsumowanie roku 2025", .summary, .year(2025))
        assertReads("how much did I spend in the whole year of 2025", .total, .year(2025))
        assertReads("ile wydałem w marcu roku 2025", .total, .month(year: 2025, month: 3))
        assertReads("ile wydałem przez cały rok", .total, .year(2026))
    }

    func testAnUnknownWordIsLeftOutOnlyWhenNoExpenseHasIt() throws {
        var expense = personalExpense(1000, spentAt: day(2026, 5, 1))
        expense.merchant = "Biedronka"
        let request = try XCTUnwrap(parse("zapodaj podsumowanie 2026"))
        XCTAssertEqual(request.unsureWords, ["zapodaj"])
        let answered = request.leavingOutUnknownWords(in: [expense])
        XCTAssertEqual(answered.query, SpendingQuery(period: .year(2026), kind: .summary))
        XCTAssertEqual(answered.unknown, ["zapodaj"])

        expense.title = "Zapodaj"
        XCTAssertEqual(request.leavingOutUnknownWords(in: [expense]).query.filter.names, ["zapodaj"])

        let narrowed = try XCTUnwrap(parse("zapodaj podsumowanie Biedronki")).leavingOutUnknownWords(in: [])
        XCTAssertEqual(narrowed.query.filter.names, ["Biedronki"])
    }

    func testWhatTheQuestionIsAboutIsNeverLeftOut() {
        for text in [
            "podsumowanie w biedronce", "summary of fuel", "gdzie kupuję kawę", "największe wydatki na kawę i herbatę", "biggest expenses at travel planet",
            "how much did coffee cost", "kiedy ostatnio tankowałem", "ile razy tankowałem w 2026", "kawa w listopadzie",
        ] {
            let query = parse(text)
            XCTAssertEqual(query?.unsureWords, [], text)
            XCTAssertEqual(query?.filter.names.isEmpty, false, text)
        }
    }

    func testNothingFoundOffersAllExpenses() throws {
        let query = try XCTUnwrap(parse("how much did I spend at Lidl in November"))
        XCTAssertEqual(SpendingSuggestion.widening(query).map(\.query), [SpendingQuery(period: november)])
        XCTAssertEqual(SpendingSuggestion.widening(SpendingQuery(period: november)), [])
    }
}

private extension SpendingPeriod {
    /// January to December is written as the year.
    var isEqualYear: SpendingPeriod { .spanning(firstDay, lastDay(calendar: calendar), calendar: calendar) }
}

/// The on-device model only picks words; these are the checks on what it picked.
final class SpendingQuestionDraftTests: XCTestCase {
    private let categories = ExpenseCategory.allCases.map(SpendCategory.builtIn)

    private func query(_ draft: SpendingQuestionDraft, for question: String) -> SpendingQuery? {
        draft.query(for: question, categories: categories, now: now, calendar: calendar)
    }

    func testEveryTopicIsAQuestionTheParserReads() {
        for topic in SpendingQuestionDraft.topics {
            XCTAssertNotNil(query(SpendingQuestionDraft(topic: topic.name), for: "?"), topic.name)
        }
        XCTAssertNil(query(SpendingQuestionDraft(topic: "weather"), for: "?"))
    }

    func testItsWordsAreReadLikeAPersons() {
        let draft = SpendingQuestionDraft(topic: "top shops", period: "last month")
        XCTAssertEqual(query(draft, for: "gdzie przepuściłem hajs w zeszłym miechu"), SpendingQuery(period: november, kind: .ranking(.merchant)))
    }

    func testMadeUpOrDroppedDetailsAreRejected() {
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent", period: "March 2025"), for: "how much in March"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent"), for: "how much in 2025"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent", subject: "coffee"), for: "how much did I spend"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent"), for: "damage at Biedronka"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent"), for: "damage from coffee"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent"), for: "How painful was my coffee habit?"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent", subject: "coffee"), for: "damage from coffee without Starbucks"))
        let twoDays = SpendingQuestionDraft(topic: "total spent", period: "monday", comparedPeriod: "tuesday")
        XCTAssertNil(query(twoDays, for: "spending on monday vs tuesday vs wednesday"))
        XCTAssertNotNil(query(twoDays, for: "damage on monday vs tuesday"))
        XCTAssertNil(query(SpendingQuestionDraft(topic: "total spent", period: "today"), for: "damage today vs yesterday"))
    }
}
