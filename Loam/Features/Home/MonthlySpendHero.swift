import SwiftUI

struct MonthlySpendHero: View {
    var amount: Money
    var categoryBreakdown: [CategorySpendSlice] = []
    /// This month so far against the same days of last month, shown under the total.
    var comparison: SpendComparison?
    /// Bump when Expenses becomes visible again; only used to recover a stuck arc.
    var reloadToken: Int = 0
    var collapseProgress: CGFloat = 0
    /// Flips with the top bar (see `HomeTopBarCollapse`), so the amount leaves the arc as it lands in the bar.
    var isAmountHidden = false
    var layout: BudgetArcLayout = .dots
    @Binding var displayedReveal: Double

    @State private var amountSize: CGFloat = 46

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var easedCollapse: CGFloat {
        let t = min(max(collapseProgress, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private var hasCategoryMix: Bool {
        !categoryBreakdown.isEmpty
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                let anchor = layout.labelAnchor(in: geometry.size)
                let maxLabelWidth = layout.labelMaxWidth(in: geometry.size)
                let collapseYOffset = easedCollapse * 8
                let amountOut: CGFloat = isAmountHidden ? 1 : 0

                ZStack {
                    BudgetArcMosaic(
                        layout: layout,
                        categoryBreakdown: categoryBreakdown,
                        reveal: displayedReveal,
                        tileShape: .circle,
                        collapse: reduceMotion ? 0 : easedCollapse
                    )
                    .opacity(reduceMotion ? 1 - easedCollapse : 1)

                    // One stack whose size follows the hidden probes, so a new amount rolls its digits
                    // like typing does instead of `ViewThatFits` swapping in a different view.
                    // The comparison rides under the currency, as a change next to the total.
                    VStack(spacing: 12) {
                        amountStack(amount: amount, size: amountSize, maxWidth: maxLabelWidth, shrinksToFit: true)
                        if let comparison = shownComparison {
                            comparisonBadge(comparison)
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: shownComparison)
                    .frame(width: maxLabelWidth)
                    .background { amountSizeProbe(maxWidth: maxLabelWidth) }
                    .position(
                        x: anchor.x,
                        y: anchor.y + collapseYOffset
                    )
                    .opacity(1 - amountOut)
                    .scaleEffect(1 - 0.12 * amountOut, anchor: .center)
                    .blur(radius: amountOut * 3)
                }
            }
            .frame(height: 260)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityBreakdownValue)
        .task(id: categoryBreakdown) {
            await animateReveal(to: hasCategoryMix ? 1 : 0)
        }
        .onChange(of: reloadToken) { _, _ in
            guard hasCategoryMix, displayedReveal < 1 else { return }
            Task { await animateReveal(to: 1) }
        }
    }

    /// Hidden when its currency isn't the total's (the default currency changed and it hasn't caught up).
    private var shownComparison: SpendComparison? {
        guard let comparison, comparison.current.currencyCode == amount.currencyCode else { return nil }
        return comparison
    }

    /// Two lines: "↗ 120 zł (15%)" in the text color, then what it's compared with ("vs 1–4 Nov",
    /// or "vs November" for a whole month) in small grey type, so the numbers never need explaining.
    /// More spending is amber rather than red, since spending more isn't an error.
    private func comparisonBadge(_ comparison: SpendComparison) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: Self.symbol(for: comparison.direction))
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Self.tint(for: comparison.direction))
                Text(Self.headlineText(for: comparison))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.text)
            }
            .font(.footnote.weight(.semibold))
            Text(Self.contextText(for: comparison))
                .font(.caption2.weight(.medium))
                .foregroundStyle(HomeTheme.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// "120 zł (15%)", or just the amount without a percent.
    private static func headlineText(for comparison: SpendComparison) -> String {
        let amount = MoneyFormatter.string(
            from: Money(amountMinor: abs(comparison.difference.amountMinor), currencyCode: comparison.difference.currencyCode)
        )
        guard comparison.direction != .same, let percent = percentText(for: comparison) else { return amount }
        return "\(amount) (\(percent))"
    }

    /// "vs 1–4 Nov" while the month is in progress, "vs November" against a whole month.
    private static func contextText(for comparison: SpendComparison) -> String {
        let calendar = AppPreferences.calendar
        guard let range = comparison.comparedWith else { return String(localized: "vs last month") }
        let compared: String
        if comparison.comparesWholeMonth {
            let formatter = DateFormatter()
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate("LLLL")
            compared = formatter.string(from: range.lowerBound)
        } else {
            let lastDay = calendar.date(byAdding: .day, value: -1, to: range.upperBound) ?? range.lowerBound
            let style = Date.IntervalFormatStyle(timeZone: calendar.timeZone).day().month(.abbreviated)
            compared = (range.lowerBound..<max(lastDay, range.lowerBound)).formatted(style)
        }
        return String(localized: "vs \(compared)", comment: "Under Home's month-over-month change: what it's compared with, such as 1–4 Nov or November")
    }

    static func symbol(for direction: SpendComparison.Direction) -> String {
        switch direction {
        case .up: "arrow.up.right"
        case .down: "arrow.down.right"
        case .same: "equal"
        }
    }

    private static func tint(for direction: SpendComparison.Direction) -> Color {
        switch direction {
        case .up: .orange
        case .down: .green
        case .same: HomeTheme.secondary
        }
    }

    /// The amount, then the percent when last month had something to compare against.
    static func badgeText(for comparison: SpendComparison, locale: Locale = .current) -> String {
        let amount = MoneyFormatter.string(
            from: Money(amountMinor: abs(comparison.difference.amountMinor), currencyCode: comparison.difference.currencyCode),
            locale: locale
        )
        guard comparison.direction != .same, let percent = percentText(for: comparison, locale: locale) else { return amount }
        return "\(amount) · \(percent)"
    }

    /// Whole percent, without a sign. A change that rounds to 0 reads "<1%" so it doesn't look like none,
    /// and anything past 999% (from a tiny start) is capped so the badge keeps its width.
    static func percentText(for comparison: SpendComparison, locale: Locale = .current) -> String? {
        guard let fraction = comparison.fractionChange.map(abs) else { return nil }
        let style = FloatingPointFormatStyle<Double>.Percent(locale: locale).precision(.fractionLength(0))
        if fraction < 0.005 { return "<" + 0.01.formatted(style) }
        if fraction > 9.99 { return ">" + 9.99.formatted(style) }
        return fraction.formatted(style)
    }

    private var comparisonAccessibilityText: String? {
        guard let comparison = shownComparison else { return nil }
        let amount = MoneyFormatter.string(
            from: Money(amountMinor: abs(comparison.difference.amountMinor), currencyCode: comparison.difference.currencyCode)
        )
        let percent = Self.percentText(for: comparison)
        switch (comparison.direction, percent) {
        case (.same, _):
            return String(localized: "The same as last month")
        case let (.up, percent?):
            return String(localized: "\(amount) more than last month, up \(percent)")
        case (.up, nil):
            return String(localized: "\(amount) more than last month")
        case let (.down, percent?):
            return String(localized: "\(amount) less than last month, down \(percent)")
        case (.down, nil):
            return String(localized: "\(amount) less than last month")
        }
    }

    private var accessibilityTitle: String {
        let spent = String(localized: "You spent \(MoneyFormatter.string(from: amount)) this month")
        guard let comparisonAccessibilityText else { return spent }
        return "\(spent). \(comparisonAccessibilityText)"
    }

    private var accessibilityBreakdownValue: String {
        guard hasCategoryMix else { return String(localized: "No spending yet") }
        let totalMinor = categoryBreakdown.reduce(0) { $0 + $1.amountMinor }
        guard totalMinor > 0 else { return String(localized: "No spending yet") }

        return categoryBreakdown.map { slice in
            let percent = Int((Double(slice.amountMinor) / Double(totalMinor) * 100).rounded())
            return String(localized: "\(slice.category.displayName) \(percent) percent")
        }
        .joined(separator: ", ")
    }

    /// The largest size the amount fits at, reported through `HeroAmountSizeKey`.
    private func amountSizeProbe(maxWidth: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            amountSizeCandidate(size: 46, maxWidth: maxWidth)
            amountSizeCandidate(size: 40, maxWidth: maxWidth)
            amountSizeCandidate(size: 34, maxWidth: maxWidth)
            amountSizeCandidate(size: 28, maxWidth: maxWidth)
            amountSizeCandidate(size: 23, maxWidth: maxWidth, shrinksToFit: true)
        }
        .hidden()
        .accessibilityHidden(true)
        .onPreferenceChange(HeroAmountSizeKey.self) { size in
            guard let size else { return }
            amountSize = size
        }
    }

    private func amountSizeCandidate(size: CGFloat, maxWidth: CGFloat, shrinksToFit: Bool = false) -> some View {
        amountStack(amount: amount, size: size, maxWidth: maxWidth, shrinksToFit: shrinksToFit)
            .preference(key: HeroAmountSizeKey.self, value: size)
    }

    /// The sizes ask for their full width, so `ViewThatFits` skips one that wouldn't fit instead of
    /// truncating it; only the smallest may shrink further, rather than end in an ellipsis.
    private func amountStack(amount money: Money, size: CGFloat, maxWidth: CGFloat, shrinksToFit: Bool = false) -> some View {
        let heroAmount = MoneyFormatter.heroAmount(from: money)
        let amountValue = Double(money.amountMinor) / 100.0

        return VStack(spacing: -2) {
            Text(heroAmount)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(HomeTheme.text)
                .contentTransition(.numericText(value: amountValue))
                .lineLimit(1)
                .minimumScaleFactor(shrinksToFit ? 0.4 : 1)
                .fixedSize(horizontal: !shrinksToFit, vertical: false)
            Text(money.currencyCode)
                .font(.system(size: max(14, size * 0.33), weight: .semibold, design: .rounded))
                .foregroundStyle(HomeTheme.secondary)
                .lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: shrinksToFit ? maxWidth : nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: amountValue)
    }

    @MainActor
    private func animateReveal(to target: Double) async {
        let clamped = BudgetArcFill.clamp(target)

        if reduceMotion {
            displayedReveal = clamped
            return
        }

        if clamped == 0 {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) {
                displayedReveal = 0
            }
            return
        }

        if displayedReveal == clamped {
            return
        }

        withAnimation(.linear(duration: 1.05)) {
            displayedReveal = clamped
        }
    }
}

private struct HeroAmountSizeKey: PreferenceKey {
    static var defaultValue: CGFloat?

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

#Preview("Long amount") {
    MonthlySpendHero(
        amount: Money(amountMinor: 488_406, currencyCode: "PLN"),
        categoryBreakdown: [
            CategorySpendSlice(category: .housing, amountMinor: 300_000),
            CategorySpendSlice(category: .groceries, amountMinor: 120_000),
            CategorySpendSlice(category: .entertainment, amountMinor: 68_406),
        ],
        comparison: SpendComparison(
            current: Money(amountMinor: 488_406, currencyCode: "PLN"),
            previous: Money(amountMinor: 512_000, currencyCode: "PLN")
        ),
        displayedReveal: .constant(1)
    )
    .padding(20)
    .background(HomeTheme.background)
}

#Preview {
    MonthlySpendHero(
        amount: Money(amountMinor: 250_00, currencyCode: "PLN"),
        categoryBreakdown: [
            CategorySpendSlice(category: .groceries, amountMinor: 125_00),
            CategorySpendSlice(category: .dining, amountMinor: 75_00),
            CategorySpendSlice(category: .transport, amountMinor: 50_00),
        ],
        comparison: SpendComparison(
            current: Money(amountMinor: 250_00, currencyCode: "PLN"),
            previous: Money(amountMinor: 210_00, currencyCode: "PLN")
        ),
        displayedReveal: .constant(1)
    )
    .padding(20)
    .background(HomeTheme.background)
}
