#if ASK_LOAM
import Foundation

extension SpendingPeriodReader {
    func written(in question: SpendingQuestionWords, at index: Int) -> (Written, Int)? { // swiftlint:disable:this cyclomatic_complexity - Older than the limit.
        let words = question.words
        if let date = words[index].date { return (.day(date.day, month: date.month, year: date.year), index + 1) }
        if let (whole, length) = toDate(question, at: index) { return (.toDate(whole), index + length) }
        if let (period, length) = relative(question, at: index) { return (.fixed(period), index + length) }
        let word = words[index].normalized
        if index > 1, question.length(of: "poprzednim|poprzedniego|zeszlym|zeszlego|ubieglym|ubieglego", at: index) != nil { return (.previous, index + 1) }
        if index > 1, let length = question.length(of: "previous|prior one", at: index) { return (.previous, index + length) }
        if index > 1, index == words.count - 1, word == "previous" { return (.previous, index + 1) }

        // "December 1st to 10th": the second day is of the month before the first.
        if let day = Self.dayNumber(word), index > 2, Self.dayJoiners.contains(words[index - 1].normalized),
           Self.dayNumber(words[index - 2].normalized) != nil, Self.isEnglishMonth(words[index - 3].normalized) {
            let (year, end) = yearAfter(question, at: index + 1)
            return (.day(day, month: Self.months[words[index - 3].normalized], year: year), end)
        }
        // "15 grudnia 2025", "15th of December"
        if let day = Self.dayNumber(word) {
            var next = index + 1
            if next < words.count, words[next].normalized == "of" { next += 1 }
            if next < words.count, let month = Self.months[words[next].normalized] {
                let (year, end) = yearAfter(question, at: next + 1)
                return (.day(day, month: month, year: year), end)
            }
            // "od 1 do 15 marca"
            if index + 2 < words.count, Self.dayJoiners.contains(words[index + 1].normalized), Self.dayNumber(words[index + 2].normalized) != nil {
                return (.day(day, month: nil, year: nil), index + 1)
            }
        }
        if let month = Self.months[word] {
            // "December 15, 2025", but "December 2025" and "December 15 to 20" aren't one day of 2025.
            if index + 1 < words.count, let day = Self.dayNumber(words[index + 1].normalized), Self.isEnglishMonth(word) {
                let (year, end) = yearAfter(question, at: index + 2)
                return (.day(day, month: month, year: year), end)
            }
            let (year, end) = yearAfter(question, at: index + 1)
            return (.month(month, year: year), end)
        }
        if let (quarter, length) = quarter(question, at: index) {
            let (year, end) = yearAfter(question, at: index + length)
            return (.quarter(quarter, year: year), end)
        }
        if let year = Self.year(word) {
            var next = index + 1
            if next < words.count, let month = Self.months[words[next].normalized] { return (.month(month, year: year), next + 1) }
            if next < words.count, ["roku", "rok", "r"].contains(words[next].normalized) { next += 1 }
            return (.year(year), next)
        }
        return nil
    }

    /// The year right after a month or day: "2025", "in 2025", "zeszłego roku".
    private func yearAfter(_ question: SpendingQuestionWords, at start: Int) -> (Int?, Int) {
        var index = start
        if index < question.words.count, ["w", "in", "of"].contains(question.words[index].normalized) { index += 1 }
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
    static let last = "zeszly|zeszlym|zeszlego|poprzedni|poprzednim|poprzedniego|ubiegly|ubieglym|ubieglego|ostatni|ostatnim|ostatniego|last|previous|past"
    static let month = "miesiac|miesiacu|miesiaca|miesiacem|month"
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

    /// "yesterday", "w zeszłym tygodniu", "last 3 months" and the like, and how many words they take.
    private func relative(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? { // swiftlint:disable:this cyclomatic_complexity function_body_length - Older than the limit.
        func found(_ phrase: String) -> Int? { question.length(of: phrase, at: index) }
        func days(_ first: Int, _ last: Int) -> SpendingPeriod {
            .days(from: today.adding(first, calendar: calendar), through: today.adding(last, calendar: calendar))
        }
        let thisMonth = SpendingPeriod.month(year: today.year, month: today.month)

        if let length = found("dzis|dzisiaj|today") { return (days(0, 0), length) }
        if let length = found("day before yesterday") ?? found("przedwczoraj") { return (days(-2, -2), length) }
        if let length = found("wczoraj|yesterday") { return (days(-1, -1), length) }

        if let length = found("\(Self.this) \(Self.month)") { return (thisMonth, length) }
        if let length = found("\(Self.last) \(Self.month)") { return (thisMonth.previous(calendar: calendar), length) }
        if let length = found("\(Self.this) \(Self.year)") { return (.year(today.year), length) }
        if let length = found("\(Self.last) \(Self.year)") { return (.year(today.year - 1), length) }

        if let length = found("rok temu") ?? found("a|one year ago") { return (.month(year: today.year - 1, month: today.month), length) }
        if let length = found("rocznie|yearly|annually") ?? found("per|a year") { return (.year(today.year), length) }
        if let length = found("miesiac temu") ?? found("a|one month ago") { return (thisMonth.previous(calendar: calendar), length) }

        let weekday = calendar.component(.weekday, from: today.date(in: calendar))
        let sinceWeekStart = (weekday - calendar.firstWeekday + 7) % 7
        if let length = found("\(Self.this) \(Self.week)") { return (days(-sinceWeekStart, 6 - sinceWeekStart), length) }
        if let length = found("tydzien temu") ?? found("a|one week ago") { return (days(-sinceWeekStart - 7, -sinceWeekStart - 1), length) }
        if let (count, unit) = numberAgo(question, at: index) {
            switch unit {
            case .day: return (days(-count, -count), 3)
            case .week: return (days(-sinceWeekStart - 7 * count, -sinceWeekStart - 7 * count + 6), 3)
            case .month:
                let month = SpendingPeriod.shifted(year: today.year, month: today.month, by: -count)
                return (.month(year: month.year, month: month.month), 3)
            }
        }
        if let length = found("\(Self.last) \(Self.week)") { return (days(-sinceWeekStart - 7, -sinceWeekStart - 1), length) }
        // "podsumowanie roku", "summary of the year"
        if index > 0, question.matches(["podsum*|statyst*|wydatk*"], at: index - 1)
            || index > 2 && question.matches(["summary|recap|overview|stats of the"], at: index - 3) {
            if let length = found(Self.year) { return (.year(today.year), length) }
            if let length = found(Self.month) { return (thisMonth, length) }
            if let length = found(Self.week) { return (days(-sinceWeekStart, 6 - sinceWeekStart), length) }
        }
        for (offset, name) in Self.weekdays.enumerated() {
            // The latest one: today counts, unless it is "last Thursday".
            let back = (weekday - 1 - offset + 7) % 7
            if let length = found(name) { return (days(-back, -back), length) }
            if let length = found("\(Self.last) \(name)") ?? found("ostatnia|zeszla|poprzednia|ubiegla|ostatniej|zeszlej|poprzedniej|ubieglej \(name)") {
                let back = back == 0 ? 7 : back
                return (days(-back, -back), length)
            }
        }
        // Saturday is 7: on Sunday the weekend began yesterday, and on a weekday the latest one is over.
        let sinceSaturday = weekday % 7
        let isWeekend = sinceSaturday < 2
        if let length = found("\(Self.last) \(Self.weekend)") {
            let start = -sinceSaturday - (isWeekend ? 7 : 0)
            return (days(start, start + 1), length)
        }
        if let length = found("\(Self.this) \(Self.weekend)") ?? found("w weekend") ?? found("on|over the weekend") {
            return (days(-sinceSaturday, -sinceSaturday + 1), length)
        }

        let quarterStart = SpendingPeriod.month(year: today.year, month: (today.month - 1) / 3 * 3 + 1)
        let quarterEnd = SpendingPeriod.shifted(year: today.year, month: quarterStart.firstDay.month, by: 2)
        let thisQuarter = SpendingPeriod.days(
            from: quarterStart.firstDay, through: SpendingPeriod.month(year: quarterEnd.year, month: quarterEnd.month).lastDay(calendar: calendar)
        )
        if let length = found("\(Self.this) \(Self.quarter)") { return (thisQuarter, length) }
        if let length = found("\(Self.last) \(Self.quarter)") { return (thisQuarter.previous(calendar: calendar), length) }

        // "last few months" and "lately" are what charts are asked for.
        if let length = found("ostatnie|ostatnich miesiace|miesiacach|miesiecy") ?? found("last|past|recent few|couple of months")
            ?? found("last|past|recent few|couple months") ?? found("recent months") {
            return (.lastMonths(6, now: today.date(in: calendar), calendar: calendar), length)
        }
        if let length = found("ostatnio|recently|lately") { return (days(-29, 0), length) }
        return lastNumber(question, at: index)
    }

    private enum AgoUnit { case day, week, month }

    /// "two weeks ago", "3 miesiące temu".
    private func numberAgo(_ question: SpendingQuestionWords, at index: Int) -> (Int, AgoUnit)? {
        let words = question.words
        guard index + 2 < words.count, question.length(of: "ago|temu", at: index + 2) != nil,
              let number = Int(words[index].normalized) ?? Self.numbers[words[index].normalized], (1...400).contains(number)
        else { return nil }
        if question.length(of: "dni|day|days", at: index + 1) != nil { return (number, .day) }
        if question.length(of: "tygodnie|tygodni|week|weeks", at: index + 1) != nil { return (number, .week) }
        if question.length(of: "miesiace|miesiecy|month|months", at: index + 1) != nil { return (number, .month) }
        return nil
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
