#if ASK_LOAM
import Foundation

/// A question offered to tap. It carries its query, so it never depends on its own wording being understood.
struct SpendingSuggestion: Equatable, Identifiable, Sendable {
    var title: String
    var query: SpendingQuery

    var id: String { title }

    /// What a new conversation starts with.
    static func starters(now: Date = Date(), calendar: Calendar = SpendingPeriodTitle.calendar) -> [SpendingSuggestion] {
        let month = SpendingPeriod.lastMonths(1, now: now, calendar: calendar)
        let halfYear = SpendingPeriod.lastMonths(6, now: now, calendar: calendar)
        return [
            SpendingSuggestion(title: String(localized: "Summarize this month"), query: SpendingQuery(period: month, kind: .summary)),
            SpendingSuggestion(
                title: String(localized: "What changed since last month?"),
                query: SpendingQuery(period: month, comparison: month.previous(calendar: calendar), kind: .changes)
            ),
            SpendingSuggestion(title: String(localized: "What will this month come to?"), query: SpendingQuery(period: month, kind: .forecast)),
            SpendingSuggestion(title: String(localized: "How did the last months go?"), query: SpendingQuery(period: halfYear, kind: .ranking(.month))),
            SpendingSuggestion(title: String(localized: "Who owes whom?"), query: SpendingQuery(period: month, kind: .balances)),
        ]
    }

    /// What to offer when no expense matched: the same question without the names nothing was found for.
    static func widening(_ query: SpendingQuery) -> [SpendingSuggestion] {
        guard !query.filter.names.isEmpty, query.kind != .lastTime, query.kind != .balances else { return [] }
        var all = query
        all.filter = SpendingFilter()
        return [SpendingSuggestion(title: String(localized: "All expenses"), query: all)]
    }

    /// Up to three questions that go on from an answer, about the same period and the same expenses.
    static func following(
        _ query: SpendingQuery, now: Date = Date(), calendar: Calendar = SpendingPeriodTitle.calendar
    ) -> [SpendingSuggestion] {
        guard query.kind != .balances else { return [] }
        let isNarrowed = !query.filter.categories.isEmpty || !query.filter.names.isEmpty
        func make(_ title: String, _ kind: SpendingQuery.Kind, comparison: SpendingPeriod? = nil, period: SpendingPeriod? = nil) -> SpendingSuggestion {
            SpendingSuggestion(title: title, query: SpendingQuery(
                period: period ?? query.period, comparison: comparison, filter: query.filter, kind: kind,
                wholePeriod: period == nil ? query.wholePeriod : nil
            ))
        }
        let previous = query.previousPeriod(now: now, calendar: calendar)
        let halfYear = SpendingPeriod.lastMonths(6, now: now, calendar: calendar)
        let isOneMonth = query.period.months.count == 1
        var offers: [SpendingSuggestion] = []
        // One category broken down into categories would be a single line.
        if !isNarrowed { offers.append(make(String(localized: "By category"), .ranking(.category))) }
        // "At Biedronka" already says where.
        if query.filter.names.count != 1 { offers.append(make(String(localized: "Where?"), .ranking(.merchant))) }
        offers.append(make(String(localized: "Biggest expenses"), .largest))
        offers.append(make(
            String(localized: "Compared with \(SpendingPeriodTitle.string(for: previous, calendar: calendar))"),
            isNarrowed ? .total : .changes, comparison: previous
        ))
        offers.append(make(String(localized: "Month by month"), .ranking(.month), period: isOneMonth ? halfYear : nil))
        offers.append(make(String(localized: "Average per day"), .average(.day)))
        return Array(offers.filter { offer in
            // Neither what was just answered nor a comparison right after one.
            offer.query.kind != query.kind && !(offer.query.comparison != nil && query.comparison != nil) && !offer.query.isTooLong
        }.prefix(3))
    }
}
#endif
