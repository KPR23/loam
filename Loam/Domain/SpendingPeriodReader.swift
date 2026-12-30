#if ASK_LOAM
import Foundation

/// Finds the periods a question names, in Polish or English: "w grudniu 2025", "last 3 months",
/// "od 1 do 15 marca", "yesterday", and which one is only there to compare with.
struct SpendingPeriodReader {
    private(set) var period: SpendingPeriod?
    private(set) var comparison: SpendingPeriod?

    /// "do marca" or "w marcu i w maju": time that no single period here stands for.
    private(set) var isUnsupported = false

    /// The whole month or year when `period` is that "to date": what came before it is the whole one before, not the last few days.
    private(set) var periodToDate: SpendingPeriod?

    /// Set when `period` is a day, month or quarter named without its year.
    private var writtenWithoutYear: Written?

    var hasAny: Bool { period != nil || comparison != nil }

    private let calendar: Calendar
    private let today: SpendingDay

    init(now: Date, calendar: Calendar) {
        self.calendar = calendar
        today = SpendingDay(now, calendar: calendar)
    }

    /// A period as written, before what it leaves out is filled in.
    private enum Written {
        case day(Int, month: Int?, year: Int?)
        case month(Int, year: Int?)
        case quarter(Int, year: Int?)
        case year(Int)
        case fixed(SpendingPeriod)
        /// Two periods joined into one, with the year if either end had it.
        case range(SpendingPeriod, year: Int?)
        /// The month or year in progress, up to today.
        case toDate(SpendingPeriod)
        /// "… z poprzednim": the one before whatever it is compared with.
        case previous

        var isDay: Bool { if case .day = self { true } else { false } }

        var year: Int? {
            switch self {
            case let .day(_, _, year), let .month(_, year), let .quarter(_, year): year
            case let .range(_, year): year
            case let .year(year): year
            case .fixed, .toDate, .previous: nil
            }
        }
    }

    private struct Mention {
        var written: Written
        var range: Range<Int>
        var isOnlyCompared = false
    }

    private static let strictlyComparing: Set<String> = ["niz", "than", "vs", "versus", "wzgledem", "against", "porownaniu", "stosunku", "compared"]
    private static let skippedBeforePeriod: Set<String> = ["w", "we", "in", "the", "na", "z", "ze", "to", "with", "do", "za", "for", "on"]

    /// Uses the words of every period in `question`. False when they don't make one question, such as three different months.
    mutating func read(_ question: inout SpendingQuestionWords) -> Bool {
        var mentions: [Mention] = []
        var index = 0
        while index < question.words.count {
            if !question.isUsed(index), let (written, end) = written(in: question, at: index) {
                mentions.append(Mention(written: written, range: index..<end))
                question.use(index..<end)
                index = end
            } else {
                index += 1
            }
        }
        guard joinRanges(&mentions, &question) else { return false }
        if isUnsupported { return true }
        for index in mentions.indices {
            let start = mentions[index].range.lowerBound
            if isMoreThan(mentions[index], in: question), question.words[start - 1].normalized == "od" {
                question.use(start - 1..<start)
                mentions[index].isOnlyCompared = true
            } else {
                mentions[index].isOnlyCompared = isCompared(mentions[index], in: question)
            }
            if start > 0, question.words[start - 1].normalized == "do", !question.isUsed(start - 1), !mentions[index].isOnlyCompared {
                isUnsupported = true
            }
        }
        return choose(from: &mentions)
    }

    /// Which of the periods found is asked about, and which is compared with.
    private mutating func choose(from mentions: inout [Mention]) -> Bool {
        switch mentions.count {
        case 0: return true
        case 1:
            guard let found = resolve(mentions[0].written) else { return false }
            if mentions[0].isOnlyCompared { comparison = found } else { period = found }
            if case let .toDate(whole) = mentions[0].written { periodToDate = whole }
            switch mentions[0].written {
            case .day(_, _, nil), .month(_, nil), .quarter(_, nil): writtenWithoutYear = period == nil ? nil : mentions[0].written
            default: break
            }
            return true
        case 2:
            // "Czy wydałem więcej niż w listopadzie w grudniu" names the compared one first.
            if mentions[0].isOnlyCompared, !mentions[1].isOnlyCompared { mentions.swapAt(0, 1) }
            guard let first = resolve(mentions[0].written) else { return false }
            if case let .toDate(whole) = mentions[0].written {
                guard let second = resolve(mentions[1].written, after: whole, year: nil) else { return false }
                periodToDate = whole
                (period, comparison) = (first, second.upTo(today, of: whole, calendar: calendar) ?? second)
            } else {
                guard let second = resolve(mentions[1].written, after: first, year: mentions[0].written.year) else { return false }
                (period, comparison) = (first, second)
            }
            return period != comparison
        default: return false
        }
    }

    private func isCompared(_ mention: Mention, in question: SpendingQuestionWords) -> Bool {
        var index = mention.range.lowerBound - 1
        // "Compare my spending with October", but "porównaj wydatki z października" is about October.
        if index > 0, question.contains(["porown*|compare"]) {
            let opener = question.words[index].normalized, last = question.words[mention.range.upperBound - 1].normalized
            if ["with", "to"].contains(opener) { return true }
            if ["z", "ze", "do"].contains(opener), ["em", "ym"].contains(where: last.hasSuffix) || Self.year(last) != nil { return true }
        }
        while index >= 0 {
            let word = question.words[index].normalized
            if Self.strictlyComparing.contains(word) { return true }
            guard Self.skippedBeforePeriod.contains(word) else { return false }
            index -= 1
        }
        return false
    }

    // MARK: Ranges

    /// Turns "od … do …", "from … to …" and "1–15 marca" into one mention, and "od marca" into one through today.
    private mutating func joinRanges(_ mentions: inout [Mention], _ question: inout SpendingQuestionWords) -> Bool {
        let isComparison = question.contains(["porown*|compar*|roznic*|difference"])
        guard isComparison || question.contains(["niz|than|vs|versus|wzgledem|against|stosunku"]) || addUp(&mentions, &question) else {
            isUnsupported = true
            return true
        }
        var index = 0
        while index < mentions.count {
            let start = mentions[index]
            let opener = start.range.lowerBound > 0 ? question.words[start.range.lowerBound - 1].normalized : ""
            // "The difference between May and June" is about both months, not everything from one to the other.
            if isComparison, ["between", "miedzy", "pomiedzy"].contains(opener) {
                question.use(start.range.lowerBound - 1..<start.range.lowerBound)
            }
            // "Compare from May to June" may mean the two months; a range needs something else to be compared with.
            if index + 1 < mentions.count, !isComparison || mentions.count > 2 && !["between", "miedzy", "pomiedzy"].contains(opener) {
                let next = mentions[index + 1]
                var gap = question.words[start.range.upperBound..<next.range.lowerBound].map(\.normalized)
                gap.removeAll { ["the", "w"].contains($0) }
                let joins: Bool = switch gap.first ?? "" {
                case "do", "until", "till", "through", SpendingQuestionWords.dash: true
                case "to": ["from", "od"].contains(opener) || isComparison || start.written.isDay && next.written.isDay
                case "a", "i", "and": ["between", "miedzy", "pomiedzy"].contains(opener)
                default: false
                }
                if joins, gap.count == 1 {
                    if let range = range(from: start.written, through: next.written) {
                        let hasOpener = ["from", "od", "between", "miedzy", "pomiedzy"].contains(opener)
                        let whole = (start.range.lowerBound - (hasOpener ? 1 : 0))..<next.range.upperBound
                        question.use(whole)
                        mentions.replaceSubrange(index...index + 1, with: [Mention(written: .range(range, year: start.written.year ?? next.written.year), range: whole)])
                    } else if gap[0] != SpendingQuestionWords.dash {
                        return false
                    }
                    index += 1
                    continue
                }
            }
            if ["od", "since"].contains(opener), !isMoreThan(start, in: question), let first = resolve(start.written)?.firstDay, first <= today {
                question.use(start.range.lowerBound - 1..<start.range.upperBound)
                mentions[index].written = .fixed(.spanning(first, today, calendar: calendar))
            }
            index += 1
        }
        // A day number without its month only means something as the start of a range.
        return !mentions.contains { if case .day(_, month: nil, _) = $0.written { true } else { false } }
    }

    /// "w listopadzie i grudniu" is one stretch of time. False when the two have a gap between them or there are more of them.
    private func addUp(_ mentions: inout [Mention], _ question: inout SpendingQuestionWords) -> Bool {
        for index in mentions.indices.dropLast() {
            let (first, second) = (mentions[index], mentions[index + 1])
            let opener = first.range.lowerBound > 0 ? question.words[first.range.lowerBound - 1].normalized : ""
            let gap = question.words[first.range.upperBound..<second.range.lowerBound].map(\.normalized).filter { !["w", "we", "in", "the", "on"].contains($0) }
            guard gap.count == 1, ["i", "oraz", "and"].contains(gap[0]), !["between", "miedzy", "pomiedzy"].contains(opener) else { continue }
            guard mentions.count == 2, let both = adjacent(first.written, second.written) ?? adjacent(second.written, first.written) else { return false }
            let whole = first.range.lowerBound..<second.range.upperBound
            question.use(whole)
            mentions = [Mention(written: .range(both, year: first.written.year ?? second.written.year), range: whole)]
            return true
        }
        return true
    }

    /// Both as one period when `second` starts the day after `first` ends.
    private func adjacent(_ first: Written, _ second: Written) -> SpendingPeriod? {
        guard let both = range(from: first, through: second),
              let end = resolve(Self.with(year: both.lastDay(calendar: calendar).year, second)) else { return nil }
        var start = Self.with(year: both.firstDay.year, first)
        if case let .day(day, nil, _) = first { start = .day(day, month: end.firstDay.month, year: end.firstDay.year) }
        guard let start = resolve(start), start.firstDay == both.firstDay,
              start.lastDay(calendar: calendar).adding(1, calendar: calendar) == end.firstDay else { return nil }
        return both
    }

    /// "więcej od zeszłego miesiąca" is "than", not "since".
    private func isMoreThan(_ mention: Mention, in question: SpendingQuestionWords) -> Bool {
        mention.range.lowerBound > 1 && ["wiecej", "mniej"].contains(question.words[mention.range.lowerBound - 2].normalized)
    }

    private func range(from start: Written, through end: Written) -> SpendingPeriod? {
        // "from March 2025 to May" ends that year, and "from November 2025 to January" the year after.
        var end = end
        if end.year == nil, let year = start.year, let first = resolve(start)?.firstDay {
            let sameYear = Self.with(year: year, end)
            end = resolve(sameYear).map { $0.lastDay(calendar: calendar) < first } == true ? Self.with(year: year + 1, end) : sameYear
        }
        guard let last = resolve(end) else { return nil }
        let lastDay = last.lastDay(calendar: calendar)
        var written = start
        // "od stycznia do marca 2025": the start leans on the end for its year, and "od 1 do 15 marca" for its month.
        if case let .day(day, nil, _) = start {
            written = .day(day, month: last.firstDay.month, year: last.firstDay.year)
        } else if start.year == nil {
            written = Self.with(year: lastDay.year, start)
        }
        guard var first = resolve(written) else { return nil }
        if start.year == nil, first.firstDay > lastDay { first = resolve(Self.with(year: lastDay.year - 1, start)) ?? first }
        guard first.firstDay <= lastDay else { return nil }
        return .spanning(first.firstDay, lastDay, calendar: calendar)
    }

    private static func with(year: Int, _ written: Written) -> Written {
        switch written {
        case let .day(day, month, nil): .day(day, month: month, year: year)
        case let .month(month, nil): .month(month, year: year)
        case let .quarter(quarter, nil): .quarter(quarter, year: year)
        default: written
        }
    }

    // MARK: Filling in what is left out

    /// A period without its year is the latest one that has begun.
    private func resolve(_ written: Written) -> SpendingPeriod? {
        switch written {
        case let .fixed(period), let .range(period, _): return period
        case let .toDate(whole): return .spanning(whole.firstDay, today, calendar: calendar)
        case .previous: return nil
        case let .year(year): return .year(year)
        case let .month(month, year):
            return .month(year: year ?? (month > today.month ? today.year - 1 : today.year), month: month)
        case let .quarter(quarter, year):
            let first = quarter * 3 - 2
            let start = SpendingDay(year: year ?? (first > today.month ? today.year - 1 : today.year), month: first, day: 1)
            let end = SpendingPeriod.month(year: start.year, month: first + 2).lastDay(calendar: calendar)
            return .days(from: start, through: end)
        case let .day(day, month, year):
            guard let month else { return nil }
            // 29 February is up to eight years back, across a century without one.
            let years = year.map { [$0] } ?? (0...8).map { today.year - $0 }
            return years.lazy.map { SpendingDay(year: $0, month: month, day: day) }
                .first { $0.exists(in: calendar) && (year != nil || $0 <= today) }
                .map { .days(from: $0, through: $0) }
        }
    }

    /// A second period leans on the first for whatever it leaves out: "December 2025 vs 2024" is December 2024.
    /// `year` is the one written with the first.
    private func resolve(_ written: Written, after first: SpendingPeriod, year: Int?) -> SpendingPeriod? {
        switch (written, first) {
        case (.previous, _): return first.previous(calendar: calendar)
        case let (.year(year), .month(_, month)), let (.fixed(.year(year)), .month(_, month)):
            return .month(year: year, month: month)
        case let (.year(year), .days(start, end)), let (.fixed(.year(year)), .days(start, end)):
            let offset = year - end.year
            var (start, end) = (start, end)
            start.year += offset
            end.year += offset
            guard start.exists(in: calendar), end.exists(in: calendar) else { return nil }
            return .days(from: start, through: end)
        case (.month(_, nil), _), (.quarter(_, nil), _), (.day(_, _, nil), _):
            // Without any year, each is the latest that began: in January, "December vs January" spans two years.
            guard let year, let sameYear = resolve(Self.with(year: year, written)), sameYear.firstDay <= today else { return resolve(written) }
            return sameYear
        default: return resolve(written)
        }
    }

    /// "And April?" after March 2025 is April 2025, and after December 2025 "and January?" is the month right after it.
    mutating func lean(on previous: SpendingPeriod) {
        guard let written = writtenWithoutYear, previous.lastDay(calendar: calendar).year < today.year else { return }
        let (first, last) = (previous.firstDay, previous.lastDay(calendar: calendar))
        func distance(_ day: SpendingDay) -> Int {
            let index = day.year * 12 + day.month
            return max(0, first.year * 12 + first.month - index, index - last.year * 12 - last.month)
        }
        let candidates = (first.year - 1...last.year + 1).compactMap { resolve(Self.with(year: $0, written)) }.filter { $0.firstDay <= today }
        // The later one when two are just as near.
        if let nearest = candidates.reversed().min(by: { distance($0.firstDay) < distance($1.firstDay) }) { period = nearest }
    }

    /// What "more than last week" is about: the period in progress right after the one compared with.
    func current(comparedWith earlier: SpendingPeriod) -> SpendingPeriod? {
        switch earlier {
        case .year: return .year(today.year)
        case .month: return .month(year: today.year, month: today.month)
        case let .days(first, last):
            let next = last.adding(1, calendar: calendar)
            let end: SpendingDay
            if earlier.isWholeMonths(calendar: calendar) {
                let month = SpendingPeriod.shifted(year: first.year, month: first.month, by: earlier.months.count * 2 - 1)
                end = SpendingPeriod.month(year: month.year, month: month.month).lastDay(calendar: calendar)
            } else {
                end = last.adding(earlier.dayCount(calendar: calendar), calendar: calendar)
            }
            return next <= today && today <= end ? .spanning(next, end, calendar: calendar) : nil
        }
    }

    // MARK: Words

    private func written(in question: SpendingQuestionWords, at index: Int) -> (Written, Int)? {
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

    private func quarter(_ question: SpendingQuestionWords, at index: Int) -> (Int, Int)? {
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
    private static let last = "zeszly|zeszlym|zeszlego|poprzedni|poprzednim|poprzedniego|ubiegly|ubieglym|ubieglego|ostatni|ostatnim|ostatniego|last|previous|past"
    private static let month = "miesiac|miesiacu|miesiaca|miesiacem|month"
    private static let year = "rok|roku|rokiem|year"
    private static let week = "tydzien|tygodniu|tygodnia|tygodniem|week"
    private static let quarter = "kwartal|kwartale|kwartalu|quarter"
    private static let weekend = "weekend|weekendu|weekendem"

    /// "od początku roku", "month to date": the month or year it is part of, and how many words it takes.
    private func toDate(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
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
    private func relative(_ question: SpendingQuestionWords, at index: Int) -> (SpendingPeriod, Int)? {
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

    private static func year(_ word: String) -> Int? {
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

    private static let months: [String: Int] = {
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
