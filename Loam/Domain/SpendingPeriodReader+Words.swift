#if ASK_LOAM
import Foundation

extension SpendingPeriodReader {
    func written(in question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        if let date = question.words[index].date { return (.day(date.day, month: date.month, year: date.year), index + 1) }
        if let (whole, length) = toDate(question, at: index) { return (.toDate(whole), index + length) }
        if let named = namedYear(question, at: index) { return named }
        if let (period, length) = relative(question, at: index) { return (.fixed(period), index + length) }
        return previous(question, at: index) ?? day(question, at: index) ?? month(question, at: index)
            ?? writtenQuarter(question, at: index) ?? writtenYear(question, at: index)
    }

    private func previous(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        guard index > 1 else { return nil }
        if question.length(of: "poprzednim|poprzedniego|zeszlym|zeszlego|ubieglym|ubieglego", at: index) != nil { return (.previous, index + 1) }
        if let length = question.length(of: "previous|prior one", at: index) { return (.previous, index + length) }
        return index == question.words.count - 1 && question.words[index].normalized == "previous" ? (.previous, index + 1) : nil
    }

    /// A day that starts with its number.
    private func day(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        let words = question.words.map(\.normalized)
        guard let day = Self.dayNumber(words[index]) else { return nil }
        // "December 1st to 10th": the second day is of the month before the first.
        if index > 2, Self.dayJoiners.contains(words[index - 1]), Self.dayNumber(words[index - 2]) != nil, Self.isEnglishMonth(words[index - 3]) {
            let (year, end) = yearAfter(question, at: index + 1)
            return (.day(day, month: Self.months[words[index - 3]], year: year), end)
        }
        // "15 grudnia 2025", "15th of December"
        let next = words.dropFirst(index + 1).first == "of" ? index + 2 : index + 1
        if next < words.count, let month = Self.months[words[next]] {
            let (year, end) = yearAfter(question, at: next + 1)
            return (.day(day, month: month, year: year), end)
        }
        // "od 1 do 15 marca"
        guard index + 2 < words.count, Self.dayJoiners.contains(words[index + 1]), Self.dayNumber(words[index + 2]) != nil else { return nil }
        return (.day(day, month: nil, year: nil), index + 1)
    }

    /// A month, or a day that starts with its month.
    private func month(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        let word = question.words[index].normalized
        guard let month = Self.months[word] else { return nil }
        // "December 15, 2025", but "December 2025" and "December 15 to 20" aren't one day of 2025.
        if index + 1 < question.words.count, let day = Self.dayNumber(question.words[index + 1].normalized), Self.isEnglishMonth(word) {
            let (year, end) = yearAfter(question, at: index + 2)
            return (.day(day, month: month, year: year), end)
        }
        let (year, end) = yearAfter(question, at: index + 1)
        return (.month(month, year: year), end)
    }

    private func writtenQuarter(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        guard let (quarter, length) = quarter(question, at: index) else { return nil }
        let (year, end) = yearAfter(question, at: index + length)
        return (.quarter(quarter, year: year), end)
    }

    private func writtenYear(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        guard let year = Self.year(question.words[index].normalized) else { return nil }
        guard let next = question.words.dropFirst(index + 1).first?.normalized else { return (.year(year), index + 1) }
        if let month = Self.months[next] { return (.month(month, year: year), index + 2) }
        return (.year(year), ["roku", "rok", "r"].contains(next) ? index + 2 : index + 1)
    }

    /// "roku 2025", "cały rok 2025", "the whole year of 2025": one year, not this one and another.
    private func namedYear(_ question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
        for phrase in ["\(Self.year)", "\(Self.this)|\(Self.whole) \(Self.year)"].flatMap({ [$0, $0 + " of"] }) {
            guard let length = question.length(of: phrase, at: index), index + length < question.words.count,
                  let year = Self.year(question.words[index + length].normalized) else { continue }
            return (.year(year), index + length + 1)
        }
        return nil
    }

    /// The year right after a month or day: "2025", "in 2025", "roku 2025", "zeszłego roku".
    private func yearAfter(_ question: SpendingQuestionWords, at start: Int) -> (Int?, Int) {
        var index = start
        if index < question.words.count, ["w", "in", "of"].contains(question.words[index].normalized) { index += 1 }
        if index + 1 < question.words.count, question.words[index].normalized == "roku", Self.year(question.words[index + 1].normalized) != nil { index += 1 }
        guard index < question.words.count else { return (nil, start) }
        if let year = Self.year(question.words[index].normalized) {
            index += 1
            if index < question.words.count, ["roku", "r"].contains(question.words[index].normalized) { index += 1 }
            return (year, index)
        }
        if case let (.year(year), length)? = relative(question, at: index) { return (year, index + length) }
        return (nil, start)
    }

    func quarter(_ question: SpendingQuestionWords, at index: Int) -> (Int, Int)? {
        let word = question.words[index].normalized
        if word.count == 2, word.first == "q", let number = Int(word.dropFirst()), (1...4).contains(number) { return (number, 1) }
        let ordinals = ["pierwszy|pierwszym|first|1st|1|i", "drugi|drugim|second|2nd|2|ii", "trzeci|trzecim|third|3rd|3|iii", "czwarty|czwartym|fourth|4th|4|iv"]
        for (offset, ordinal) in ordinals.enumerated()
        where question.length(of: "\(ordinal) kwartal|kwartale|kwartalu|quarter", at: index) != nil {
            return (offset + 1, 2)
        }
        return nil
    }

    private static let this = "ten|tym|tego|biezacy|biezacym|biezacego|obecnym|this|current"
    private static let whole = "caly|calym|calego|whole|entire"
    static let last = "zeszly|zeszlym|zeszlego|poprzedni|poprzednim|poprzedniego|ubiegly|ubieglym|ubieglego|ostatni|ostatnim|ostatniego|last|previous|past"
    static let month = "miesiac|miesiacu|miesiaca|miesiacem|miech|miechu|miecha|month"
    static let year = "rok|roku|rokiem|year"
    static let week = "tydzien|tygodniu|tygodnia|tygodniem|week"
    static let quarter = "kwartal|kwartale|kwartalu|quarter"
    private static let weekend = "weekend|weekendu|weekendem"

    /// "od początku roku", "month to date": the month or year it is part of, and how many words it takes.
    func toDate(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        func found(_ phrase: String) -> Int? { question.length(of: phrase, at: index) }
        if let length = found("od poczatku \(Self.month)") ?? found("od poczatku tego miesiaca") ?? found("month to date")
            ?? found("since the start|beginning of the|this month") {
            return (.month(year: today.year, month: today.month), length)
        }
        if let length = found("od poczatku \(Self.year)") ?? found("od poczatku tego roku") ?? found("year to date") ?? found("ytd")
            ?? found("since the start|beginning of the|this year") {
            return (.year(today.year), length)
        }
        return nil
    }

    /// A period and the phrases that mean it. Most words start none of them, so its dates are only worked out on a match.
    private struct Candidate {
        let period: () -> SpendingPeriod
        let phrases: [String]

        init(_ period: @escaping @autoclosure () -> SpendingPeriod, _ phrases: [String]) {
            self.period = period
            self.phrases = phrases
        }
    }

    /// The first period one of whose phrases starts at `index`, and how many words the phrase takes.
    private func first(of candidates: [Candidate], in question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        for candidate in candidates {
            for phrase in candidate.phrases {
                if let length = question.length(of: phrase, at: index) { return (candidate.period(), length) }
            }
        }
        return nil
    }

    /// Days counted from today, which is 0.
    private func days(_ first: Int, _ last: Int) -> SpendingPeriod {
        .days(from: today.adding(first, calendar: calendar), through: today.adding(last, calendar: calendar))
    }

    private var thisMonth: SpendingPeriod { .month(year: today.year, month: today.month) }

    /// 1 is Sunday, as in `Calendar`.
    private var weekday: Int { calendar.component(.weekday, from: today.date(in: calendar)) }

    /// The week `offset` weeks from this one.
    private func week(_ offset: Int) -> SpendingPeriod {
        let start = 7 * offset - (weekday - calendar.firstWeekday + 7) % 7
        return days(start, start + 6)
    }

    /// "yesterday", "w zeszłym tygodniu", "last 3 months" and the like, and how many words they take.
    /// Earlier ones win: "last week" has to be read before "last" can stand for anything else.
    private func relative(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        first(of: [
            Candidate(days(0, 0), ["dzis|dzisiaj|today"]),
            Candidate(days(-2, -2), ["day before yesterday", "przedwczoraj"]),
            Candidate(days(-1, -1), ["wczoraj|yesterday"]),
            Candidate(thisMonth, ["\(Self.this) \(Self.month)"]),
            Candidate(thisMonth.previous(calendar: calendar), ["\(Self.last) \(Self.month)"]),
            Candidate(.year(today.year), ["\(Self.this)|\(Self.whole) \(Self.year)"]),
            Candidate(.year(today.year - 1), ["\(Self.last) \(Self.year)"]),
            Candidate(.month(year: today.year - 1, month: today.month), ["rok temu", "a|one year ago"]),
            Candidate(.year(today.year), ["rocznie|yearly|annually", "per|a year"]),
            Candidate(thisMonth.previous(calendar: calendar), ["miesiac temu", "a|one month ago"]),
            Candidate(week(0), ["\(Self.this) \(Self.week)"]),
            Candidate(week(-1), ["tydzien temu", "a|one week ago"]),
        ], in: question, at: index)
            ?? numberAgo(question, at: index)
            ?? first(of: [Candidate(week(-1), ["\(Self.last) \(Self.week)"])], in: question, at: index)
            ?? summarized(question, at: index)
            ?? namedWeekday(question, at: index)
            ?? weekend(question, at: index)
            ?? quarterOrLately(question, at: index)
            ?? lastNumber(question, at: index)
    }

    /// "podsumowanie roku", "summary of the year", "zestawienie miesiąca"
    private func summarized(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        guard index > 0 && question.matches(["podsum*|statyst*|wydatk*|\(SpendingQuestionParser.reportWords)"], at: index - 1)
            || index > 2 && question.matches(["summary|recap|overview|stats|\(SpendingQuestionParser.reportWords) of the"], at: index - 3) else { return nil }
        return first(of: [
            Candidate(.year(today.year), [Self.year]), Candidate(thisMonth, [Self.month]), Candidate(week(0), [Self.week]),
        ], in: question, at: index)
    }

    /// The latest one: today counts, unless it is "last Thursday".
    private func namedWeekday(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        let today = weekday
        let candidates = Self.weekdays.enumerated().flatMap { offset, name -> [Candidate] in
            let back = (today - 1 - offset + 7) % 7
            let lastBack = back == 0 ? 7 : back
            return [
                Candidate(days(-back, -back), [name]),
                Candidate(days(-lastBack, -lastBack), [
                    "\(Self.last) \(name)", "ostatnia|zeszla|poprzednia|ubiegla|ostatniej|zeszlej|poprzedniej|ubieglej \(name)",
                ]),
            ]
        }
        return first(of: candidates, in: question, at: index)
    }

    private func weekend(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        // Saturday is 7: on Sunday the weekend began yesterday, and on a weekday the latest one is over.
        let latest = -(weekday % 7)
        let isWeekend = latest > -2
        let last = isWeekend ? latest - 7 : latest
        return first(of: [
            Candidate(days(last, last + 1), ["\(Self.last) \(Self.weekend)"]),
            Candidate(days(latest, latest + 1), ["\(Self.this) \(Self.weekend)", "w weekend", "on|over the weekend"]),
        ], in: question, at: index)
    }

    private var thisQuarter: SpendingPeriod {
        let start = (today.month - 1) / 3 * 3 + 1
        return .days(
            from: SpendingDay(year: today.year, month: start, day: 1),
            through: SpendingPeriod.month(year: today.year, month: start + 2).lastDay(calendar: calendar)
        )
    }

    private func quarterOrLately(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        first(of: [
            Candidate(thisQuarter, ["\(Self.this) \(Self.quarter)"]),
            Candidate(thisQuarter.previous(calendar: calendar), ["\(Self.last) \(Self.quarter)"]),
            // "last few months" and "lately" are what charts are asked for.
            Candidate(.lastMonths(6, now: today.date(in: calendar), calendar: calendar), [
                "ostatnie|ostatnich miesiace|miesiacach|miesiecy", "last|past|recent few|couple of months", "last|past|recent few|couple months",
                "recent months",
            ]),
            Candidate(days(-29, 0), ["ostatnio|recently|lately"]),
        ], in: question, at: index)
    }

    /// "two weeks ago", "3 miesiące temu".
    private func numberAgo(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        let words = question.words
        guard index + 2 < words.count, question.length(of: "ago|temu", at: index + 2) != nil,
              let number = Int(words[index].normalized) ?? Self.numbers[words[index].normalized], (1...400).contains(number)
        else { return nil }
        let month = SpendingPeriod.shifted(year: today.year, month: today.month, by: -number)
        return first(of: [
            Candidate(days(-number, -number), ["dni|day|days"]),
            Candidate(week(-number), ["tygodnie|tygodni|week|weeks"]),
            Candidate(.month(year: month.year, month: month.month), ["miesiace|miesiecy|month|months"]),
        ], in: question, at: index + 1).map { ($0.0, 3) }
    }

    /// "ostatnie 3 miesiące", "last 30 days", "przez ostatni tydzień" is not one of these.
    private func lastNumber(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
        let words = question.words
        guard index + 2 < words.count, question.length(of: "ostatnie|ostatnich|ostatnia|last|past|previous", at: index) != nil,
              let number = Int(words[index + 1].normalized) ?? Self.numbers[words[index + 1].normalized], (1...400).contains(number)
        else { return nil }
        let now = today.date(in: calendar)
        switch true {
        case question.length(of: "dni|dniach|day|days", at: index + 2) != nil:
            return (.days(from: today.adding(1 - number, calendar: calendar), through: today), 3)
        case question.length(of: "tygodnie|tygodni|tygodniach|week|weeks", at: index + 2) != nil:
            return (.days(from: today.adding(1 - number * 7, calendar: calendar), through: today), 3)
        case question.length(of: "miesiace|miesiecy|miesiacach|month|months", at: index + 2) != nil:
            return (.lastMonths(number, now: now, calendar: calendar), 3)
        case question.length(of: "lata|lat|latach|year|years", at: index + 2) != nil:
            return (.spanning(
                SpendingDay(year: today.year - number + 1, month: 1, day: 1), SpendingDay(year: today.year, month: 12, day: 31), calendar: calendar
            ), 3)
        default: return nil
        }
    }

    /// Sunday first, as in `Calendar`.
    private static let weekdays = [
        "niedziela|niedziele|niedzieli|sunday", "poniedzialek|poniedzialku|monday", "wtorek|wtorku|tuesday", "sroda|srode|srody|wednesday",
        "czwartek|czwartku|thursday", "piatek|piatku|friday", "sobota|sobote|soboty|saturday",
    ]

    private static let numbers: [String: Int] = [
        "dwa": 2, "dwoch": 2, "dwie": 2, "two": 2, "trzy": 3, "trzech": 3, "three": 3, "cztery": 4, "czterech": 4, "four": 4,
        "piec": 5, "pieciu": 5, "five": 5, "szesc": 6, "szesciu": 6, "six": 6, "dwanascie": 12, "dwunastu": 12, "twelve": 12,
    ]

    static func isMonthName(_ word: String) -> Bool { months[word] != nil }

    static func isWeekdayName(_ word: String) -> Bool { weekdays.contains { $0.split(separator: "|").contains(word[...]) } }

    private static func dayNumber(_ word: String) -> Int? {
        var digits = word
        for suffix in ["st", "nd", "rd", "th"] where digits.hasSuffix(suffix) { digits = String(digits.dropLast(2)) }
        guard digits.count <= 2, let day = Int(digits), (1...31).contains(day) else { return nil }
        return day
    }

    static func year(_ word: String) -> Int? {
        guard word.count == 4, let year = Int(word), (1990...2100).contains(year) else { return nil }
        return year
    }

    private static let dayJoiners: Set<String> = ["do", "to", "a", "and", "i", "until", SpendingQuestionWords.dash]

    private static func isEnglishMonth(_ word: String) -> Bool { englishMonths.contains(word) || shortEnglishMonths[word] != nil }

    private static let shortEnglishMonths = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    private static let englishMonths = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    static func isMonth(_ word: String) -> Bool { months[word] != nil }

    static let months: [String: Int] = {
        let polish = [
            ["styczen", "styczniu", "stycznia", "styczniem"], ["luty", "lutym", "lutego"], ["marzec", "marcu", "marca", "marcem"],
            ["kwiecien", "kwietniu", "kwietnia", "kwietniem"], ["maj", "maju", "maja", "majem"], ["czerwiec", "czerwcu", "czerwca", "czerwcem"],
            ["lipiec", "lipcu", "lipca", "lipcem"], ["sierpien", "sierpniu", "sierpnia", "sierpniem"], ["wrzesien", "wrzesniu", "wrzesnia", "wrzesniem"],
            ["pazdziernik", "pazdzierniku", "pazdziernika", "pazdziernikiem"], ["listopad", "listopadzie", "listopada", "listopadem"],
            ["grudzien", "grudniu", "grudnia", "grudniem"],
        ]
        var result: [String: Int] = [:]
        for (index, words) in polish.enumerated() {
            for word in words + [englishMonths[index]] { result[word] = index + 1 }
        }
        return result.merging(shortEnglishMonths) { full, _ in full }
    }()
}
#endif
