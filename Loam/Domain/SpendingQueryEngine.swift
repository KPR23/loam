#if ASK_LOAM
import Foundation

struct SpendingPeriodTotal: Equatable, Sendable {
    var period: SpendingPeriod
    var total: Money
    /// Every expense found, whether or not it could be converted.
    var count: Int
    /// Expenses in another currency left out of `total` because their rate isn't loaded.
    var unconvertedCount: Int
}

/// One line of an answer: a category, a shop, a day, a month or a single expense.
struct SpendingRow: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var amountMinor: Int
    /// Set when the amount is in the expense's own currency, because its rate isn't loaded.
    var currencyCode: String?
    /// The category it is or belongs to, for its icon and color.
    var category: SpendCategory?
    /// The day of a single expense.
    var date: Date?
    var count = 1
    /// What the same category came to in the period compared with.
    var previousMinor: Int?

    var changeMinor: Int { amountMinor - (previousMinor ?? 0) }
}

struct SpendingAnswer: Equatable, Sendable {
    /// The question as answered: an average may cover fewer months than were asked about.
    var query: SpendingQuery
    var current: SpendingPeriodTotal
    var comparison: SpendingPeriodTotal?
    /// While either is still going on, `comparison` up to the same day, which is the fair one to compare with.
    var comparisonSoFar: SpendingPeriodTotal?
    /// `current` through today, set along with `comparisonSoFar` and for an average or a forecast: expenses can be
    /// entered for days to come.
    var currentSoFar: SpendingPeriodTotal?
    var rows: [SpendingRow] = []
    /// The average or the forecast, for the kinds that have one.
    var estimate: Money?
    /// The names a filter by words found, biggest first, so the person sees what was counted.
    var matchedNames: [String] = []
    /// Words of the question that are in no expense and were left out of it.
    var unknownWords: [String] = []
    /// Whether an expense in another currency is missing from the numbers, also from the months a forecast learns from.
    var isMissingRates = false

    /// Nothing to show: no expense matched in either period.
    var isEmpty: Bool {
        if query.kind == .lastTime { return rows.isEmpty }
        if case .average = query.kind, estimate == nil { return current.unconvertedCount == 0 }
        return current.count == 0 && (comparison?.count ?? 0) == 0 && (estimate?.amountMinor ?? 0) == 0
    }

    /// What was spent minus what it is compared with, in minor units, over the same days of both.
    var differenceMinor: Int? {
        (comparisonSoFar ?? comparison).map { (currentSoFar ?? current).total.amountMinor - $0.total.amountMinor }
    }

    /// The change to `current` in percent; nil when there was nothing to compare with.
    var differencePercent: Double? {
        guard let base = comparisonSoFar ?? comparison, base.total.amountMinor > 0, let difference = differenceMinor else { return nil }
        return Double(difference) / Double(base.total.amountMinor) * 100
    }
}

/// Answers a `SpendingQuery` from a member's own expenses. It counts what Home counts: the viewer's
/// accepted share, refunds left out, other currencies converted at the day's rate.
enum SpendingQueryEngine {
    private struct Entry {
        var expense: ExpenseRecord
        var amountMinor: Int
        /// The expense's own currency when its rate isn't loaded; such an entry is never added up.
        var ownCurrency: String?
    }

    /// The viewer's shares of some expenses, in one currency where there is a rate.
    private struct Ledger {
        private(set) var entries: [Entry] = []
        private var unconverted: [Entry] = []
        private let currency: String
        private let calendar: Calendar

        nonisolated init(_ expenses: [ExpenseRecord], userId: UUID, currency: String, rates: ExchangeRates, calendar: Calendar) {
            self.currency = currency
            self.calendar = calendar
            for expense in expenses {
                let share = expense.acceptedShareMinor(for: userId)
                guard share != 0 else { continue }
                if let mine = rates.convert(share, from: expense.currency, to: currency, on: expense.spentAt, calendar: calendar) {
                    entries.append(Entry(expense: expense, amountMinor: mine))
                } else {
                    unconverted.append(Entry(expense: expense, amountMinor: share, ownCurrency: expense.currency))
                }
            }
        }

        nonisolated func entries(in period: SpendingPeriod) -> [Entry] { Self.inside(period.dates(calendar: calendar), entries) }

        nonisolated func unconverted(in period: SpendingPeriod) -> [Entry] { Self.inside(period.dates(calendar: calendar), unconverted) }

        nonisolated func total(_ period: SpendingPeriod) -> SpendingPeriodTotal {
            let found = entries(in: period), withoutRate = unconverted(in: period).count
            return SpendingPeriodTotal(
                period: period,
                total: Money(amountMinor: SpendingQueryEngine.sum(found), currencyCode: currency),
                count: found.count + withoutRate,
                unconvertedCount: withoutRate
            )
        }

        private nonisolated static func inside(_ dates: Range<Date>, _ entries: [Entry]) -> [Entry] {
            entries.filter { dates.contains($0.expense.spentAt) }
        }
    }

    /// `expenses` may hold more than the query needs; only those spent inside each period count.
    nonisolated static func answer(
        _ query: SpendingQuery,
        expenses: [ExpenseRecord],
        userId: UUID,
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        now: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendingAnswer {
        let ledger = Ledger(
            expenses.filter { query.filter.matches($0, userId: userId) }, userId: userId, currency: currency, rates: rates, calendar: calendar
        )
        let firstSpent = expenses.filter { $0.acceptedShareMinor(for: userId) != 0 }.map(\.spentAt).min()
        var query = query
        query.period = countedPeriod(of: query, firstSpent: firstSpent, now: now, calendar: calendar)

        let elapsed = SpendingPeriod.days(from: query.period.firstDay, through: SpendingDay(now, calendar: calendar))
        // Whichever of the two is still going on, both are cut to the days it has had.
        let today = SpendingDay(now, calendar: calendar)
        let sameDays: (current: SpendingPeriod, earlier: SpendingPeriod)? = query.comparison.flatMap { comparison in
            if let part = comparison.upTo(today, of: query.period, calendar: calendar) { return (elapsed, part) }
            return query.period.upTo(today, of: comparison, calendar: calendar).map { ($0, .days(from: comparison.firstDay, through: today)) }
        }
        // Neither an average nor "spent so far" takes in what is entered for later.
        let isEstimate = if case .average = query.kind { true } else { query.kind == .forecast }
        let isInProgress = query.period.contains(now, calendar: calendar)
        var answer = SpendingAnswer(
            query: query,
            current: ledger.total(query.period),
            comparison: query.comparison.map { ledger.total($0) },
            comparisonSoFar: sameDays.flatMap { $0.earlier == query.comparison ? nil : ledger.total($0.earlier) },
            currentSoFar: sameDays.map { ledger.total($0.current) } ?? (isEstimate && isInProgress ? ledger.total(elapsed) : nil)
        )
        let counted = query.kind == .forecast ? query.months.map { month -> SpendingPeriod in
            guard case let .month(year, number) = month else { return query.period }
            return .month(year: year, month: number)
        } : [query.period] + (query.comparison.map { [$0] } ?? [])
        answer.isMissingRates = counted.contains { !ledger.unconverted(in: $0).isEmpty }
        let current = ledger.entries(in: query.period)
        // How many and when don't depend on an exchange rate, so neither may leave an expense out.
        let everything = current + ledger.unconverted(in: query.period)
        if !query.filter.names.isEmpty {
            answer.matchedNames = names(in: query.kind == .count || query.kind == .lastTime ? everything : current)
        }

        switch query.kind {
        case .total, .count, .balances: break
        case .summary:
            answer.rows = Array(ranking(of: current, by: .category, period: query.period, userId: userId, calendar: calendar).prefix(query.limit ?? 3))
        case let .ranking(grouping):
            let rows = ranking(of: current, by: grouping, period: query.period, userId: userId, calendar: calendar)
            // Weekdays and months are a whole, in their own order; the others are a top list.
            answer.rows = grouping == .month || grouping == .weekday ? rows : Array(rows.prefix(query.limit ?? max(5, query.filter.names.count, query.filter.categories.count)))
        case .largest:
            let largest = current.sorted { ($0.amountMinor, $0.expense.spentAt) > ($1.amountMinor, $1.expense.spentAt) }
            answer.rows = largest.prefix(query.limit ?? 5).map { row(for: $0, userId: userId) }
        case let .average(unit):
            answer.estimate = average(current, per: unit, period: query.period, currency: currency, now: now, calendar: calendar)
        case .changes:
            let earlier = (sameDays?.earlier ?? query.comparison).map { ledger.entries(in: $0) } ?? []
            answer.rows = Array(changes(from: earlier, to: sameDays.map { ledger.entries(in: $0.current) } ?? current, userId: userId).prefix(query.limit ?? 5))
        case .forecast:
            answer.estimate = Money(
                amountMinor: forecast(query.period, entries: ledger.entries, firstSpent: firstSpent, now: now, calendar: calendar),
                currencyCode: currency
            )
        case .lastTime:
            let tomorrow = SpendingDay(now, calendar: calendar).adding(1, calendar: calendar).date(in: calendar)
            let latest = everything.filter { $0.expense.spentAt < tomorrow }
                .max { ($0.expense.spentAt, $0.expense.createdAt) < ($1.expense.spentAt, $1.expense.createdAt) }
            answer.rows = latest.map { [row(for: $0, userId: userId)] } ?? []
        }
        return answer
    }

    // MARK: Parts of an answer

    private nonisolated static func sum(_ entries: [Entry]) -> Int { entries.reduce(0) { $0 + $1.amountMinor } }

    private nonisolated static func row(for entry: Entry, userId: UUID) -> SpendingRow {
        SpendingRow(
            id: entry.expense.id.uuidString,
            title: entry.expense.displayTitle,
            amountMinor: entry.amountMinor,
            currencyCode: entry.ownCurrency,
            category: entry.expense.spendCategory(for: userId),
            date: entry.expense.spentAt
        )
    }

    /// The shop, or what the expense is called when it has none.
    private nonisolated static func placeName(_ expense: ExpenseRecord) -> String {
        ExpenseName.trimmed(expense.merchant) ?? expense.displayTitle
    }

    private nonisolated static func names(in entries: [Entry]) -> [String] {
        Dictionary(grouping: entries) { placeName($0.expense) }
            .map { (name: $0.key, amount: sum($0.value.filter { $0.ownCurrency == nil })) }
            .sorted { ($0.amount, $1.name) > ($1.amount, $0.name) }
            .map(\.name)
    }

    /// Largest first, except weekdays and months, which keep their own order and include the empty ones.
    private nonisolated static func ranking(
        of entries: [Entry], by grouping: SpendingQuery.Grouping, period: SpendingPeriod, userId: UUID, calendar: Calendar
    ) -> [SpendingRow] {
        func rows<Key: Hashable>(_ key: (Entry) -> Key, id: (Key) -> String, make: (Key, [Entry]) -> (String, SpendCategory?)) -> [SpendingRow] {
            Dictionary(grouping: entries, by: key).map { key, group in
                let (title, category) = make(key, group)
                return SpendingRow(id: id(key), title: title, amountMinor: sum(group), category: category, count: group.count)
            }
            .sorted { ($0.amountMinor, $1.title) > ($1.amountMinor, $0.title) }
        }
        switch grouping {
        case .category:
            return rows({ $0.expense.spendCategory(for: userId) }, id: \.id) { category, _ in (category.displayName, category) }
        case .merchant:
            // "ORLEN 123" and "Orlen 456" are one place, named the way its newest expense is.
            return rows({ entry in
                let name = placeName(entry.expense)
                return MerchantCategoryMemory.key(for: name) ?? name
            }, id: { $0 }) { key, group in
                let newest = group.max { $0.expense.spentAt < $1.expense.spentAt }?.expense
                return (newest.map(placeName) ?? key, newest?.spendCategory(for: userId))
            }
        case .day:
            return rows({ calendar.startOfDay(for: $0.expense.spentAt) }, id: { String($0.timeIntervalSince1970) }) { day, _ in
                (SpendingPeriodTitle.day(SpendingDay(day, calendar: calendar), calendar: calendar), nil)
            }
        case .weekday:
            let groups = Dictionary(grouping: entries) { calendar.component(.weekday, from: $0.expense.spentAt) }
            return (0..<7).map { offset in
                let weekday = (calendar.firstWeekday - 1 + offset) % 7 + 1
                let group = groups[weekday] ?? []
                return SpendingRow(
                    id: String(weekday), title: SpendingPeriodTitle.weekday(weekday), amountMinor: sum(group), count: group.count
                )
            }
        case .month:
            let groups = Dictionary(grouping: entries) { entry in
                let day = SpendingDay(entry.expense.spentAt, calendar: calendar)
                return DatePeriod.month(year: day.year, month: day.month)
            }
            return period.months.map { month in
                guard case let .month(year, number) = month else { return SpendingRow(id: "", title: "", amountMinor: 0) }
                let group = groups[month] ?? []
                return SpendingRow(
                    id: "\(year)-\(number)",
                    title: SpendingPeriodTitle.string(for: .month(year: year, month: number), calendar: calendar),
                    amountMinor: sum(group),
                    date: SpendingDay(year: year, month: number, day: 1).date(in: calendar),
                    count: group.count
                )
            }
        }
    }

    /// Categories whose totals differ, the biggest difference first.
    private nonisolated static func changes(from earlier: [Entry], to current: [Entry], userId: UUID) -> [SpendingRow] {
        let before = Dictionary(grouping: earlier) { $0.expense.spendCategory(for: userId) }.mapValues(sum)
        let after = Dictionary(grouping: current) { $0.expense.spendCategory(for: userId) }.mapValues(sum)
        return Set(before.keys).union(after.keys)
            .map { category in
                SpendingRow(
                    id: category.id, title: category.displayName, amountMinor: after[category] ?? 0,
                    category: category, previousMinor: before[category] ?? 0
                )
            }
            .filter { $0.changeMinor != 0 }
            .sorted { (abs($0.changeMinor), $1.title) > (abs($1.changeMinor), $0.title) }
    }

    private nonisolated static func average(
        _ entries: [Entry], per unit: SpendingQuery.AverageUnit, period: SpendingPeriod, currency: String, now: Date, calendar: Calendar
    ) -> Money? {
        // Days that haven't come yet don't count, and neither does anything already entered for them.
        let today = SpendingDay(now, calendar: calendar)
        let last = min(period.lastDay(calendar: calendar), today)
        guard period.firstDay <= last else { return nil }
        let elapsed = SpendingPeriod.days(from: period.firstDay, through: last)
        let counted = entries.filter { elapsed.contains($0.expense.spentAt, calendar: calendar) }
        let days = Double(elapsed.dayCount(calendar: calendar))
        let parts: Double = switch unit {
        case .day: days
        case .week: days / 7
        case .month: Double(period.months.count)
        case .purchase: Double(counted.count)
        }
        guard parts > 0 else { return nil }
        return Money(amountMinor: Int((Double(sum(counted)) / parts).rounded()), currencyCode: currency)
    }

    /// What is spent already, plus what usually comes after this day of the month: rent paid on the 1st
    /// isn't expected again, as it would be if the month so far were simply stretched to its end.
    private nonisolated static func forecast(
        _ period: SpendingPeriod, entries: [Entry], firstSpent: Date?, now: Date, calendar: Calendar
    ) -> Int {
        let today = SpendingDay(now, calendar: calendar)
        let last = period.lastDay(calendar: calendar)
        let spent = sum(entries.filter { period.contains($0.expense.spentAt, calendar: calendar) })
        guard today < last else { return spent }
        var remainders: [Int] = []
        var month = period
        for _ in 0..<SpendingQuery.forecastHistoryMonths {
            month = month.previous(calendar: calendar)
            guard let firstSpent, month.contains(firstSpent, calendar: calendar) || firstSpent < month.dates(calendar: calendar).lowerBound else { break }
            remainders.append(sum(entries.filter {
                month.contains($0.expense.spentAt, calendar: calendar) && SpendingDay($0.expense.spentAt, calendar: calendar).day > today.day
            }))
        }
        // Something already entered for a later day of this month is part of what is expected then.
        let upcoming = sum(entries.filter {
            period.contains($0.expense.spentAt, calendar: calendar) && SpendingDay($0.expense.spentAt, calendar: calendar) > today
        })
        // With no earlier month to learn from, the rest of this one goes on at the same pace.
        let usual = remainders.isEmpty
            ? Int((Double(spent - upcoming) / Double(today.day) * Double(last.day - today.day)).rounded())
            : Int((Double(remainders.reduce(0, +)) / Double(remainders.count)).rounded())
        return spent - upcoming + max(usual, upcoming)
    }

    // MARK: Periods

    /// The part of the period asked about that counts: months before the first expense would only
    /// drag an average or a chart down to zero.
    private nonisolated static func countedPeriod(
        of query: SpendingQuery, firstSpent: Date?, now: Date, calendar: Calendar
    ) -> SpendingPeriod {
        let started = startingWhenSpendingDid(query.period, firstSpent: firstSpent, calendar: calendar)
        return switch query.kind {
        case .average(.month): completeMonths(of: started, now: now, calendar: calendar)
        case .average(.day), .average(.week): started
        case .ranking(.month): withoutMonthsToCome(started, now: now, calendar: calendar)
        default: query.period
        }
    }

    /// `period` without the months before the first expense; one inside a single month stays as it is.
    private nonisolated static func startingWhenSpendingDid(
        _ period: SpendingPeriod, firstSpent: Date?, calendar: Calendar
    ) -> SpendingPeriod {
        guard let firstSpent, period.months.count > 1, period.contains(firstSpent, calendar: calendar) else { return period }
        let first = SpendingDay(firstSpent, calendar: calendar)
        let monthStart = SpendingDay(year: first.year, month: first.month, day: 1)
        guard monthStart > period.firstDay else { return period }
        return .spanning(monthStart, period.lastDay(calendar: calendar), calendar: calendar)
    }

    /// This year as January to the month in progress.
    private nonisolated static func withoutMonthsToCome(_ period: SpendingPeriod, now: Date, calendar: Calendar) -> SpendingPeriod {
        let thisMonth = SpendingPeriod.lastMonths(1, now: now, calendar: calendar).lastDay(calendar: calendar)
        guard period.contains(now, calendar: calendar), period.lastDay(calendar: calendar) > thisMonth else { return period }
        return .spanning(period.firstDay, thisMonth, calendar: calendar)
    }

    /// `period` without the month in progress, unless that is all there is.
    private nonisolated static func completeMonths(of period: SpendingPeriod, now: Date, calendar: Calendar) -> SpendingPeriod {
        let today = SpendingDay(now, calendar: calendar)
        let lastComplete = SpendingDay(year: today.year, month: today.month, day: 1).adding(-1, calendar: calendar)
        guard period.lastDay(calendar: calendar) > lastComplete, period.firstDay < lastComplete else { return period }
        return .spanning(period.firstDay, lastComplete, calendar: calendar)
    }

    // MARK: Loading

    /// The months whose exchange rates the answer needs: those with something paid in another currency.
    nonisolated static func monthsNeedingRates(
        _ expenses: [ExpenseRecord], currency: String = AppPreferences.defaultCurrencyCode
    ) -> Set<DatePeriod> {
        Set(expenses.filter { $0.currency.uppercased() != currency.uppercased() }.map { DatePeriod(from: $0.spentAt) })
    }

    /// Fetches all the months at once: a year against a year is 24 requests, too slow one after another.
    static func load(
        _ months: [DatePeriod],
        fetch: @escaping @Sendable (DatePeriod) async throws -> [ExpenseRecord]
    ) async throws -> [ExpenseRecord] {
        try await withThrowingTaskGroup(of: [ExpenseRecord].self) { group in
            for month in months {
                group.addTask { try await fetch(month) }
            }
            // The same expense must never count twice: an edit can move it to another month between two fetches,
            // so the newest copy of each wins.
            var newest: [UUID: ExpenseRecord] = [:]
            for try await expenses in group {
                for expense in expenses {
                    if let known = newest[expense.id], known.updatedAt >= expense.updatedAt { continue }
                    newest[expense.id] = expense
                }
            }
            return Array(newest.values)
        }
    }
}

/// How a period is named in an answer: "December 2025", "2025" or "1 – 7 Dec 2026".
enum SpendingPeriodTitle {
    /// The app's calendar with the week starting on the day this iPhone's region starts it.
    nonisolated static var calendar: Calendar {
        var calendar = AppPreferences.calendar
        calendar.firstWeekday = Locale.current.calendar.firstWeekday
        return calendar
    }

    nonisolated static func string(for period: SpendingPeriod, calendar: Calendar = AppPreferences.calendar) -> String {
        switch period {
        case .month: return formatted(period.firstDay, template: "MMMMyyyy", calendar: calendar)
        case let .year(year): return String(year)
        case let .days(first, last):
            guard first != last else { return day(first, calendar: calendar) }
            let formatter = DateIntervalFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = .current
            formatter.dateTemplate = period.isWholeMonths(calendar: calendar) ? "MMMyyyy" : "dMMMyyyy"
            return formatter.string(from: first.date(in: calendar), to: last.date(in: calendar))
        }
    }

    nonisolated static func day(_ day: SpendingDay, calendar: Calendar) -> String {
        formatted(day, template: "EEEdMMMyyyy", calendar: calendar)
    }

    /// 1 is Sunday, as in `Calendar`.
    nonisolated static func weekday(_ number: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        return capitalized(formatter.standaloneWeekdaySymbols[number - 1])
    }

    private nonisolated static func formatted(_ day: SpendingDay, template: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return capitalized(formatter.string(from: day.date(in: calendar)))
    }

    /// Polish writes months and weekdays in lowercase; here they start a title.
    private nonisolated static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased(with: .current) + text.dropFirst()
    }
}
#endif
