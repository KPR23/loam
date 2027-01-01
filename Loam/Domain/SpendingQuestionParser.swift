#if ASK_LOAM
import Foundation

/// Reads a spending question in Polish or English without a language model, so Loam AI works on every
/// iPhone, also in Polish, which Apple's on-device model doesn't support.
///
/// It accounts for every word. Each one is part of a period, of what is being asked, of a category, or
/// one of the words that change nothing; whatever is left is searched for in titles and shops. So a word it
/// doesn't know leads to "no expenses match …", or is left out with a note when it may be no name at all
/// (`SpendingQuery.unsureWords`), but never to a total that quietly ignored it.
enum SpendingQuestionParser {
    enum Reading: Equatable {
        case query(SpendingQuery)
        /// It asks for something no answer here covers, such as amounts over a limit. Not worth another try with
        /// the on-device model, which would drop that part.
        case unsupported
        /// Not recognisably about spending.
        case unclear
    }

    nonisolated static func parse(
        _ text: String,
        categories: [SpendCategory],
        previous: SpendingQuery? = nil,
        now: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendingQuery? {
        guard case let .query(query) = read(text, categories: categories, previous: previous, now: now, calendar: calendar) else { return nil }
        return query
    }

    /// `previous` is the question answered last, which "and in November?" leans on.
    nonisolated static func read(
        _ text: String,
        categories: [SpendCategory],
        previous: SpendingQuery? = nil,
        now: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> Reading {
        var question = SpendingQuestionWords(text)
        guard !question.words.isEmpty else { return .unclear }
        let limit = question.takeLimit()
        let isAWish = takeOpening(&question)
        // In "I want to see …" the "I" isn't the Polish "and".
        let isFollowUp = previous != nil && question.startsWith(["a", "and", "oraz", "co z", "what about", "how about"] + (isAWish ? [] : ["i"]))

        // "When did I last …" has to go before "last month" is looked for.
        // "When did I spend the most last month" isn't about the last time.
        var kind: SpendingQuery.Kind? = !question.contains(["najwiecej|most"]) && lastTimeRules.contains { question.takeAll($0) } ? .lastTime : nil
        // "rocznie" is a period on its own, but a yearly average isn't one of the averages here.
        guard !asksForYearlyAverage(question) else { return .unsupported }
        var periods = SpendingPeriodReader(now: now, calendar: calendar)
        let people = question.contains(balanceWords) || previous?.kind == .balances && (isFollowUp || question.startsWith(exclusionPhrases)) ? peopleNamedLikeMonths(in: question) : []
        question.use(people)
        guard periods.read(&question) else { return .unclear }
        question.release(people)
        // "Travel Planet", "New Balance" and "Under Armour" are shops, not the travel category, a question about balances or a limit.
        let shopNames = shopNamesWithKnownWords(in: question, among: categories)
        question.use(shopNames)
        kind = kind ?? takeKind(&question)
        question.release(shopNames)
        // The verb, which would otherwise join the name after it.
        _ = question.take(["i|we shop|shopped"])
        // "nie licząc" would otherwise read as a negated question.
        let excluded = takeExclusions(&question)
        guard !periods.isUnsupported, !(periods.hasAny && question.endsWithUnused("w tym")), !question.hasUnusedNumber else { return .unsupported }

        let mentionsMoney = question.contains(spendingWords)
        var filter = SpendingFilter()
        let excludedPlaces = excluded ?? []
        question.use(shopNames)
        guard !question.hasUnused(unsupportedWords) else { return .unsupported }
        let categoryPlaces = takeCategories(&question, excluding: excludedPlaces, among: categories, into: &filter)
        question.release(shopNames)
        let namePlaces = takeText(&question, excluding: excludedPlaces, aboutPeople: kind == .balances || kind == nil && previous?.kind == .balances, into: &filter)
        if excluded != nil, filter.excludedCategories.isEmpty, filter.excludedNames.isEmpty { return .unsupported }

        var comparesThings = false
        switch relation(of: categoryPlaces, and: namePlaces, in: question, comparesPeriods: periods.comparison != nil) {
        case .together: break
        case .compared: comparesThings = true
        case .unsupported: return .unsupported
        }

        // A shop's name on its own is a question too.
        let isJustAName = question.words.count <= 3 && filter.names.reduce(0) { $0 + SpendingWords.split($1).count } == question.words.count
        guard kind != nil || mentionsMoney || periods.hasAny || !filter.categories.isEmpty || isFollowUp || isJustAName || excluded != nil && previous != nil || comparesThings else { return .unclear }
        return answer(
            to: Asked(
                kind: kind, limit: limit, periods: periods, filter: filter,
                comparesThings: comparesThings, mentionsMoney: mentionsMoney, isFollowUp: isFollowUp,
                unsureWords: kind.map(makesSenseWithoutNames) == true ? unsureWords(at: namePlaces, in: question) : []
            ),
            after: previous
        )
    }

    /// What the words of a question came to, before the previous question fills the gaps.
    private struct Asked {
        var kind: SpendingQuery.Kind?
        var limit: Int?
        var periods: SpendingPeriodReader
        var filter: SpendingFilter
        var comparesThings: Bool
        var mentionsMoney: Bool
        var isFollowUp: Bool
        var unsureWords: [String]

        var namesOnlyPeople: Bool { filter == SpendingFilter(names: filter.names, excludedNames: filter.excludedNames) }
    }

    private static func answer(to question: Asked, after previous: SpendingQuery?) -> Reading {
        var asked = question
        // A question that doesn't say what it wants to know continues the previous one: "and in November?", "transport?".
        let continued = asked.isFollowUp || (asked.kind == nil && !asked.mentionsMoney) ? previous : nil
        if let continued, continued.kind == .balances, asked.kind == nil, !asked.mentionsMoney, !asked.periods.hasAny,
           !asked.filter.isEmpty, asked.namesOnlyPeople {
            // "And Tom?" or "and without Tom?" after "who owes me".
            asked.kind = .balances
            asked.filter = asked.filter.continuing(continued.filter)
        }
        // What is owed is a running total: it has no month or category to narrow it to.
        if asked.kind == .balances, asked.periods.hasAny || !asked.namesOnlyPeople { return .unsupported }
        if let continued { asked.periods.lean(on: continued.period) }
        guard asked.comparesThings else { return query(asked, continuing: continued) }

        // Side by side they answer "Lidl or Biedronka?".
        let sideBySide = SpendingQuery.Kind.ranking(asked.filter.categories.isEmpty ? .merchant : .category)
        guard asked.kind == nil || asked.kind == .ranking(.merchant) || asked.kind == .ranking(.category) else { return .unsupported }
        let period = asked.periods.period ?? continued?.period ?? defaultPeriod(for: sideBySide, asked.periods)
        return .query(SpendingQuery(period: period, filter: asked.filter, kind: sideBySide, limit: asked.limit))
    }

    private static func asksForYearlyAverage(_ question: SpendingQuestionWords) -> Bool {
        guard question.contains(["srednio|srednia|srednie|sredni|przecietnie|average|avg"]) else { return false }
        if question.contains(["rocznie|roczny|roczna|roczne|yearly|annual|annually", "per|each|every year", "na rok"]) { return true }
        return question.contains(["a year"]) && !question.contains(["a year ago"])
    }

    private enum Relation {
        /// One thing, or several added up.
        case together
        /// "Lidl vs Biedronka".
        case compared
        case unsupported
    }

    /// How the categories and names in a question go together, from the words between them.
    private static func relation(
        of categories: [Int], and names: [Int], in question: SpendingQuestionWords, comparesPeriods: Bool
    ) -> Relation {
        let places = (categories + names).sorted()
        var isCompared = false
        for (first, second) in zip(places, places.dropFirst()) {
            let between = Set(question.words[(first + 1)..<second].map(\.normalized))
            if !between.isDisjoint(with: thingComparers) { isCompared = true }
            // "Transport and Netflix" would need both filters at once; "coffee at Starbucks" does.
            if categories.contains(first) != categories.contains(second), !between.isDisjoint(with: joiners) { return .unsupported }
        }
        let separate = Set(places).count > 1 && zip(places, places.dropFirst()).contains { $1 > $0 + 1 || question.words[$1].isAfterComma }
        if separate, !comparesPeriods, question.contains(["porown*|compar*|roznic*|difference"]) { isCompared = true }
        guard isCompared else { return .together }
        return comparesPeriods || !categories.isEmpty && !names.isEmpty ? .unsupported : .compared
    }

    static let joiners: Set<String> = ["i", "oraz", "lub", "albo", "and", "or"]
    static let thingComparers: Set<String> = ["vs", "versus", "niz", "than", "czy", "wzgledem", "against"]

    // MARK: Putting it together

    private static func query(_ question: Asked, continuing previous: SpendingQuery?) -> Reading {
        let (asked, periods) = (question.kind, question.periods)
        let previous = previous?.kind == .balances ? nil : previous
        var kind = asked ?? previous?.kind ?? .total
        let filter = previous.map { question.filter.continuing($0.filter) } ?? question.filter
        // Broken down by category, one category is a single line; the shops in it say more.
        if kind == .ranking(.category), filter.categories.count == 1 { kind = .ranking(.merchant) }

        let thisMonth = SpendingPeriod.month(year: periods.today.year, month: periods.today.month)
        var period = periods.period ?? previous?.period
        var comparison = periods.comparison
        if let comparison, period == nil {
            // "More than last month?" compares with now.
            period = periods.current(comparedWith: comparison)
            guard period != nil else { return .unsupported }
        }
        // "And why?" is about the same two periods.
        if comparison == nil, periods.period == nil, asked == nil || asked == .changes { comparison = previous?.comparison }
        if comparison != nil {
            switch kind {
            case .total, .changes: break
            case .ranking(.category), .summary: kind = .changes
            default: return .unsupported
            }
        }

        let resolved = period ?? defaultPeriod(for: kind, periods)
        if kind == .forecast, resolved != thisMonth {
            // A month that is over has a total, not a forecast.
            guard asked != .forecast else { return .unsupported }
            kind = .total
        }
        var query = SpendingQuery(
            period: resolved, comparison: comparison, filter: filter, kind: kind, limit: question.limit ?? (asked == nil ? previous?.limit : nil),
            wholePeriod: periods.hasAny ? periods.periodToDate : previous?.wholePeriod, unsureWords: question.unsureWords
        )
        if kind == .changes, comparison == nil { query.comparison = query.previousPeriod(now: periods.today.date(in: periods.calendar), calendar: periods.calendar) }
        return .query(query)
    }

    /// The period of a question that names none. The answer always says which one it covers.
    private static func defaultPeriod(for kind: SpendingQuery.Kind, _ periods: SpendingPeriodReader) -> SpendingPeriod {
        let months = switch kind {
        case .lastTime: 12
        case .average(.month), .ranking(.month): 6
        case .ranking(.weekday): 3
        default: 1
        }
        return .lastMonths(months, now: periods.today.date(in: periods.calendar), calendar: periods.calendar)
    }

    // MARK: What is asked

    private static let balanceWords = [
        "wisi|wisza|wisze|wisisz|winien|winna|winni|dlug|dlugi|dlugow|dluzny|dluzna|dluznik*|saldo|salda|oddac",
        "owe|owes|owed|debt|debts|balance|balances",
    ]

    /// "Does May owe me?" and "ile wisi mi Jan" are about people, "my balance in May" is about the month.
    private static func peopleNamedLikeMonths(in question: SpendingQuestionWords) -> Set<Int> {
        let beforeMonths: Set<String> = [
            "in", "for", "since", "from", "until", "till", "by", "last", "this", "next", "of", "during",
            "w", "we", "za", "od", "do", "na", "przed", "po", "zeszly", "zeszlym", "ubiegly", "ubieglym", "ostatni", "ostatnim", "tym",
        ]
        return Set(question.words.indices.filter { index in
            let word = question.words[index]
            guard SpendingPeriodReader.isMonth(word.normalized), word.original.first?.isUppercase == true, word.original != word.original.uppercased() else { return false }
            let isDated = [index - 1, index + 1].contains { question.words.indices.contains($0) && Int(question.words[$0].normalized) != nil }
            return !isDated && (index == 0 || !beforeMonths.contains(question.words[index - 1].normalized))
        })
    }

    /// Each rule is phrases that all have to be there, in any order. "|" separates alternatives, "*" any ending.
    private static let lastTimeRules: [[String]] = [
        ["kiedy", "ostatni raz"], ["kiedy", "ostatni*"], ["when", "last time"], ["when", "last shop|shopped"], ["when", "last"], ["ostatni raz"], ["last time"],
    ]

    static let kindRules: [(SpendingQuery.Kind, [[String]])] = [
        (.forecast, [
            ["prognoz*|forecast*|projected|projection|przewid*|predict*"], ["wydam|wydamy"], ["will|ll", "spend"],
            ["w tym tempie"], ["at this rate|pace"],
        ]),
        (.balances, balanceWords.map { [$0] }),
        (.changes, [
            ["dlaczego|czemu|why"], ["wzroslo|uroslo|spadlo|zmalalo|zmienilo"], ["changed|increased|decreased"], ["went up|down"],
            ["na co|czym wiecej|mniej"],
        ]),
        (.summary, [["jak wyglad*"], ["how do|does|did", "look"], ["podsum*|summar*|statyst*|statistic*|stats|overview|recap|przeglad"]]),
        (.average(.day), [
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "dziennie|codziennie|dzienny|dzienne|dzienna|daily"],
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "na|per|a|each|every dzien|day"],
            ["dziennie|codziennie|daily"], ["per|a|each|every day"],
        ]),
        (.average(.week), [
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "tygodniowo|tygodniowy|tygodniowe|tygodniowa|weekly"],
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "na|per|a|each|every tydzien|week"],
            ["tygodniowo|weekly"], ["per|a|each|every week"],
        ]),
        (.average(.month), [
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "miesiecznie|miesieczne|miesieczny|miesieczna|monthly"],
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "na|per|a|each|every miesiac|month"],
            ["miesiecznie|monthly"], ["per|a|each|every month"],
        ]),
        (.average(.purchase), [
            ["srednio|srednia|srednie|sredni|przecietnie|average|avg", "na|za|per zakup*|transakcj*|wizyt*|purchase|transaction|visit"],
            ["srednio|srednia|srednie|sredni|average|avg zakup|transakcja|purchase|transaction"],
        ]),
        (.average(.day), [["srednio|srednia|srednie|sredni|przecietnie|average|avg"]]),
        (.count, [
            ["ile razy"], ["how many times"], ["how often"], ["jak czesto"],
            ["ile|liczba wydatkow|transakcji|zakupow|platnosci"], ["how many|number of expenses|transactions|purchases|payments"],
            ["how many expenses|transactions|purchases|payments"],
        ]),
        (.ranking(.weekday), [
            ["dzien|dniu|dni|dnia|dniach tygodnia"], ["day|days of the week"], ["weekday|weekdays"],
        ]),
        (.ranking(.day), [
            ["ktory|jaki|ktorego|jakiego|ktorym|jakim dzien|dnia|dniu"], ["which|what day"], ["najdrozsz* dzien|dni"], ["most expensive day|days"],
            ["kiedy|when", "najwiecej|most"],
        ]),
        (.ranking(.month), [
            ["ktory|jaki|ktorym|jakim miesiac|miesiacu"], ["which|what month"], ["najdrozsz* miesiac|miesiace"], ["most expensive month|months"],
            ["miesiac po miesiacu"], ["month by|over month"], ["by month"], ["co miesiac"], ["kazdym|kazdy miesiacu|miesiac"],
            ["trend|trendy|trends"], ["over time"], ["zmienia*"], ["w czasie"], ["poszczegolnych miesiacach"], ["wykres"], ["chart|graph"],
        ]),
        (.largest, [
            ["najwieksz*|najdrozsz*|najwyzsz* wydat*|zakup*|transakcj*|platnosc*|rzecz*"],
            ["biggest|largest|highest|top expense|expenses|purchase|purchases|transaction|transactions|payment|payments"],
            ["most expensive purchase|purchases|thing|things|expense|expenses"], ["most expensive"], ["najdrozsz*"],
        ]),
        (.ranking(.merchant), [["gdzie|where"], ["sklep*|miejsc*|shop|shops|store|stores|merchant|merchants|places"]]),
        (.ranking(.category), [
            ["na co"], ["what", "spend|spent|spending"], ["podzial*|rozklad|struktur*|breakdown"], ["break down"], ["kategorie|kategoriach|categories"],
            ["by|per|which|what category|categories"], ["wedlug|wg|ktorej|jakiej|ktorych|jakich kategorii|kategoriach"], ["najwiecej|most"],
        ]),
        (.summary, [[reportWords]]),
        // "What did I buy yesterday?" is the same list, just not asking for the biggest.
        (.largest, [
            ["co|jakie|pokaz|wymien|lista", "wydatki|zakupy|transakcje|platnosci"], ["co", "kupi*|kupow*|kupuj*"],
            ["what|show|list", "expenses|purchases|transactions|payments"], ["what", "buy|bought"],
        ]),
    ]

    /// "Zrób raport": a summary, unless the question says what the report is of, such as "by category".
    static let reportWords = "zestawien*|raport*|report|reports|analiza|analize|analizuj|przeanalizuj|analysis|analyze|analyse"

    /// Words that go with a kind and add nothing to it, taken once one is found.
    private static let kindFillers = [
        "najwiecej", "the most", "most", "najczesciej", "top", "do konca miesiaca|tego", "do konca tego miesiaca", "end of the|this month",
        "by the end of the|this month", "najwieksz*|biggest|largest", "najdrozsz*", "drogi|droga|drogo|expensive", "ranking|lista|liste|list", "kategorie|kategoriach|categories|category", "kategorii", "tygodnia",
        // "Podsumuj, co się zmieniło" is about the change.
        "podsum*|summar*|statyst*|statistic*|stats|overview|recap|przeglad", reportWords,
    ]

    private static func takeKind(_ question: inout SpendingQuestionWords) -> SpendingQuery.Kind? {
        for (kind, rules) in kindRules where rules.contains(where: { question.takeAll($0) }) {
            // "do końca miesiąca" only fits a forecast; anywhere else it is a period this can't answer.
            for filler in kindFillers where kind == .forecast || !filler.contains("end") && !filler.contains("konca") {
                // "kategorii transport" names a category.
                if filler == "kategorii", question.hasUnusedWord(after: "kategorii") { continue }
                _ = question.take([filler])
            }
            return kind
        }
        return nil
    }
}

#endif
