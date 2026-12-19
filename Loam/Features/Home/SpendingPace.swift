import SwiftUI

struct ComparisonLabel: View {
    let comparison: SpendComparison
    let period: DatePeriod

    private var message: String {
        guard let window = period.comparisonWindow() else { return "" }
        let style = Date.FormatStyle(timeZone: AppPreferences.timeZone).month(.abbreviated)
        let month = window.previous.lowerBound.formatted(style)
        let reference = "\(month) 1–\(comparison.previousDaily.count)"
        let amount = MonthlySpendHero.amountText(for: comparison)
        switch comparison.direction {
        case .up: return String(localized: "\(amount) more than \(reference)")
        case .down: return String(localized: "\(amount) less than \(reference)")
        case .same: return String(localized: "Same as \(reference)")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: MonthlySpendHero.symbol(for: comparison.direction))
                .foregroundStyle(HomeTheme.accent).accessibilityHidden(true)
            Text(message).foregroundStyle(.secondary)
        }
        .font(.subheadline.weight(.medium))
    }
}

struct SpendingPace: View {
    let groups: [SpendingGroup]
    let summary: MonthSpendSummary
    let period: DatePeriod
    let comparison: SpendComparison?
    let compact: Bool
    @Binding var filter: SpendingFilter?

    private var days: Int {
        let calendar = AppPreferences.calendar
        let elapsed = period.comparisonWindow()?.current.upperBound ?? period.dateRange.endExclusive
        let span = calendar.dateComponents([.day], from: period.anchorDate, to: elapsed).day ?? 1
        return max(1, span, summary.entries.map(\.day).max() ?? 1)
    }

    private func selection(_ day: Int) -> SpendingFilter {
        let date = AppPreferences.calendar.date(byAdding: .day, value: day - 1, to: period.anchorDate) ?? period.anchorDate
        let title = date.formatted(Date.FormatStyle(timeZone: AppPreferences.timeZone).day().month(.abbreviated))
        return SpendingFilter(title, summary.entries.filter { $0.day == day && $0.mine > 0 })
    }

    private func select(_ day: Int) {
        let choice = selection(day)
        filter = choice == filter ? nil : choice
    }

    private func money(_ value: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: value, currencyCode: summary.totalMine.currencyCode))
    }

    var body: some View {
        let count = days
        let previous = comparison?.previousDaily ?? []
        let extent = max(count, previous.count)
        VStack(spacing: 12) {
            if !compact {
                Canvas { context, size in
                    let maximum = max(1, summary.totalMine.amountMinor, previous.reduce(0, +))
                    func point(_ day: Int, _ value: Int) -> CGPoint {
                        CGPoint(x: size.width * CGFloat(day) / CGFloat(extent),
                                y: size.height * (1 - CGFloat(value) / CGFloat(maximum)))
                    }
                    var bottom = Array(repeating: 0, count: count + 1)
                    for group in groups {
                        var daily = Array(repeating: 0, count: count + 1)
                        for entry in group.entries { daily[entry.day] += entry.mine }
                        var band = Path()
                        band.move(to: point(count, bottom[count]))
                        for day in bottom.indices.reversed() { band.addLine(to: point(day, bottom[day])) }
                        var running = 0
                        for day in bottom.indices {
                            running += daily[day]
                            bottom[day] += running
                            band.addLine(to: point(day, bottom[day]))
                        }
                        band.closeSubpath()
                        context.fill(band, with: .color(group.color))
                    }
                    var line = Path()
                    line.move(to: point(0, 0))
                    var total = 0
                    for (index, amount) in previous.enumerated() {
                        total += amount
                        line.addLine(to: point(index + 1, total))
                    }
                    context.stroke(line, with: .color(.primary), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                }
                .frame(height: 130)
                .contentShape(Rectangle())
                .overlay {
                    GeometryReader { proxy in
                        Color.clear.contentShape(Rectangle()).onTapGesture { location in
                            let day = Int(ceil(location.x / max(1, proxy.size.width) * CGFloat(extent)))
                            if day <= count { select(max(1, day)) }
                        }
                    }
                }
                .accessibilityHidden(true)
                HStack {
                    Text(selection(1).title)
                    Spacer()
                    if !previous.isEmpty {
                        Text("– – Previous month")
                    }
                    Spacer()
                    Text(selection(count).title)
                }
                .foregroundStyle(.secondary).font(.caption)
            }
            Menu {
                ForEach(1...count, id: \.self) { day in
                    let choice = selection(day)
                    Button("\(choice.title) · \(money(choice.amount))") { select(day) }
                }
            } label: {
                Label("Choose a day", systemImage: "calendar")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.borderless)
            if !compact {
                HStack(spacing: 6) {
                    ForEach(groups.indices, id: \.self) { index in
                        let group = groups[index]
                        FlowAmount(title: group.title, colors: [group.color], amount: money(group.amount))
                            .font(.caption).lineLimit(1)
                    }
                }
            }
        }
    }
}

struct SpendingStatistics: View {
    @EnvironmentObject private var store: ExpenseStore

    var body: some View {
        NavigationStack {
            List {
                if let comparison = store.spendComparison, let window = store.period.comparisonWindow(),
                   comparison.current.currencyCode == store.summary.totalMine.currencyCode {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(store.period.displayTitle).foregroundStyle(.secondary)
                            Text(MoneyFormatter.string(from: comparison.current))
                                .font(.system(.largeTitle, design: .rounded).bold())
                            ComparisonLabel(comparison: comparison, period: store.period)
                            HStack {
                                Text(window.previousPeriod.headerTitle())
                                Spacer()
                                Text(MoneyFormatter.string(from: comparison.previous))
                            }
                        }
                    }.listRowBackground(Color.clear)
                    Section {
                        ForEach(changedDays(comparison), id: \.self) { day in
                            let now = comparison.currentDaily.indices.contains(day) ? comparison.currentDaily[day] : 0
                            let prior = comparison.previousDaily.indices.contains(day) ? comparison.previousDaily[day] : 0
                            LabeledContent("Day \(day + 1)") {
                                let change = Money(amountMinor: now - prior, currencyCode: comparison.current.currencyCode)
                                Text((now > prior ? "+" : "") + MoneyFormatter.string(from: change))
                                    .monospacedDigit().foregroundStyle(.primary)
                            }
                        }
                    } header: {
                        Text("Biggest daily changes")
                    } footer: {
                        Text("Compared with the same day last month. Extra days count against zero.")
                    }
                } else {
                    ContentUnavailableView("No comparison yet", systemImage: "chart.bar",
                        description: Text("Choose a month on Home with spending in the previous month."))
                        .listRowBackground(Color.clear)
                }
            }
            .fontDesign(.rounded)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Statistics")
            .toolbar { MainTools() }
        }
    }

    private func changedDays(_ comparison: SpendComparison) -> [Int] {
        let current = comparison.currentDaily
        let previous = comparison.previousDaily
        func difference(_ day: Int) -> Int {
            abs((current.indices.contains(day) ? current[day] : 0) - (previous.indices.contains(day) ? previous[day] : 0))
        }
        return (0..<max(current.count, previous.count)).filter { difference($0) > 0 }
            .sorted { difference($0) > difference($1) }
    }
}
