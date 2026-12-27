#if ASK_LOAM
import Foundation

/// Reads a spending question in Polish or English without a language model, so Ask Loam works on
/// every iPhone. It only answers when the question names its period plainly; anything else is nil
/// and left to the on-device model or to asking again, never guessed.
enum SpendingQuestionParser {
    nonisolated static func parse(
        _ text: String,
        categories: [SpendCategory],
        now: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendingQuery? {
        let tokens = SpendingCategoryMatcher.normalized(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let nowYear = components.year, let nowMonth = components.month else { return nil }
        // Parts of a month, ranges and "since" questions aren't whole periods: leave them to the model or to asking again.
        guard !hasUnsupportedQualifier(tokens), !asksForExactDay(text) else { return nil }
        // A written-out year we can't answer for ("1850") must not fall back to the current year.
        if tokens.contains(where: { $0.count == 4 && Int($0) != nil && year($0) == nil }) { return nil }
        let mentions = periodMentions(in: tokens, thisYear: nowYear)
        guard (1...2).contains(mentions.count) else { return nil }
        let today = (year: nowYear, month: nowMonth)

        guard let first = mentions[0].resolvedAlone(today: today) else { return nil }
        var comparison: SpendingPeriod?
        if mentions.count == 2 {
            guard let second = mentions[1].resolved(after: first, today: today) else { return nil }
            comparison = second
        }

        // Words that make up a relative period ("this month") are not a category, even if a category is named "This".
        let categoryTokens = tokensOutsideRelativePeriods(tokens)
        var categoryName: String?
        switch category(in: categoryTokens, among: categories) {
        case let .found(name): categoryName = name
        case .none: break
        case .ambiguous: return nil
        }
        // "na kawę": a category was asked for but isn't one of ours. Totalling everything would be a wrong answer.
        if categoryName == nil, namesUnknownCategory(categoryTokens) { return nil }
        return SpendingQuery(period: first, comparison: comparison, categoryName: categoryName)
    }

    // MARK: Exact days

    private static let dayWords: Set<String> = ["today", "yesterday", "dzis", "dzisiaj", "wczoraj"]

    /// Whether the question is about one day ("15 grudnia 2025", "15.12.2025", "yesterday"). Ask only answers
    /// whole months and years, and the parser or the model would otherwise drop the day and total the month.
    nonisolated static func asksForExactDay(_ text: String) -> Bool {
        let normalized = SpendingCategoryMatcher.normalized(text)
        let numericDate = #"\b\d{1,2}[./-]\d{1,2}[./-]\d{2,4}\b|\b\d{4}-\d{1,2}-\d{1,2}\b"#
        if normalized.range(of: numericDate, options: .regularExpression) != nil { return true }
        let tokens = normalized.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if tokens.contains(where: { dayWords.contains($0) }) { return true }
        for (index, token) in tokens.enumerated() where isDayNumber(token) {
            let neighbours = [index > 0 ? tokens[index - 1] : nil, index + 1 < tokens.count ? tokens[index + 1] : nil]
            if neighbours.contains(where: { $0.map { monthNumbers[$0] != nil } ?? false }) { return true }
            // "15th of December"
            if index + 2 < tokens.count, tokens[index + 1] == "of", monthNumbers[tokens[index + 2]] != nil { return true }
        }
        return false
    }

    private static func isDayNumber(_ token: String) -> Bool {
        var digits = token
        for suffix in ["st", "nd", "rd", "th"] where digits.hasSuffix(suffix) { digits = String(digits.dropLast(2)) }
        guard digits.count <= 2, let day = Int(digits) else { return false }
        return (1...31).contains(day)
    }

    // MARK: Periods

    private struct Relative {
        enum Kind { case this, last }
        var kind: Kind
        var isMonth: Bool

        private func previousMonth(of today: (year: Int, month: Int)) -> SpendingPeriod {
            if today.month == 1 { return .month(year: today.year - 1, month: 12) }
            return .month(year: today.year, month: today.month - 1)
        }

        func period(today: (year: Int, month: Int)) -> SpendingPeriod {
            switch (kind, isMonth) {
            case (.this, true): .month(year: today.year, month: today.month)
            case (.last, true): previousMonth(of: today)
            case (.this, false): .year(today.year)
            case (.last, false): .year(today.year - 1)
            }
        }
    }

    private struct Mention {
        var month: Int?
        var year: Int?
        var relative: Relative?
        /// The index after the last token this mention used.
        var end: Int

        func resolvedAlone(today: (year: Int, month: Int)) -> SpendingPeriod? {
            if let relative { return relative.period(today: today) }
            switch (month, year) {
            case let (month?, year?): return .month(year: year, month: month)
            case let (month?, nil): return .month(year: month > today.month ? today.year - 1 : today.year, month: month)
            case let (nil, year?): return .year(year)
            default: return nil
            }
        }

        /// A second period leans on the first for whatever it leaves out: "December 2025 vs 2024" is December 2024.
        func resolved(after first: SpendingPeriod, today: (year: Int, month: Int)) -> SpendingPeriod? {
            if let relative { return relative.period(today: today) }
            let firstYear: Int
            let firstMonth: Int?
            switch first {
            case let .month(year, month): (firstYear, firstMonth) = (year, month)
            case let .year(year): (firstYear, firstMonth) = (year, nil)
            }
            switch (month, year) {
            case let (month?, year?): return .month(year: year, month: month)
            case let (month?, nil): return .month(year: firstYear, month: month)
            case let (nil, year?): return firstMonth.map { .month(year: year, month: $0) } ?? .year(year)
            default: return nil
            }
        }
    }

    private static let unsupportedQualifiers: Set<String> = [
        "week", "weeks", "tydzien", "tygodniu", "tygodnia", "tygodnie", "day", "days", "dzien", "dnia", "dni",
        "from", "between", "since", "until", "od", "do", "miedzy", "quarter", "kwartale", "kwartal", "half", "polowie",
    ]

    /// The words that, after "do", make it the English verb rather than the Polish "until".
    private static let englishDoFollowers: Set<String> = ["i", "we", "you", "they", "my", "our"]

    private static func hasUnsupportedQualifier(_ tokens: [String]) -> Bool {
        tokens.indices.contains { index in
            let token = tokens[index]
            guard unsupportedQualifiers.contains(token) else { return false }
            return !(token == "do" && index + 1 < tokens.count && englishDoFollowers.contains(tokens[index + 1]))
        }
    }

    private static let fillers: Set<String> = ["w", "roku", "in", "of", "r"]

    private static func periodMentions(in tokens: [String], thisYear: Int) -> [Mention] {
        var mentions: [Mention] = []
        var index = 0
        while index < tokens.count {
            if let (period, length) = relativePeriod(in: tokens, at: index) {
                // "December last year": a year phrase right after a month gives that month its year.
                let givesMonthItsYear = !period.isMonth && isOpenMonth(mentions.last)
                    && isAdjacent(mentions.last?.end ?? -1, index, tokens)
                if givesMonthItsYear {
                    mentions[mentions.count - 1].year = period.kind == .this ? thisYear : thisYear - 1
                    mentions[mentions.count - 1].end = index + length
                } else {
                    mentions.append(Mention(relative: period, end: index + length))
                }
                index += length
            } else if let month = monthNumbers[tokens[index]] {
                // A year just before the month ("2025 grudzien") belongs to it.
                if let last = mentions.last, last.relative == nil, last.month == nil, isAdjacent(last.end, index, tokens) {
                    mentions[mentions.count - 1].month = month
                    mentions[mentions.count - 1].end = index + 1
                } else {
                    mentions.append(Mention(month: month, end: index + 1))
                }
                index += 1
            } else if let year = year(tokens[index]) {
                if let last = mentions.last, last.relative == nil, last.year == nil, isAdjacent(last.end, index, tokens) {
                    mentions[mentions.count - 1].year = year
                    mentions[mentions.count - 1].end = index + 1
                } else {
                    mentions.append(Mention(year: year, end: index + 1))
                }
                index += 1
            } else {
                index += 1
            }
        }
        return mentions
    }

    /// A month that doesn't have its year yet.
    private static func isOpenMonth(_ mention: Mention?) -> Bool {
        guard let mention else { return false }
        return mention.relative == nil && mention.month != nil && mention.year == nil
    }

    /// Whether the token at `index` follows a mention that ended at `end`, with at most a "w" or "in" between.
    private static func isAdjacent(_ end: Int, _ index: Int, _ tokens: [String]) -> Bool {
        end == index || (end == index - 1 && fillers.contains(tokens[end]))
    }

    private static func year(_ token: String) -> Int? {
        guard token.count == 4, let year = Int(token), (1990...2100).contains(year) else { return nil }
        return year
    }

    private static let thisWords: Set<String> = ["tym", "ten", "tego", "this", "biezacym", "biezacy", "biezacego"]
    private static let lastWords: Set<String> = [
        "zeszlym", "zeszlego", "zeszly", "poprzednim", "poprzedniego", "poprzedni", "ubieglym", "ubieglego", "ubiegly", "last", "previous",
    ]
    private static let monthWords: Set<String> = ["miesiacu", "miesiaca", "miesiac", "month"]
    private static let yearWords: Set<String> = ["roku", "rok", "year"]

    /// "this month", "w zeszłym roku" and the like, resolved against the current date later on.
    private static func relativePeriod(in tokens: [String], at index: Int) -> (Relative, Int)? {
        guard index + 1 < tokens.count else { return nil }
        let adjective = tokens[index], noun = tokens[index + 1]
        let kind: Relative.Kind
        if thisWords.contains(adjective) { kind = .this } else if lastWords.contains(adjective) { kind = .last } else { return nil }
        if monthWords.contains(noun) { return (Relative(kind: kind, isMonth: true), 2) }
        if yearWords.contains(noun) { return (Relative(kind: kind, isMonth: false), 2) }
        return nil
    }

    private static let monthNumbers: [String: Int] = {
        let names: [Int: [String]] = [
            1: ["styczen", "styczniu", "stycznia", "january"],
            2: ["luty", "lutym", "lutego", "february"],
            3: ["marzec", "marcu", "marca", "march"],
            4: ["kwiecien", "kwietniu", "kwietnia", "april"],
            5: ["maj", "maju", "maja", "may"],
            6: ["czerwiec", "czerwcu", "czerwca", "june"],
            7: ["lipiec", "lipcu", "lipca", "july"],
            8: ["sierpien", "sierpniu", "sierpnia", "august"],
            9: ["wrzesien", "wrzesniu", "wrzesnia", "september"],
            10: ["pazdziernik", "pazdzierniku", "pazdziernika", "october"],
            11: ["listopad", "listopadzie", "listopada", "november"],
            12: ["grudzien", "grudniu", "grudnia", "december"],
        ]
        var result: [String: Int] = [:]
        for (month, words) in names { for word in words { result[word] = month } }
        return result
    }()

    // MARK: Categories

    private static let categoryIntroducers: Set<String> = ["na", "on", "for", "kategorii", "category", "kategoria"]

    /// Whether the question says "na …", "on …" or "for …" about something that isn't a period.
    private static func namesUnknownCategory(_ tokens: [String]) -> Bool {
        for (index, token) in tokens.enumerated() where categoryIntroducers.contains(token) {
            var next = index + 1
            while next < tokens.count, articles.contains(tokens[next]) { next += 1 }
            guard next < tokens.count else { continue }
            let word = tokens[next]
            let isPeriodWord = monthNumbers[word] != nil || year(word) != nil || thisWords.contains(word)
                || lastWords.contains(word) || fillers.contains(word) || monthWords.contains(word)
                || yearWords.contains(word) || word == "okres"
            if !isPeriodWord { return true }
        }
        return false
    }

    private static let articles: Set<String> = ["the", "a", "an"]

    private static func tokensOutsideRelativePeriods(_ tokens: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < tokens.count {
            if let (_, length) = relativePeriod(in: tokens, at: index) {
                index += length
            } else {
                result.append(tokens[index])
                index += 1
            }
        }
        return result
    }

    private enum CategoryMatch {
        case none
        case found(String)
        case ambiguous
    }

    /// A category counts as named when its whole name appears, or one of its longer words shares its first
    /// five letters with a word of the question ("transportu" for Transport). Two different matches is ambiguous.
    private static func category(in tokens: [String], among categories: [SpendCategory]) -> CategoryMatch {
        // A category named in full wins, whatever its length ("Food"); the stem rule below is only a fallback.
        let named = categories.filter { category in
            let words = nameWords(category.displayName)
            return !words.isEmpty && containsSequence(tokens, words)
        }
        if named.count == 1 { return .found(named[0].displayName) }
        if named.count > 1 { return .ambiguous }

        let stems = Set(tokens.filter { $0.count >= 5 }.map { String($0.prefix(5)) })
        var found: [String] = []
        for category in categories {
            let words = nameWords(category.displayName).filter { $0.count >= 5 }
            if words.contains(where: { stems.contains(String($0.prefix(5))) }) {
                found.append(category.displayName)
            }
        }
        switch found.count {
        case 0: return .none
        case 1: return .found(found[0])
        default: return .ambiguous
        }
    }

    private static func nameWords(_ name: String) -> [String] {
        SpendingCategoryMatcher.normalized(name)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func containsSequence(_ tokens: [String], _ words: [String]) -> Bool {
        guard words.count <= tokens.count else { return false }
        return (0...(tokens.count - words.count)).contains { start in
            Array(tokens[start..<(start + words.count)]) == words
        }
    }
}
#endif
