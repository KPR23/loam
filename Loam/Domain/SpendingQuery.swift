#if ASK_LOAM
import Foundation

/// A calendar day on its own, without a time or a time zone.
struct SpendingDay: Hashable, Comparable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    static func < (lhs: SpendingDay, rhs: SpendingDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, calendar: Calendar = AppPreferences.calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    func date(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }

    func adding(_ days: Int, calendar: Calendar) -> SpendingDay {
        SpendingDay(calendar.date(byAdding: .day, value: days, to: date(in: calendar)) ?? .distantPast, calendar: calendar)
    }

    /// False for a day no calendar has, such as 31 April.
    func exists(in calendar: Calendar) -> Bool {
        SpendingDay(date(in: calendar), calendar: calendar) == self
    }
}

/// A stretch of time a spending question is about. Both ends of `days` count.
enum SpendingPeriod: Hashable, Sendable {
    case month(year: Int, month: Int)
    case year(Int)
    case days(from: SpendingDay, through: SpendingDay)

    /// The period between two days, as a plain month or year when it is exactly one.
    static func spanning(_ first: SpendingDay, _ last: SpendingDay, calendar: Calendar) -> SpendingPeriod {
        let month = SpendingPeriod.month(year: first.year, month: first.month)
        if month.firstDay == first, month.lastDay(calendar: calendar) == last { return month }
        let year = SpendingPeriod.year(first.year)
        if year.firstDay == first, year.lastDay(calendar: calendar) == last { return year }
        return .days(from: first, through: last)
    }

    /// The month in progress and the `count - 1` before it.
    static func lastMonths(_ count: Int, now: Date, calendar: Calendar) -> SpendingPeriod {
        let today = SpendingDay(now, calendar: calendar)
        let first = shifted(year: today.year, month: today.month, by: 1 - count)
        let current = SpendingPeriod.month(year: today.year, month: today.month)
        return spanning(
            SpendingDay(year: first.year, month: first.month, day: 1), current.lastDay(calendar: calendar), calendar: calendar
        )
    }

    static func shifted(year: Int, month: Int, by months: Int) -> (year: Int, month: Int) {
        let index = year * 12 + month - 1 + months
        return (index / 12, index % 12 + 1)
    }

    var firstDay: SpendingDay {
        switch self {
        case let .month(year, month): SpendingDay(year: year, month: month, day: 1)
        case let .year(year): SpendingDay(year: year, month: 1, day: 1)
        case let .days(first, _): first
        }
    }

    func lastDay(calendar: Calendar = AppPreferences.calendar) -> SpendingDay {
        switch self {
        case let .month(year, month):
            let next = Self.shifted(year: year, month: month, by: 1)
            return SpendingDay(year: next.year, month: next.month, day: 1).adding(-1, calendar: calendar)
        case let .year(year): return SpendingDay(year: year, month: 12, day: 31)
        case let .days(_, last): return last
        }
    }

    func dates(calendar: Calendar = AppPreferences.calendar) -> Range<Date> {
        let start = firstDay.date(in: calendar)
        return start..<max(start, lastDay(calendar: calendar).adding(1, calendar: calendar).date(in: calendar))
    }

    /// Whether `date` falls inside it, by the days of `calendar`.
    func contains(_ date: Date, calendar: Calendar = AppPreferences.calendar) -> Bool {
        dates(calendar: calendar).contains(date)
    }

    func dayCount(calendar: Calendar) -> Int {
        let range = dates(calendar: calendar)
        return calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 1
    }

    /// The calendar months it touches, oldest first.
    var months: [DatePeriod] {
        let first = firstDay, last: SpendingDay
        switch self {
        case let .month(year, month): return [.month(year: year, month: month)]
        case let .year(year): last = SpendingDay(year: year, month: 12, day: 31)
        case let .days(_, through): last = through
        }
        let count = (last.year - first.year) * 12 + last.month - first.month
        guard count >= 0 else { return [] }
        return (0...count).map { offset in
            let month = Self.shifted(year: first.year, month: first.month, by: offset)
            return .month(year: month.year, month: month.month)
        }
    }

    /// Whether it starts on the 1st and ends on the last day of a month.
    func isWholeMonths(calendar: Calendar) -> Bool {
        firstDay.day == 1 && lastDay(calendar: calendar).adding(1, calendar: calendar).day == 1
    }

    /// This period up to as far as `current` has got by `today`, so the two cover the same days:
    /// all of February by 30 March. Nil when the two aren't of a kind or `current` isn't going on.
    func upTo(_ today: SpendingDay, of current: SpendingPeriod, calendar: Calendar) -> SpendingPeriod? {
        let first = firstDay, end = lastDay(calendar: calendar)
        guard current.firstDay <= today, today < current.lastDay(calendar: calendar), end < current.firstDay else { return nil }
        let reached: SpendingDay
        switch (self, current) {
        case (.month, .month): reached = SpendingDay(year: first.year, month: first.month, day: min(today.day, end.day))
        case (.year, .year):
            let day = SpendingDay(year: first.year, month: today.month, day: today.day)
            // 29 February in a year without one.
            reached = day.exists(in: calendar) ? day : SpendingDay(year: first.year, month: 2, day: 28)
        case (.days, .days) where isWholeMonths(calendar: calendar) && current.isWholeMonths(calendar: calendar) && months.count == current.months.count:
            // Quarters differ in length; the 10th of the second month matches the 10th of the second month.
            let passed = (today.year - current.firstDay.year) * 12 + today.month - current.firstDay.month
            let month = Self.shifted(year: first.year, month: first.month, by: passed)
            let last = SpendingPeriod.month(year: month.year, month: month.month).lastDay(calendar: calendar)
            reached = SpendingDay(year: month.year, month: month.month, day: min(today.day, last.day))
        case (.days, .days) where dayCount(calendar: calendar) == current.dayCount(calendar: calendar):
            let elapsed = SpendingPeriod.days(from: current.firstDay, through: today).dayCount(calendar: calendar)
            reached = first.adding(elapsed - 1, calendar: calendar)
        default: return nil
        }
        return reached < end ? .days(from: first, through: reached) : self
    }

    /// The period just as long that ends right before this one.
    func previous(calendar: Calendar) -> SpendingPeriod {
        switch self {
        case let .month(year, month):
            let earlier = Self.shifted(year: year, month: month, by: -1)
            return .month(year: earlier.year, month: earlier.month)
        case let .year(year): return .year(year - 1)
        case let .days(first, _):
            let dayBefore = first.adding(-1, calendar: calendar)
            if isWholeMonths(calendar: calendar) {
                let start = Self.shifted(year: first.year, month: first.month, by: -months.count)
                return .spanning(SpendingDay(year: start.year, month: start.month, day: 1), dayBefore, calendar: calendar)
            }
            return .spanning(first.adding(-dayCount(calendar: calendar), calendar: calendar), dayBefore, calendar: calendar)
        }
    }
}

/// Which expenses a question is about. Nothing set means all of them.
struct SpendingFilter: Equatable, Sendable {
    /// Any of these.
    var categories: [SpendCategory] = []
    /// Names to look for in the title or merchant, as the person wrote them ("Biedronce"). Any of them will do;
    /// a name of several words needs them all.
    var names: [String] = []
    var excludedCategories: [SpendCategory] = []
    var excludedNames: [String] = []

    var isEmpty: Bool { self == SpendingFilter() }

    func matches(_ expense: ExpenseRecord, userId: UUID) -> Bool {
        let category = expense.spendCategory(for: userId)
        if !categories.isEmpty, !categories.contains(category) { return false }
        if excludedCategories.contains(category) { return false }
        guard !names.isEmpty || !excludedNames.isEmpty else { return true }
        let words = Self.searchedWords(expense)
        if !names.isEmpty, !names.contains(where: { SpendingWords.all(of: $0, appearIn: words) }) { return false }
        return !excludedNames.contains { SpendingWords.all(of: $0, appearIn: words) }
    }

    /// The words names are looked for in.
    static func searchedWords(_ expense: ExpenseRecord) -> [String] {
        SpendingWords.split([expense.title, expense.merchant].compactMap { $0 }.joined(separator: " "))
    }

    /// This filter as a follow-up to `previous`: "and without Lidl?" narrows it further, "and transport?" replaces it.
    func continuing(_ previous: SpendingFilter) -> SpendingFilter {
        guard categories.isEmpty, names.isEmpty else { return self }
        var merged = previous
        merged.excludedCategories += excludedCategories.filter { !previous.excludedCategories.contains($0) }
        merged.excludedNames += excludedNames.filter { !previous.excludedNames.contains($0) }
        return merged
    }
}

/// A question about spending, already reduced to what Swift can answer. Whatever turns words into
/// this (a parser, the on-device model) never does arithmetic: the numbers come from `SpendingQueryEngine`.
struct SpendingQuery: Equatable, Sendable {
    enum Grouping: Hashable, Sendable {
        case category, merchant, weekday, day, month
    }

    enum AverageUnit: Hashable, Sendable {
        case day, week, month, purchase
    }

    enum Kind: Hashable, Sendable {
        /// How much, on its own or against another period.
        case total
        /// The total with what it was mostly made of.
        case summary
        /// Where, on what or when the most went.
        case ranking(Grouping)
        case largest
        case average(AverageUnit)
        case count
        /// What went up or down by category since `comparison`.
        case changes
        /// What the current month will probably come to.
        case forecast
        /// The latest expense that matches.
        case lastTime
        /// Who owes whom. The period and the filter's categories don't matter; its name is a person's.
        case balances
    }

    var period: SpendingPeriod
    /// A second period to compare with ("December 2025 vs December 2024").
    var comparison: SpendingPeriod?
    var filter = SpendingFilter()
    var kind: Kind = .total
    /// How many rows were asked for ("top 3").
    var limit: Int?
    /// The whole month or year `period` is part of when it was asked for "to date".
    var wholePeriod: SpendingPeriod?
    /// Words in `filter.names` that may be no name at all, such as "zapodaj" in "zapodaj podsumowanie".
    var unsureWords: [String] = []
}

extension SpendingQuery {
    /// The question without the unsure words that are in none of `expenses`, and those words.
    func leavingOutUnknownWords(in expenses: [ExpenseRecord]) -> (query: SpendingQuery, unknown: [String]) {
        guard !unsureWords.isEmpty else { return (self, []) }
        let known = Array(Set(expenses.flatMap(SpendingFilter.searchedWords)))
        let unknown = unsureWords.filter { !SpendingWords.all(of: $0, appearIn: known) }
        var query = self
        query.unsureWords = []
        query.filter.names = filter.names.compactMap { name in
            let words = name.components(separatedBy: " ").filter { !unknown.contains($0) }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
        return (query, unknown)
    }

    /// What came before `period`: for the month to date, as many days of the month before.
    func previousPeriod(now: Date, calendar: Calendar) -> SpendingPeriod {
        let before = (wholePeriod ?? period).previous(calendar: calendar)
        return wholePeriod.flatMap { before.upTo(SpendingDay(now, calendar: calendar), of: $0, calendar: calendar) } ?? before
    }

    /// The longest question answered: three years against three years is already 72 months to load.
    static let longestPeriodInMonths = 36
    /// Complete months a forecast learns from.
    static let forecastHistoryMonths = 3

    var isTooLong: Bool {
        [period, comparison].compactMap { $0 }.contains { $0.months.count > Self.longestPeriodInMonths }
    }

    /// Every month the question needs, each once.
    var months: [DatePeriod] {
        var periods = [period] + (comparison.map { [$0] } ?? [])
        if kind == .forecast {
            let first = period.firstDay
            periods += (1...Self.forecastHistoryMonths).map { back in
                let month = SpendingPeriod.shifted(year: first.year, month: first.month, by: -back)
                return .month(year: month.year, month: month.month)
            }
        }
        var months: [DatePeriod] = []
        for month in periods.flatMap(\.months) where !months.contains(month) { months.append(month) }
        return months
    }
}

/// Compares words the way people type them: without case, accents or the ending Polish grammar adds.
enum SpendingWords {
    nonisolated static func normalized(_ text: String) -> String {
        // "ł" has no decomposition, so folding diacritics leaves it alone.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ł", with: "l")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func split(_ text: String) -> [String] {
        normalized(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Endings one word can have in different cases or numbers, once accents are gone:
    /// "Biedronka" and "Biedronce", "Lidl" and "Lidlu", "restaurant" and "restaurants".
    private static let endings: Set<String> = [
        "", "a", "e", "i", "o", "u", "y", "s", "ie", "ia", "iu", "ii", "io", "em", "om", "ow", "ej", "ach", "ami", "owi", "iem",
        "ka", "ke", "ki", "ko", "ce", "ek", "ku", "kiem", "ca", "cy", "ga", "gi", "dze", "ze", "zie", "dzie", "le", "la", "lu",
    ]

    /// Whether two normalized words are the same one apart from its ending. Short words must be equal.
    nonisolated static func isSame(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let common = lhs.commonPrefix(with: rhs)
        guard common.count >= 3, !lhs.contains(where: \.isNumber), !rhs.contains(where: \.isNumber) else { return false }
        return endings.contains(String(lhs.dropFirst(common.count))) && endings.contains(String(rhs.dropFirst(common.count)))
    }

    nonisolated static func all(of text: String, appearIn words: [String]) -> Bool {
        let wanted = split(text)
        return !wanted.isEmpty && wanted.allSatisfy { word in words.contains { isSame(word, $0) } }
    }
}
#endif
