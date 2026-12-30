#if ASK_LOAM
import Foundation

/// Reads a spending question in Polish or English without a language model, so Loam AI works on every
/// iPhone, also in Polish, which Apple's on-device model doesn't support.
///
/// It accounts for every word. Each one is part of a period, of what is being asked, of a category, or
/// one of the few words that change nothing; whatever is left is searched for in titles and shops. So a word
/// it doesn't know leads to "nothing found for …", never to a total that quietly ignored it.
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
        let isFollowUp = previous != nil && question.startsWith(["a", "and", "i", "oraz", "co z", "what about", "how about"])

        let limit = question.takeLimit()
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
        if kind == nil { kind = takeKind(&question) }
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
        // A question that doesn't say what it wants to know continues the previous one: "and in November?", "transport?".
        let continued = isFollowUp || (kind == nil && !mentionsMoney) ? previous : nil
        if continued?.kind == .balances, kind == nil, !mentionsMoney, !periods.hasAny,
           !filter.isEmpty, filter == SpendingFilter(names: filter.names, excludedNames: filter.excludedNames) {
            // "And Tom?" or "and without Tom?" after "who owes me".
            kind = .balances
            filter = continued.map { filter.continuing($0.filter) } ?? filter
        }
        // What is owed is a running total: it has no month or category to narrow it to.
        if kind == .balances, periods.hasAny || filter != SpendingFilter(names: filter.names, excludedNames: filter.excludedNames) { return .unsupported }
        if let continued { periods.lean(on: continued.period) }
        if comparesThings {
            // Side by side they answer "Lidl or Biedronka?".
            let sideBySide = SpendingQuery.Kind.ranking(filter.categories.isEmpty ? .merchant : .category)
            guard kind == nil || kind == .ranking(.merchant) || kind == .ranking(.category) else { return .unsupported }
            return .query(SpendingQuery(period: periods.period ?? continued?.period ?? defaultPeriod(for: sideBySide, now: now, calendar: calendar), filter: filter, kind: sideBySide, limit: limit))
        }
        return query(kind: kind, limit: limit, periods: periods, filter: filter, continuing: continued, now: now, calendar: calendar)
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

    private static let joiners: Set<String> = ["i", "oraz", "lub", "albo", "and", "or"]
    private static let thingComparers: Set<String> = ["vs", "versus", "niz", "than", "czy", "wzgledem", "against"]

    // MARK: Putting it together

    private static func query(
        kind asked: SpendingQuery.Kind?, limit: Int?, periods: SpendingPeriodReader, filter asking: SpendingFilter,
        continuing previous: SpendingQuery?, now: Date, calendar: Calendar
    ) -> Reading {
        let previous = previous?.kind == .balances ? nil : previous
        var kind = asked ?? previous?.kind ?? .total
        let filter = previous.map { asking.continuing($0.filter) } ?? asking
        // Broken down by category, one category is a single line; the shops in it say more.
        if kind == .ranking(.category), filter.categories.count == 1 { kind = .ranking(.merchant) }

        let today = SpendingDay(now, calendar: calendar)
        let thisMonth = SpendingPeriod.month(year: today.year, month: today.month)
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

        let resolved = period ?? defaultPeriod(for: kind, now: now, calendar: calendar)
        if kind == .forecast, resolved != thisMonth {
            // A month that is over has a total, not a forecast.
            guard asked != .forecast else { return .unsupported }
            kind = .total
        }
        var query = SpendingQuery(
            period: resolved, comparison: comparison, filter: filter, kind: kind, limit: limit ?? (asked == nil ? previous?.limit : nil),
            wholePeriod: periods.hasAny ? periods.periodToDate : previous?.wholePeriod
        )
        if kind == .changes, comparison == nil { query.comparison = query.previousPeriod(now: now, calendar: calendar) }
        return .query(query)
    }

    /// The period of a question that names none. The answer always says which one it covers.
    private static func defaultPeriod(for kind: SpendingQuery.Kind, now: Date, calendar: Calendar) -> SpendingPeriod {
        let months = switch kind {
        case .lastTime: 12
        case .average(.month), .ranking(.month): 6
        case .ranking(.weekday): 3
        default: 1
        }
        return .lastMonths(months, now: now, calendar: calendar)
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

    private static let kindRules: [(SpendingQuery.Kind, [[String]])] = [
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
        // "What did I buy yesterday?" is the same list, just not asking for the biggest.
        (.largest, [
            ["co|jakie|pokaz|wymien|lista", "wydatki|zakupy|transakcje|platnosci"], ["co", "kupi*|kupow*"],
            ["what|show|list", "expenses|purchases|transactions|payments"], ["what", "buy|bought"],
        ]),
    ]

    /// Words that go with a kind and add nothing to it, taken once one is found.
    private static let kindFillers = [
        "najwiecej", "the most", "most", "najczesciej", "top", "do konca miesiaca|tego", "do konca tego miesiaca", "end of the|this month",
        "by the end of the|this month", "najwieksz*|biggest|largest", "najdrozsz*", "drogi|droga|drogo|expensive", "ranking|lista|list", "kategorie|kategoriach|categories|category", "kategorii", "tygodnia",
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

    // MARK: Words with a meaning of their own

    static let exclusionPhrases = [
        "bez", "oprocz", "procz", "poza", "pomijajac", "wylaczajac", "nie liczac", "z wyjatkiem",
        "without", "except", "excluding", "besides", "not counting|including", "other than", "apart from",
    ]

    /// Uses every "without" and says which words each is about, nil when there is none. It ends where the question
    /// goes on: "without Lidl, how much did I spend on groceries" still asks about groceries.
    private static func takeExclusions(_ question: inout SpendingQuestionWords) -> Set<Int>? {
        var phrases: [Range<Int>] = []
        while let phrase = question.take(exclusionPhrases) { phrases.append(phrase) }
        guard !phrases.isEmpty else { return nil }
        let openers: Set<String> = ["ile", "how", "what", "where", "when", "gdzie", "kiedy", "co", "pokaz", "show"]
        var excluded: Set<Int> = []
        for phrase in phrases {
            var hasNamedSomething = false
            for index in phrase.upperBound..<question.words.count {
                let word = question.words[index].normalized
                if phrases.contains(where: { $0.contains(index) }) { break }
                let isSpending = question.matches(spendingWords, at: index)
                if hasNamedSomething {
                    let goesOn = ["na", "on"].contains(word) && !joiners.contains(question.words[index - 1].normalized)
                        && index + 1 < question.words.count && !question.isUsed(index + 1)
                    if isSpending || openers.contains(word) || goesOn { break }
                }
                excluded.insert(index)
                if !question.isUsed(index), !isSpending && !plainWords.contains(word) || isShoppingItself(index, in: question) { hasNamedSomething = true }
            }
        }
        return excluded
    }

    private static let shoppingWords = ["zakupy", "shopping"]

    /// "Without shopping" leaves out the category, "without shopping at Lidl" only the shop.
    private static func isShoppingItself(_ index: Int, in question: SpendingQuestionWords) -> Bool {
        guard shoppingWords.contains(where: { SpendingWords.isSame($0, question.words[index].normalized) }) else { return false }
        func isNamed(_ index: Int) -> Bool {
            index < question.words.count && !question.isUsed(index) && !question.words[index].isAfterComma && !plainWords.contains(question.words[index].normalized)
        }
        let isPlaced = index + 1 < question.words.count
            && ["at", "in", "from", "on", "for", "w", "we", "z", "ze", "u", "na"].contains(question.words[index + 1].normalized)
        return !isNamed(index + 1) && !(isPlaced && isNamed(index + 2))
    }

    /// Left over, these change the question into one that isn't answered here.
    private static let unsupportedWords = [
        "tydzien|tygodni*|week|weeks|weekly|weekend*", "day|days|dni|dnia|dzien", "month|months|miesiac*|miesiec*", "rok|roku|lat|lata|year|years", "poniedzial*|wtork*|srody|czwartk*|piatk*|sobot*|niedziel*", "mondays|tuesdays|wednesdays|thursdays|fridays|saturdays|sundays",
        "quarter*|kwartal*", "pierwsz*|first|half|polow*|drugi*|second", "poczatk*|konca|koniec|koncu|beginning|end",
        "ponad|powyzej|ponizej|over|above|under|below|between|miedzy", "until|till|since|od", "nie|not|never|nigdy", "zaoszcz*|oszcz*|save|saving|savings",
        "budzet*|budget*|limit*", "zarob*|zarabia*|earn*|income|przychod*", "before|after|przed|po", "za duzo|malo", "too much|little", "moge|moglbym|moglabym|powinienem|powinnam|should|afford", "track", "zostalo|zostanie|left|remaining",
        "percent|procent*", "niz zwykle|zazwyczaj", "than usual|usually|normal", "can|could i|we", "kto wyda*|zaplac*|placi*", "who spen*|paid|pays",
    ]

    /// Any of these makes a question one about spending.
    private static let spendingWords = [
        "wyda*", "wydat*", "spend*|spent", "koszt*|cost|costs|costing", "zaplac*|place|placi|placil*|placimy|placic|platno*|paid|pay|paying|payment*", "kupi*|kupow*|bought|buy", "zakup*|shopping|purchase*",
        "expense*|transak*|transaction*", "ile", "how much", "poszlo",
    ]

    /// Words that don't change what is asked. Anything not here and not understood is searched for.
    static let plainWords: Set<String> = [
        "a", "i", "oraz", "lub", "albo", "ale", "to", "ten", "ta", "te", "tym", "sie", "co", "czy", "jak", "jaki", "jaka", "jakie", "jakich", "jakim", "jakiej", "ktore", "ktory", "ktorych", "ktorym", "ktorej", "ktora", "wedlug", "wg", "chodze", "chodzilem", "chodzilam", "ile", "ilu",
        "w", "we", "na", "z", "ze", "za", "o", "u", "przy", "dla", "przez", "ja", "mi", "mnie", "mna", "moj", "moja", "moje", "moich", "mam", "mialem", "mialam",
        "jest", "sa", "byl", "byla", "bylo", "byly", "bylem", "bylam", "bywam", "prosze", "pokaz", "powiedz", "podaj", "daj", "wymien", "policz", "sprawdz",
        "wszystko", "wszystkie", "wszystkich", "razem", "lacznie", "suma", "sume", "sumie", "calosc", "kwota", "kwote", "pieniadze", "pieniedzy", "kasy", "kasa", "kase", "hajs", "hajsu", "forsa", "forsy", "changing", "change",
        "tylko", "juz", "zwykle", "ciagu", "przeciagu", "okresie", "mniej", "wiecej", "niz", "porownaniu", "porownaj", "porownanie", "roznica", "roznice", "stosunku",
        "wzgledem", "vs", "versus", "hej", "czesc", "loam", "ai", "dotad", "dotychczas", "zl", "pln",
        "the", "an", "my", "me", "we", "our", "us", "you", "your", "it", "its", "s", "m", "ve", "ll", "d", "re", "is", "are", "was", "were", "am", "be", "been",
        "do", "does", "did", "have", "has", "had", "can", "could", "will", "would", "how", "much", "many", "what", "which", "who", "whom", "that", "this", "these",
        "in", "on", "at", "of", "for", "from", "by", "with", "and", "or", "than", "more", "less", "as", "so", "far", "just", "only", "please", "hey", "hi",
        "show", "tell", "give", "list", "find", "calculate", "check", "all", "total", "totals", "altogether", "overall", "sum", "amount", "money",
        "compare", "compared", "comparison", "difference", "against", "about", "go", "goes", "going", "gone", "went", "usually", "during", "within", "course", "typically", "currently", "there",
        "kto", "komu", "kogo", "somebody", "someone", "anyone", "ktos", "jestem", "jeszcze", "still", "robie", "robilem", "robilam", "zrobilem", "zrobilam", "visit", "visited", "go", "been",
        "spending", "money", "people", "ludzie", "osoby", "teraz", "now", "obecnie", "aktualnie", "kiedy", "when", "last",
    ]

    // MARK: Categories

    /// Everyday words for the built-in categories. Longer phrases come first; "food" is both of its categories.
    static let categoryWords: [(String, [ExpenseCategory])] = [
        ("jedzeni*|jadl*|jem|jesc na miescie|wynos", [.dining]), ("eating|dining out", [.dining]), ("dining|restaurac*|restaurant*|knajp*|takeaway*|takeout", [.dining]),
        ("zakup* spozywcz*", [.groceries]), ("artykul* spozywcz*", [.groceries]), ("spozywcz*|spozywka|spozywke|grocer*", [.groceries]),
        ("jedzeni*|zywnosc*|food", [.groceries, .dining]),
        ("transport*|komunikacj*|dojazd*|commut*", [.transport]), ("mieszkani*|housing", [.housing]),
        ("rachunk*|oplat*|bills|utilities", [.utilities]), ("zdrowi*|health|healthcare", [.health]),
        ("rozryw*|entertainment", [.entertainment]), ("podroz*|wakacj*|wyjazd*|travel|traveling|travelling|vacation*|holidays", [.travel]),
    ]

    /// The single words of `kindRules`.
    private static let kindWords = kindRules.flatMap(\.1).joined().flatMap { $0.split(separator: " ").map(String.init) }
    private static let beforeNames: Set<String> = [
        "at", "in", "from", "on", "w", "we", "z", "ze", "u", "na", "with", "without", "except", "bez", "oprocz",
        "vs", "versus", "than", "niz", "and", "or", "i", "oraz", "lub", "albo", "a", "czy", "compare", "porownaj", "about",
    ]

    /// The words of names such as "at Travel Planet" or "at New Balance", where only part of the name means something else.
    private static func shopNamesWithKnownWords(in question: SpendingQuestionWords, among categories: [SpendCategory]) -> Set<Int> {
        let named = categories.map { SpendingWords.split($0.displayName) }
        func isCategoryWord(_ index: Int) -> Bool {
            question.matches(categoryWords.map(\.0), at: index)
                || named.contains { $0.contains { SpendingWords.isSame($0, question.words[index].normalized) } }
        }
        func isKindWord(_ index: Int) -> Bool { question.matches(kindWords, at: index) }
        func isUnsupportedWord(_ index: Int) -> Bool { question.matches(unsupportedWords, at: index) }
        var found: Set<Int> = []
        for index in question.words.indices {
            var before = index - 1
            if before > 0, question.words[before].normalized == "the" { before -= 1 }
            let opener = before >= 0 ? question.words[before].normalized : ""
            // Every question starts with a capital, so its first word says nothing when it is a known one.
            guard index == 0 ? !isCategoryWord(0) && !isKindWord(0) && !isUnsupportedWord(0) : beforeNames.contains(opener) else { continue }
            let run = question.words[index...].indices.prefix { next in
                let word = question.words[next]
                // After "at" comes a place however it is written; elsewhere the capitals tell.
                return !question.isUsed(next) && (next == index || !word.isAfterComma) && !plainWords.contains(word.normalized)
                    && !question.matches(spendingWords, at: next) && (opener == "at" || word.original.first?.isUppercase == true)
            }
            let isACategory = named.contains { name in
                name.count == run.count && zip(name, run).allSatisfy { SpendingWords.isSame($0, question.words[$1].normalized) }
            }
            // "At Lidl groceries" names the shop first; "at travel planet" can only be one name.
            let isCapitalized = run.allSatisfy { question.words[$0].original.first?.isUppercase == true }
            let isOneName = opener != "at" || isCategoryWord(index) || isCapitalized
            // "At Lidl under 100" is a limit; only capitals make "Under Armour" a name.
            let hasAKnownWord = run.contains { isCategoryWord($0) || isKindWord($0) || isCapitalized && isUnsupportedWord($0) }
            let isOnlyKnownWords = run.allSatisfy(isCategoryWord) || run.allSatisfy(isKindWord) || run.allSatisfy(isUnsupportedWord)
            if run.count > 1, !isACategory, isOneName, hasAKnownWord, !isOnlyKnownWords { found.formUnion(run) }
        }
        return found
    }

    private static func takeCategories(
        _ question: inout SpendingQuestionWords, excluding excluded: Set<Int>, among categories: [SpendCategory], into filter: inout SpendingFilter
    ) -> [Int] {
        var places: [Int] = []
        func add(_ found: [SpendCategory], at index: Int) {
            if excluded.contains(index) {
                filter.excludedCategories += found.filter { !filter.excludedCategories.contains($0) }
            } else {
                places.append(index)
                filter.categories += found.filter { !filter.categories.contains($0) }
            }
        }
        // "zakupy spożywcze" is one thing, although "Zakupy" is a category too.
        for (phrase, builtIns) in categoryWords where phrase.contains(" ") {
            while let range = question.take([phrase]) { add(builtIns.map(SpendCategory.builtIn), at: range.lowerBound) }
        }
        let leftOutShopping = excluded.filter { isShoppingItself($0, in: question) }
        // The member's own names go next, the longest first.
        let named = Dictionary(grouping: categories) { SpendingWords.split($0.displayName) }
            .filter { !$0.key.isEmpty }
            .sorted { ($0.key.count, $1.key.joined()) > ($1.key.count, $0.key.joined()) }
        for (name, sharing) in named {
            // "zakupy w Biedronce" is what people call any spending; only "na zakupy" and "bez zakupów" are the category.
            let isEveryday = name.count == 1 && shoppingWords.contains(name[0])
            while let range = question.find(name, introduced: isEveryday, or: leftOutShopping) {
                question.use(range)
                // Two names can differ only in accents; the one spelled exactly like the question wins, else both count.
                let written = question.original(range)
                let exact = sharing.filter { $0.displayName.caseInsensitiveCompare(written) == .orderedSame }
                add(exact.isEmpty ? sharing : exact, at: range.lowerBound)
            }
        }
        // The same in the language the category isn't shown in.
        for word in shoppingWords {
            while let range = question.find([word], introduced: true, or: leftOutShopping) {
                question.use(range)
                add([.builtIn(.shopping)], at: range.lowerBound)
            }
        }
        for (phrase, builtIns) in categoryWords where !phrase.contains(" ") {
            while let range = question.take([phrase]) { add(builtIns.map(SpendCategory.builtIn), at: range.lowerBound) }
        }
        return places
    }

    // MARK: Free text

    /// Whatever wasn't understood is a shop or a thing: "w Biedronce", "na kawę".
    private static func takeText(
        _ question: inout SpendingQuestionWords, excluding excluded: Set<Int>, aboutPeople: Bool, into filter: inout SpendingFilter
    ) -> [Int] {
        // "Compare Lidl with Biedronka" is about two shops.
        let separators = question.contains(["porown*|compar*|roznic*|difference"])
            ? joiners.union(thingComparers).union(["with", "to", "z", "ze", "do", "a"]) : joiners.union(thingComparers)
        var places: [Int] = []
        var lastIndex: Int?
        for index in question.words.indices where !question.isUsed(index) {
            let word = question.words[index]
            // "Who owes Will?" is about someone called Will.
            let isAPerson = aboutPeople && index > 0 && word.original.count > 1 && word.normalized != "loam"
                && word.original.first?.isUppercase == true && word.original != word.original.uppercased()
            guard isAPerson || !plainWords.contains(word.normalized), !question.matches(spendingWords, at: index) else { continue }
            let isExcluded = excluded.contains(index)
            // "kawa ze Starbucksa" is one search with both words; "kawa i herbata" is two.
            let gap = lastIndex.map { ($0 + 1)..<index } ?? index..<index
            // Little words belong to a name, as in "Bank of America"; a comma, an "and" or another "without" ends it.
            let startsNew = lastIndex == nil || word.isAfterComma || isExcluded && gap.contains { !excluded.contains($0) }
                || question.words[gap].contains { separators.contains($0.normalized) }
            if isExcluded {
                // Each excluded thing goes on its own, or leaving out rent and Lidl would leave out neither.
                add(word.original, to: &filter.excludedNames, startsNew: startsNew)
            } else {
                add(word.original, to: &filter.names, startsNew: startsNew)
                places.append(index)
            }
            lastIndex = index
        }
        return places
    }

    private static func add(_ word: String, to names: inout [String], startsNew: Bool) {
        if startsNew || names.isEmpty { names.append(word) } else { names[names.count - 1] += " " + word }
    }
}

/// The words of a question, and which of them have been understood so far.
struct SpendingQuestionWords {
    struct Word: Equatable {
        var original: String
        var normalized: String
        var isAfterComma = false
        /// Set for a date written in digits, "15.12.2025".
        var date: SpendingWrittenDate?
    }

    private(set) var words: [Word] = []
    private var used: Set<Int> = []

    /// Stands for a dash, which can join the ends of a range.
    static let dash = "~"

    init(_ text: String) {
        let datePattern = #"(?<![\d.,/-])(\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[./-]\d{1,2}[./-](?:\d{4}|\d{2})|\d{1,2}[./]\d{1,2})(?![\d/-]|[.,]\d)"#
        var rest = Substring(text)
        while let range = rest.range(of: datePattern, options: .regularExpression) {
            addWords(rest[..<range.lowerBound])
            let written = String(rest[range])
            if let date = SpendingWrittenDate(written) {
                words.append(Word(original: written, normalized: written, date: date))
            } else {
                addWords(rest[range])
            }
            rest = rest[range.upperBound...]
        }
        addWords(rest)
    }

    /// Marks a word that comes right after a comma while the text is split into words.
    private static let comma: Character = "\u{1F}"

    private mutating func addWords(_ text: Substring) {
        // "December '25"
        let text = text.replacingOccurrences(of: #"(?<!\S)['’‘](\d{2})(?!\d)"#, with: "20$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s*,\s+"#, with: " \(Self.comma)", options: .regularExpression)
        for part in text.replacingOccurrences(of: "[-–—]", with: " \(Self.dash) ", options: .regularExpression)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && String($0) != Self.dash && $0 != Self.comma }) {
            let word = part.filter { $0 != Self.comma }
            guard !word.isEmpty else { continue }
            words.append(Word(original: word, normalized: SpendingWords.normalized(word), isAfterComma: part.first == Self.comma))
        }
        for index in words.indices where words[index].normalized == Self.dash { used.insert(index) }
    }

    func isUsed(_ index: Int) -> Bool { used.contains(index) }

    mutating func use(_ range: Range<Int>) { used.formUnion(range) }

    mutating func use(_ indices: Set<Int>) { used.formUnion(indices) }

    mutating func release(_ indices: Set<Int>) { used.subtract(indices) }

    func original(_ range: Range<Int>) -> String { words[range].map(\.original).joined(separator: " ") }

    // MARK: Phrases

    /// Whether `phrase` starts at `index`, whatever has been used already. In a phrase words are separated by
    /// spaces, "|" separates alternatives for one word and a trailing "*" allows any ending.
    func length(of phrase: String, at index: Int) -> Int? {
        let slots = phrase.split(separator: " ")
        guard index + slots.count <= words.count else { return nil }
        for (offset, slot) in slots.enumerated() {
            let word = words[index + offset].normalized
            let fits = slot.split(separator: "|").contains { option in
                option.hasSuffix("*") ? word.hasPrefix(option.dropLast()) : word == option
            }
            guard fits else { return nil }
        }
        return slots.count
    }

    func matches(_ phrases: [String], at index: Int) -> Bool { phrases.contains { length(of: $0, at: index) != nil } }

    func contains(_ phrases: [String]) -> Bool { words.indices.contains { matches(phrases, at: $0) } }

    func startsWith(_ phrases: [String]) -> Bool { matches(phrases, at: 0) }

    private func firstUnused(_ phrase: String) -> Range<Int>? {
        for index in words.indices {
            if let length = length(of: phrase, at: index), !(index..<index + length).contains(where: isUsed) { return index..<index + length }
        }
        return nil
    }

    /// Uses the first of `phrases` found among unused words.
    mutating func take(_ phrases: [String]) -> Range<Int>? {
        for phrase in phrases {
            if let range = firstUnused(phrase) {
                use(range)
                return range
            }
        }
        return nil
    }

    /// Uses all of `phrases`, or none when one is missing.
    mutating func takeAll(_ phrases: [String]) -> Bool {
        let before = used
        for phrase in phrases where take([phrase]) == nil {
            used = before
            return false
        }
        return true
    }

    func hasUnused(_ phrases: [String]) -> Bool {
        phrases.contains { firstUnused($0) != nil }
    }

    var hasUnusedNumber: Bool {
        words.indices.contains { !isUsed($0) && (words[$0].date != nil || Int(words[$0].normalized) != nil) }
    }

    func endsWithUnused(_ phrase: String) -> Bool {
        let start = words.count - phrase.split(separator: " ").count
        return start >= 0 && length(of: phrase, at: start) != nil && !(start..<words.count).contains(where: isUsed)
    }

    func hasUnusedWord(after word: String) -> Bool {
        words.indices.contains { index in
            words[index].normalized == word && index + 1 < words.count && !isUsed(index + 1)
                && !SpendingQuestionParser.plainWords.contains(words[index + 1].normalized)
        }
    }

    /// Where a name stands among unused words, whatever its ending. `introduced` wants "na" or "on" before it, except at `places`.
    func find(_ name: [String], introduced: Bool, or places: Set<Int> = []) -> Range<Int>? {
        guard name.count <= words.count else { return nil }
        for start in 0...(words.count - name.count) {
            let range = start..<start + name.count
            guard !range.contains(where: isUsed), zip(words[range], name).allSatisfy({ SpendingWords.isSame($0.normalized, $1) }) else { continue }
            // "Other" and "This" are categories only when nothing else explains them.
            if introduced, !places.contains(start) {
                guard start > 0, ["na", "on", "for", "kategorii", "kategoria", "category"].contains(words[start - 1].normalized) else { continue }
            }
            return range
        }
        return nil
    }

    /// "top 3", "5 największych". The number goes away, so "top 3 expenses" reads as "top expenses".
    mutating func takeLimit() -> Int? {
        let numbers = ["trzy": 3, "piec": 5, "dziesiec": 10, "three": 3, "five": 5, "ten": 10]
        for index in words.indices {
            guard let number = Int(words[index].normalized) ?? numbers[words[index].normalized], (1...10).contains(number) else { continue }
            let superlatives = ["top", "najwieksz*|najdrozsz*|najwyzsz*|biggest|largest|highest", "most expensive"]
            if index > 0 && matches(superlatives, at: index - 1) || matches(superlatives, at: index + 1) {
                words.remove(at: index)
                // Only dashes are used this early; they have moved along.
                used = Set(words.indices.filter { words[$0].normalized == Self.dash })
                return number
            }
        }
        return nil
    }
}

/// A date in digits, with or without its year.
struct SpendingWrittenDate: Equatable {
    var year: Int?
    var month: Int
    var day: Int

    init?(_ text: String) {
        let parts = text.split(whereSeparator: { "./-".contains($0) }).compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        if parts.count == 3, parts[0] > 31 {
            (year, month, day) = (parts[0], parts[1], parts[2])
        } else {
            // "12/15/2025" can only be American; "05/06/2025" is where the iPhone's region says so.
            let monthFirst = text.contains("/") && (parts[1] > 12 || (parts[0] <= 12 && Locale.current.region == .unitedStates))
            (month, day) = monthFirst ? (parts[0], parts[1]) : (parts[1], parts[0])
            year = parts.count == 3 ? (parts[2] < 100 ? 2000 + parts[2] : parts[2]) : nil
        }
        guard (1...12).contains(month), (1...31).contains(day), year.map({ (1990...2100).contains($0) }) ?? true else { return nil }
    }
}
#endif
