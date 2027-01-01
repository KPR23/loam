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
    @Binding var displayedReveal: Double

    @State private var amountSize: CGFloat = 46
    /// Set while a finger rests on the arc.
    @State private var focus: BudgetArcFocus?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let layout = BudgetArcLayout.dots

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
                        collapse: reduceMotion ? 0 : easedCollapse
                    )
                    // Animate here, not with `withAnimation` around the binding write: inside the `List` row of a
                    // newly picked month the parent's state update drops that transaction and the dots pop in.
                    // No animation back to 0, so the skeleton resets at once.
                    .animation(reduceMotion || displayedReveal == 0 ? nil : .smooth(duration: 0.62), value: displayedReveal)
                    .opacity(reduceMotion ? 1 - easedCollapse : 1)
                    .opacity(focus == nil ? 1 : 0.22)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focus == nil)

                    BudgetArcHighlight(layout: layout, slices: categoryBreakdown, focus: focus)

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
                            // The same text as the total, so its digits roll to a category's amount and back.
                            amountStack(amount: focusedAmount ?? amount, size: amountSize, maxWidth: maxLabelWidth, shrinksToFit: true)
                        }
                        comparisonLine
                            // Gone before a tag lands on its line, and back only once the tag has left.
                            .opacity(focus == nil ? 1 : 0)
                            .animation(
                                reduceMotion ? nil : .easeOut(duration: 0.1).delay(focus == nil ? 0.14 : 0),
                                value: focus == nil
                            )
                            .overlay { categoryTags.frame(width: maxLabelWidth) }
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

                    touchArea(size: geometry.size)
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
        .onChange(of: focus?.category) { old, new in
            guard new != nil else { return }
            if old == nil { LoamFeedback.tap() } else { LoamFeedback.selection() }
        }
        .onChange(of: categoryBreakdown) { _, _ in focus = nil }
        .task(id: RevealTaskID(isLoading: isLoading, categoryBreakdown: categoryBreakdown)) {
            displayedReveal = !isLoading && hasCategoryMix ? 1 : 0
        }
        .onChange(of: reloadToken) { _, _ in
            guard !isLoading, hasCategoryMix else { return }
            displayedReveal = 1
        }
    }

    private var focusedAmount: Money? {
        guard let focus, let slice = categoryBreakdown.first(where: { $0.category == focus.category }) else { return nil }
        return Money(amountMinor: slice.amountMinor, currencyCode: amount.currencyCode)
    }

    /// Takes the comparison's place. Every category's tag is always there, on the same centre, and only the
    /// focused one shows: transitions of inserted views don't run here, inside the list's row.
    private var categoryTags: some View {
        let focused = categoryBreakdown.firstIndex { $0.category == focus?.category }
        return ZStack {
            ForEach(Array(categoryBreakdown.enumerated()), id: \.element.category.id) { index, slice in
                // Categories left of the finger wait above the line, the ones ahead below it.
                let side: CGFloat = focused.map { index == $0 ? 0 : (index < $0 ? -1 : 1) } ?? 1
                BudgetArcCategoryTag(category: slice.category)
                    .scaleEffect(side == 0 || reduceMotion ? 1 : 0.7)
                    .offset(y: reduceMotion ? 0 : side * 18)
                    .blur(radius: side == 0 || reduceMotion ? 0 : 4)
                    .opacity(side == 0 ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.38), value: focus?.category)
            }
        }
        .allowsHitTesting(false)
    }

    /// Only on the full arc: a collapsing one has moved its dots.
    private func touchArea(size: CGSize) -> some View {
        BudgetArcTouchArea(
            canBegin: { point in
                !isLoading && collapseProgress < 0.05
                    && BudgetArcScrub.focus(
                        at: point, tiles: layout.makeTiles(in: size), slices: categoryBreakdown,
                        reach: BudgetArcScrub.pickUpDistance
                    ) != nil
            },
            onMove: { point in
                focus = point.flatMap {
                    BudgetArcScrub.focus(at: $0, tiles: layout.makeTiles(in: size), slices: categoryBreakdown)
                }
            }
        )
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
        HStack(spacing: 8) {
            Image(systemName: Self.symbol(for: comparison.direction))
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Self.tint(for: comparison.direction))
            Text(Self.amountText(for: comparison))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.text)
            if let percent = Self.percentText(for: comparison) {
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

    /// Whole percent, without a sign; nil when nothing changed or last month had nothing by now to compare
    /// against. A change that rounds to 0 reads "<1%" so it doesn't look like none, and anything past
    /// 999% (from a tiny start) is capped so the badge keeps its width.
    static func percentText(for comparison: SpendComparison, locale: Locale = .current) -> String? {
        guard comparison.direction != .same, let fraction = comparison.fractionChange.map(abs) else { return nil }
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
        let totalMinor = categoryBreakdown.reduce(0) { $0 + $1.amountMinor }
        guard totalMinor > 0 else { return String(localized: "No spending yet") }

        return categoryBreakdown.map { slice in
            let percent = Int((Double(slice.amountMinor) / Double(totalMinor) * 100).rounded())
            let share = String(localized: "\(slice.category.displayName) \(percent) percent")
            // The amount a finger on the arc shows.
            let money = Money(amountMinor: slice.amountMinor, currencyCode: amount.currencyCode)
            return "\(share), \(MoneyFormatter.string(from: money))"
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
        let amountValue = Double(money.amountMinor) / 100.0

        let hero = HeroAmount(money, detailSize: max(16, size * 0.5))
        return VStack(spacing: 0) {
            Text(hero.amount)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(HomeTheme.text)
                .contentTransition(.numericText(value: amountValue))
                .lineLimit(1)
                .minimumScaleFactor(shrinksToFit ? 0.4 : 1)
                .fixedSize(horizontal: !shrinksToFit, vertical: false)
            Text(hero.currency)
                .lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: shrinksToFit ? maxWidth : nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: amountValue)
    }
}

/// Home stacks the currency below the digits. Inline totals scale both parts together.
struct HeroAmount {
    let amount: AttributedString
    let currency: AttributedString

    var inline: AttributedString {
        amount + AttributedString("\u{2009}") + currency
    }

    init(_ money: Money, detailSize: CGFloat, isConverted: Bool = false, locale: Locale = .current) {
        var detail = AttributeContainer()
        detail.font = Font.system(size: detailSize, weight: .semibold, design: .rounded)
        detail.foregroundColor = HomeTheme.secondary.opacity(0.94)
        currency = AttributedString(money.currencyCode, attributes: detail)

        let digits = MoneyFormatter.heroAmount(from: money, locale: locale)
        var text = AttributedString(ConvertedAmount.marked(digits, isConverted: isConverted))
        if money.amountMinor % 100 != 0, let separator = text.range(of: locale.decimalSeparator ?? ".", options: .backwards) {
            text[separator.lowerBound..<text.endIndex].setAttributes(detail)
        }
        amount = text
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
