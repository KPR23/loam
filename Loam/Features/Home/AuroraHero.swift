import SwiftUI

/// The top of Expenses: the month's total over the Afterglow wave, then one quiet bar with how it splits.
///
/// Only the total is on screen at once. The comparison with last month and the two shares are one tap
/// away (the comparison is under the total, the shares open in place when the wave is tapped).
struct AuroraHero: View {
    var summary: MonthSpendSummary
    var comparison: SpendComparison?
    var isLoading = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var totalSize: CGFloat = 60
    @State private var isOpen = false

    private var personal: Money {
        Money(amountMinor: summary.totalMine.amountMinor - summary.sharedShare.amountMinor, currencyCode: summary.totalMine.currencyCode)
    }

    private var shares: [WaveShare] {
        [WaveShare(id: "personal", amount: personal.amountMinor, color: Aurora.personal),
         WaveShare(id: "split", amount: summary.sharedShare.amountMinor, color: Aurora.split)]
    }

    var body: some View {
        VStack(spacing: Aurora.Space.s) {
            total
            comparisonLine
            wave
            shareBar
        }
        .padding(.top, Aurora.Space.xl)
    }

    private var total: some View {
        let money = isLoading ? Money(amountMinor: 1_234_56, currencyCode: summary.totalMine.currencyCode) : summary.totalMine
        return Text(MoneyFormatter.string(from: money))
            .font(.auroraDisplay(totalSize))
            .tracking(-1.5)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText(value: Double(money.amountMinor)))
            .redacted(reason: isLoading ? .placeholder : [])
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text("Spent this month"))
            .accessibilityValue(Text(MoneyFormatter.string(from: money)))
    }

    @ViewBuilder
    private var comparisonLine: some View {
        if let comparison, !isLoading, comparison.current.currencyCode == summary.totalMine.currencyCode {
            HStack(spacing: Aurora.Space.xs) {
                Image(systemName: MonthlySpendHero.symbol(for: comparison.direction))
                    .imageScale(.small)
                Text(MonthlySpendHero.amountText(for: comparison))
                if let percent = MonthlySpendHero.percentLabel(for: comparison) {
                    Text(percent)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.75))
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        } else {
            Text(verbatim: " ").font(.subheadline).accessibilityHidden(true)
        }
    }

    private var wave: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.8)) { isOpen.toggle() }
        } label: {
            AfterglowWave(shares: isLoading ? [] : shares, progress: isOpen ? 1 : 0)
                .frame(height: 210)
                .padding(.horizontal, -Aurora.Space.l)
                .overlay(alignment: .trailing) { openLabels }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading || summary.totalMine.amountMinor == 0)
        .accessibilityLabel(Text(isOpen ? "Hide breakdown" : "Show breakdown"))
    }

    /// The two shares, beside the bundles they ended in. Shown once the strands have cleared them.
    private var openLabels: some View {
        VStack(alignment: .leading, spacing: 0) {
            shareLabel(String(localized: "Personal"), personal, Aurora.personal)
                .frame(maxHeight: .infinity)
            shareLabel(String(localized: "Your share of splits"), summary.sharedShare, Aurora.split)
                .frame(maxHeight: .infinity)
        }
        .frame(width: 150, alignment: .leading)
        .opacity(isOpen ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(isOpen ? 0.45 : 0), value: isOpen)
        .accessibilityHidden(!isOpen)
    }

    private func shareLabel(_ title: String, _ money: Money, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(color)
            Text(MoneyFormatter.string(from: money)).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Hidden while open: the same numbers sit beside the wave then.
    private var shareBar: some View {
        HStack(spacing: 0) {
            shareColumn(String(localized: "Personal"), personal, Aurora.personal)
            Rectangle().fill(Aurora.hairline).frame(width: 1, height: 28)
            shareColumn(String(localized: "Your share of splits"), summary.sharedShare, Aurora.split)
        }
        .padding(.vertical, Aurora.Space.m)
        .modifier(GlassCard())
        .redacted(reason: isLoading ? .placeholder : [])
        .opacity(isOpen ? 0 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isOpen)
        .accessibilityHidden(isOpen)
    }

    private func shareColumn(_ title: String, _ money: Money, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(MoneyFormatter.string(from: money)).font(.headline).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(color).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Liquid Glass on iOS 26 and later, a thin material before it.
struct GlassCard: ViewModifier {
    var radius: CGFloat = Aurora.radius

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content.background(.ultraThinMaterial, in: .rect(cornerRadius: radius))
        }
    }
}
