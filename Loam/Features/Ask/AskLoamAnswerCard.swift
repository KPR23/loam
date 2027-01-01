#if ASK_LOAM
import SwiftUI

struct AskLoamAnswerCard: View {
    let answer: SpendingAnswer

    private var query: SpendingQuery { answer.query }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(scope).font(.subheadline).foregroundStyle(.secondary)
            if !answer.unknownWords.isEmpty {
                Text("I didn't recognize “\(answer.unknownWords.joined(separator: ", "))”, so I answered without it.").font(.subheadline)
            }
            if answer.isEmpty {
                emptyText.font(.headline)
            } else {
                headline
                details
                footnotes
            }
        }
        .askLoamCard()
    }

    /// "December 2026 · Groceries"
    private var scope: String {
        var parts = [title(query.period)]
        let filter = query.filter
        if !filter.categories.isEmpty { parts.append(filter.categories.map(\.displayName).formatted(.list(type: .and))) }
        if !filter.names.isEmpty { parts.append(filter.names.map { "“\($0)”" }.formatted(.list(type: .or))) }
        let excluded = filter.excludedCategories.map(\.displayName) + filter.excludedNames.map { "“\($0)”" }
        if !excluded.isEmpty { parts.append(String(localized: "Without \(excluded.formatted(.list(type: .and)))")) }
        return parts.joined(separator: " · ")
    }

    private var emptyText: Text {
        let names = query.filter.names
        return names.isEmpty ? Text("No expenses found.") : Text("No expenses match “\(names.joined(separator: ", "))”.")
    }

    // MARK: The number

    @ViewBuilder
    private var headline: some View {
        switch query.kind {
        case .average:
            if let estimate = answer.estimate { figure(estimate, caption: averageCaption) }
        case .forecast:
            if let estimate = answer.estimate {
                figure(estimate, caption: String(localized: "Likely total, from what is spent so far and what usually comes later in the month"))
            }
        case .count:
            VStack(alignment: .leading, spacing: 2) {
                Text("\(answer.current.count) expenses").font(.title2.weight(.semibold))
                Text("\(money(answer.current.total)) in total").font(.subheadline).foregroundStyle(.secondary)
            }
        case .lastTime:
            if let row = answer.rows.first, let date = row.date {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SpendingPeriodTitle.day(SpendingDay(date), calendar: AppPreferences.calendar)).font(.title2.weight(.semibold))
                    Text(ago(date)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        case .largest:
            // Without the caption it would pass for the biggest one.
            figure(answer.current.total, caption: String(localized: "in total"))
        case .total, .summary, .changes, .ranking, .balances:
            figure(answer.current.total, caption: nil)
        }
    }

    private func figure(_ amount: Money, caption: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(money(amount)).font(.title.weight(.semibold)).monospacedDigit()
            if let caption { Text(caption).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private var averageCaption: String {
        guard case let .average(unit) = query.kind else { return "" }
        switch unit {
        case .day: return String(localized: "a day on average")
        case .week: return String(localized: "a week on average")
        case .month: return String(localized: "a month on average")
        case .purchase: return String(localized: "per expense on average")
        }
    }

    private func ago(_ date: Date) -> String {
        let calendar = AppPreferences.calendar
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.calendar = calendar
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        return formatter.localizedString(from: DateComponents(day: days))
    }

    // MARK: What it is made of

    @ViewBuilder
    private var details: some View {
        if let comparison = answer.comparison {
            AskLoamComparison(answer: answer, comparison: comparison)
        }
        switch query.kind {
        case .total, .count, .balances: EmptyView()
        case .average, .forecast:
            line(query.kind == .forecast ? String(localized: "Spent so far") : String(localized: "Total"), money((answer.currentSoFar ?? answer.current).total))
        case .ranking(.month), .ranking(.weekday):
            AskLoamColumns(rows: answer.rows, currency: currency)
        case .ranking, .summary:
            bars
        case .changes:
            ForEach(answer.rows) { row in
                AskLoamRow(row: row, amount: signed(row.changeMinor), detail: nil)
            }
        case .largest, .lastTime:
            ForEach(answer.rows) { row in
                AskLoamRow(row: row, amount: money(row), detail: query.kind == .largest ? row.date.map(shortDay) : nil)
            }
        }
    }

    private var bars: some View {
        ForEach(answer.rows) { row in
            VStack(alignment: .leading, spacing: 6) {
                AskLoamRow(row: row, amount: money(row.amountMinor), detail: share(row))
                AskLoamBar(fraction: fraction(row), color: row.category?.color ?? .secondary)
            }
        }
    }

    private func fraction(_ row: SpendingRow) -> Double {
        let total = answer.current.total.amountMinor
        return total > 0 ? Double(row.amountMinor) / Double(total) : 0
    }

    private func share(_ row: SpendingRow) -> String {
        fraction(row).formatted(.percent.precision(.fractionLength(0)))
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    // MARK: What to know about it

    @ViewBuilder
    private var footnotes: some View {
        let names = answer.matchedNames
        if !names.isEmpty {
            footnote(names.count > 3
                ? Text("Counted: \(names.prefix(3).joined(separator: ", ")) and \(names.count - 3) more")
                : Text("Counted: \(names.joined(separator: ", "))"))
        }
        // The last expense shows its own currency when it has to, so nothing is missing from that answer.
        if query.kind != .lastTime, answer.isMissingRates {
            footnote(query.kind == .count
                ? Text("The total leaves out some expenses in other currencies until exchange rates load.")
                : Text("Some expenses in other currencies are left out until exchange rates load."))
        }
    }

    private func footnote(_ text: Text) -> some View {
        text.font(.footnote).foregroundStyle(.secondary)
    }

    // MARK: Formatting

    private var currency: String { answer.current.total.currencyCode }
    private func title(_ period: SpendingPeriod) -> String { SpendingPeriodTitle.string(for: period) }
    private func money(_ money: Money) -> String { MoneyFormatter.string(from: money) }
    private func money(_ minor: Int) -> String { money(Money(amountMinor: minor, currencyCode: currency)) }
    private func money(_ row: SpendingRow) -> String {
        money(Money(amountMinor: row.amountMinor, currencyCode: row.currencyCode ?? currency))
    }
    private func signed(_ minor: Int) -> String { (minor > 0 ? "+" : "") + money(minor) }

    private func shortDay(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: AppPreferences.timeZone).day().month(.abbreviated))
    }
}

/// The other period and how far apart the two are.
private struct AskLoamComparison: View {
    let answer: SpendingAnswer
    let comparison: SpendingPeriodTotal

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let difference = differenceLine {
                Text(difference).font(.subheadline.weight(.medium))
            }
            // They differ when an expense is entered for a later day, or when only the other period is still going on.
            if let soFar = answer.currentSoFar, soFar.total != answer.current.total { line(soFar) }
            if let soFar = answer.comparisonSoFar { line(soFar) }
            line(comparison)
        }
    }

    private func line(_ total: SpendingPeriodTotal) -> some View {
        HStack {
            Text(SpendingPeriodTitle.string(for: total.period))
            Spacer()
            Text(MoneyFormatter.string(from: total.total)).monospacedDigit()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var differenceLine: String? {
        guard let difference = answer.differenceMinor else { return nil }
        let title = SpendingPeriodTitle.string(for: (answer.comparisonSoFar ?? comparison).period)
        let amount = MoneyFormatter.string(from: Money(amountMinor: abs(difference), currencyCode: comparison.total.currencyCode))
        if difference == 0 { return String(localized: "Same as \(title)") }
        let percent = answer.differencePercent.map { (abs($0) / 100).formatted(.percent.precision(.fractionLength(0...1))) }
        switch (difference > 0, percent) {
        case let (true, percent?): return String(localized: "Up \(amount) (\(percent)) from \(title)")
        case (true, nil): return String(localized: "Up \(amount) from \(title)")
        case let (false, percent?): return String(localized: "Down \(amount) (\(percent)) from \(title)")
        case (false, nil): return String(localized: "Down \(amount) from \(title)")
        }
    }
}

private struct AskLoamRow: View {
    let row: SpendingRow
    let amount: String
    let detail: String?

    var body: some View {
        HStack(spacing: 10) {
            if let category = row.category {
                Image(systemName: category.systemImage)
                    .foregroundStyle(category.color)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            Text(row.title).lineLimit(2)
            Spacer(minLength: 8)
            if let detail { Text(detail).foregroundStyle(.secondary).monospacedDigit() }
            Text(amount).fontWeight(.medium).monospacedDigit().layoutPriority(1)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

private struct AskLoamBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(HomeTheme.tileEmpty)
                Capsule().fill(color).frame(width: max(6, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Months or weekdays side by side. The tallest is named above the chart; tapping another names that one.
private struct AskLoamColumns: View {
    let rows: [SpendingRow]
    let currency: String
    @State private var selectedID: String?

    private static let height: CGFloat = 96
    /// More columns than this leave no room for a label under each.
    private static let mostLabels = 12
    /// Two or three months would otherwise be blocks, not columns.
    private static let widest: CGFloat = 44

    private var selected: SpendingRow? {
        rows.first { $0.id == selectedID } ?? rows.max { $0.amountMinor < $1.amountMinor }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selected {
                HStack {
                    Text(selected.title)
                    Spacer()
                    Text(money(selected)).fontWeight(.medium).monospacedDigit()
                }
                .font(.subheadline)
                .accessibilityHidden(true)
            }
            HStack(alignment: .bottom, spacing: rows.count > Self.mostLabels ? 2 : 6) {
                ForEach(rows) { row in
                    Button {
                        selectedID = row.id
                    } label: {
                        column(row)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.title)
                    .accessibilityValue(money(row))
                    .accessibilityAddTraits(row.id == selected?.id ? .isSelected : [])
                }
            }
        }
    }

    private func column(_ row: SpendingRow) -> some View {
        let tallest = max(1, rows.map(\.amountMinor).max() ?? 1)
        return VStack(spacing: 6) {
            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                .fill(row.id == selected?.id ? AnyShapeStyle(HomeTheme.text) : AnyShapeStyle(HomeTheme.tileEmpty))
                .frame(height: max(3, Self.height * CGFloat(max(0, row.amountMinor)) / CGFloat(tallest)))
                .frame(height: Self.height, alignment: .bottom)
                .frame(maxWidth: Self.widest)
            if rows.count <= Self.mostLabels {
                Text(label(row))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func label(_ row: SpendingRow) -> String {
        guard let date = row.date else { return String(row.title.prefix(3)) }
        let style = Date.FormatStyle(timeZone: AppPreferences.timeZone)
        return date.formatted(rows.count > 7 ? style.month(.narrow) : style.month(.abbreviated))
    }

    private func money(_ row: SpendingRow) -> String {
        MoneyFormatter.string(from: Money(amountMinor: row.amountMinor, currencyCode: currency))
    }
}

/// Who owes whom, one line per person and currency.
struct AskLoamBalancesCard: View {
    let balances: [PersonBalance]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(balances) { balance in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(balance.displayName).lineLimit(2)
                        Text(balance.direction).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(MoneyFormatter.string(from: balance.money)).font(.headline).monospacedDigit().layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .askLoamCard()
    }
}

private extension View {
    func askLoamCard() -> some View {
        padding()
            // Like amounts everywhere else in the app.
            .fontDesign(.rounded)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: HomeTheme.cardShape)
    }
}
#endif
