#if ASK_LOAM
import Foundation

/// A stretch of time a spending question is about: a whole month or a whole year.
enum SpendingPeriod: Hashable, Sendable {
    case month(year: Int, month: Int)
    case year(Int)

    /// Whether `date` falls inside it, by the days of `calendar`.
    func contains(_ date: Date, calendar: Calendar = AppPreferences.calendar) -> Bool {
        months.contains { month in
            guard case let .month(year, number) = month,
                  let start = calendar.date(from: DateComponents(year: year, month: number, day: 1)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start)
            else { return false }
            return date >= start && date < end
        }
    }

    /// The calendar months it covers, oldest first.
    var months: [DatePeriod] {
        switch self {
        case let .month(year, month): [.month(year: year, month: month)]
        case let .year(year): (1...12).map { .month(year: year, month: $0) }
        }
    }
}

/// A question about spending, already reduced to what Swift can answer. Whatever turns words into
/// this (a parser, the on-device model) never does arithmetic: the numbers come from `SpendingQueryEngine`.
struct SpendingQuery: Equatable, Sendable {
    var period: SpendingPeriod
    /// A second period to compare with ("December 2025 vs December 2024").
    var comparison: SpendingPeriod?
    /// A category the question is limited to, matched by name when answering.
    var categoryName: String?
}

extension SpendingQuery {
    /// Every month the question needs, each once.
    var months: [DatePeriod] {
        var months: [DatePeriod] = []
        for period in [period] + (comparison.map { [$0] } ?? []) {
            for month in period.months where !months.contains(month) { months.append(month) }
        }
        return months
    }
}

/// What one period came to.
struct SpendingPeriodTotal: Equatable, Sendable {
    var period: SpendingPeriod
    var total: Money
    /// Expenses in another currency left out because their rate isn't loaded.
    var unconvertedCount: Int
}

struct SpendingAnswer: Equatable, Sendable {
    var current: SpendingPeriodTotal
    var comparison: SpendingPeriodTotal?
    /// The category the totals are limited to, nil for everything.
    var categoryName: String?

    /// `current` minus `comparison`, in minor units.
    var differenceMinor: Int? {
        comparison.map { current.total.amountMinor - $0.total.amountMinor }
    }

    /// The change from `comparison` to `current` in percent; nil when there was nothing to compare with.
    var differencePercent: Double? {
        guard let comparison, comparison.total.amountMinor > 0, let difference = differenceMinor else { return nil }
        return Double(difference) / Double(comparison.total.amountMinor) * 100
    }
}

enum SpendingQueryError: Error, Equatable {
    case unknownCategory(String)
    /// Two categories fold to the same name, such as "Cafe" and "Café".
    case ambiguousCategory(String)
}

/// Totals a member's own spending for a `SpendingQuery`. It counts what Home counts: the viewer's
/// accepted share, refunds left out, other currencies converted at the day's rate.
enum SpendingQueryEngine {
    /// `expenses` may hold more than the query needs; only those spent inside each period count.
    nonisolated static func answer(
        _ query: SpendingQuery,
        expenses: [ExpenseRecord],
        userId: UUID,
        categories: [SpendCategory],
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        calendar: Calendar = AppPreferences.calendar
    ) throws -> SpendingAnswer {
        var category: SpendCategory?
        if let name = query.categoryName {
            let matches = SpendingCategoryMatcher.matches(name, in: categories)
            guard let match = matches.first else { throw SpendingQueryError.unknownCategory(name) }
            guard matches.count == 1 else { throw SpendingQueryError.ambiguousCategory(name) }
            category = match
        }
        func total(_ period: SpendingPeriod) -> SpendingPeriodTotal {
            let inside = expenses.filter { period.contains($0.spentAt, calendar: calendar) }
            let summary = ExpenseStore.makeSummary(
                expenses: inside, userId: userId, currency: currency, rates: rates, calendar: calendar
            )
            let amount: Int
            if let category {
                amount = summary.categoryBreakdown.first { $0.category == category }?.amountMinor ?? 0
            } else {
                amount = summary.totalMine.amountMinor
            }
            return SpendingPeriodTotal(
                period: period,
                total: Money(amountMinor: amount, currencyCode: currency),
                unconvertedCount: summary.unconvertedCount
            )
        }
        return SpendingAnswer(
            current: total(query.period),
            comparison: query.comparison.map(total),
            categoryName: category?.displayName
        )
    }

    /// Loads the months a query needs, then answers it.
    static func run(
        _ query: SpendingQuery,
        userId: UUID,
        repository: ExpenseRepository,
        categories: [SpendCategory],
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty
    ) async throws -> SpendingAnswer {
        let expenses = try await load(query.months) { month in
            try await repository.fetchExpenses(for: userId, in: month)
        }
        return try answer(
            query, expenses: expenses, userId: userId, categories: categories, currency: currency, rates: rates
        )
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

/// Finds the category a person named, ignoring case and diacritics ("zakupy spozywcze" finds "Zakupy spożywcze").
enum SpendingCategoryMatcher {
    /// The categories the name refers to: the one spelled exactly like it, else every one that matches once
    /// case and diacritics are ignored. More than one means the name is ambiguous.
    nonisolated static func matches(_ name: String, in categories: [SpendCategory]) -> [SpendCategory] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = categories.filter { $0.displayName == trimmed }
        if !exact.isEmpty { return exact }
        let wanted = normalized(trimmed)
        guard !wanted.isEmpty else { return [] }
        return categories.filter { normalized($0.displayName) == wanted }
    }

    nonisolated static func normalized(_ text: String) -> String {
        // "ł" has no decomposition, so folding diacritics leaves it alone.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ł", with: "l")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
