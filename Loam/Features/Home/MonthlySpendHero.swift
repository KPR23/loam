import SwiftUI

struct MonthlySpendHero: View {
    var amount: Money
    var categoryBreakdown: [CategorySpendSlice] = []
    /// This month so far against the same days of last month, shown under the total.
    var comparison: SpendComparison?
    var isLoading = false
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
                        categoryBreakdown: isLoading ? [] : categoryBreakdown,
                        reveal: displayedReveal,
                        tileShape: .circle,
                        collapse: reduceMotion ? 0 : easedCollapse
                    )
                    .opacity(reduceMotion ? 1 - easedCollapse : 1)

                    // One stack whose size follows the hidden probes, so a new amount rolls its digits
                    // like typing does instead of `ViewThatFits` swapping in a different view.
                    // The comparison rides under the currency, as a change next to the total.
                    VStack(spacing: 12) {
                        if isLoading {
                            amountStack(
                                amount: Money(amountMinor: 123_45, currencyCode: amount.currencyCode),
                                size: amountSize, maxWidth: maxLabelWidth, shrinksToFit: true
                            )
                            .redacted(reason: .placeholder)
                            .skeletonPulse()
                        } else {
                            amountStack(amount: amount, size: amountSize, maxWidth: maxLabelWidth, shrinksToFit: true)
                        }
                        comparisonLine
                    }
                    .frame(width: maxLabelWidth)
                    .background {
                        if !isLoading { amountSizeProbe(maxWidth: maxLabelWidth) }
                    }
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
        .accessibilityLabel(isLoading ? String(localized: "Loading") : accessibilityTitle)
        .accessibilityValue(isLoading ? "" : accessibilityBreakdownValue)
        // Include `isLoading` in the id so leaving the skeleton always restarts the task — an empty
        // breakdown alone is `[]` both while loading and after an empty month, which skipped reveal.
        .task(id: RevealTaskID(isLoading: isLoading, categoryBreakdown: categoryBreakdown)) {
            if isLoading {
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) {
                    displayedReveal = 0
                }
                return
            }
            await animateReveal(to: hasCategoryMix ? 1 : 0)
        }
        .onChange(of: reloadToken) { _, _ in
            guard !isLoading, hasCategoryMix, displayedReveal < 1 else { return }
            Task { await animateReveal(to: 1) }
        }
    }

    /// Hidden when its currency isn't the total's (the default currency changed and it hasn't caught up).
    private var shownComparison: SpendComparison? {
        guard let comparison, comparison.current.currencyCode == amount.currencyCode else { return nil }
        return comparison
    }

    private var comparisonLine: some View {
        ZStack {
            // Reserve a line even for months without a comparison, so the amount keeps its anchor.
            Text(verbatim: "0")
                .font(.subheadline.weight(.semibold))
                .hidden()

            if isLoading {
                Capsule()
                    .fill(HomeTheme.tileEmpty)
                    .frame(width: 76, height: 10)
                    .skeletonPulse()
            } else if let comparison = shownComparison {
                comparisonBadge(comparison)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion || isLoading ? nil : .smooth(duration: 0.3), value: shownComparison)
    }

    private func comparisonBadge(_ comparison: SpendComparison) -> some View {
        HStack(spacing: 6) {
            Image(systemName: Self.symbol(for: comparison.direction))
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Self.tint(for: comparison.direction))
            Text(Self.amountText(for: comparison))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.text)
            if let percent = Self.percentLabel(for: comparison) {
                Text(percent)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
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

    /// The change without a sign, e.g. "120 zł".
    static func amountText(for comparison: SpendComparison, locale: Locale = .current) -> String {
        MoneyFormatter.string(
            from: Money(amountMinor: abs(comparison.difference.amountMinor), currencyCode: comparison.difference.currencyCode),
            locale: locale
        )
    }

    /// The percent beside the amount; nil when nothing changed or last month had nothing by now to compare against.
    static func percentLabel(for comparison: SpendComparison, locale: Locale = .current) -> String? {
        guard comparison.direction != .same else { return nil }
        return percentText(for: comparison, locale: locale)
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
        let amount = Self.amountText(for: comparison)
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

        return VStack(spacing: 0) {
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

        withAnimation(.smooth(duration: 0.62)) {
            displayedReveal = clamped
        }
    }
}

private struct RevealTaskID: Equatable {
    var isLoading: Bool
    var categoryBreakdown: [CategorySpendSlice]
}

private struct HeroAmountSizeKey: PreferenceKey {
    static var defaultValue: CGFloat?

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

#Preview("Loading → reveal") {
    MonthlySpendHeroLoadingPreview()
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

/// Skeleton for a beat, then the month totals and left→right dots fill — for verifying the reveal.
private struct MonthlySpendHeroLoadingPreview: View {
    @State private var isLoading = true
    @State private var reveal = 0.0

    private let slices = [
        CategorySpendSlice(category: .housing, amountMinor: 300_000),
        CategorySpendSlice(category: .groceries, amountMinor: 120_000),
        CategorySpendSlice(category: .entertainment, amountMinor: 68_406),
    ]

    var body: some View {
        MonthlySpendHero(
            amount: Money(amountMinor: 488_406, currencyCode: "PLN"),
            categoryBreakdown: isLoading ? [] : slices,
            comparison: isLoading ? nil : SpendComparison(
                current: Money(amountMinor: 488_406, currencyCode: "PLN"),
                previous: Money(amountMinor: 512_000, currencyCode: "PLN")
            ),
            isLoading: isLoading,
            displayedReveal: $reveal
        )
        .padding(20)
        .background(HomeTheme.background)
        .task {
            try? await Task.sleep(for: .milliseconds(700))
            isLoading = false
        }
    }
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
