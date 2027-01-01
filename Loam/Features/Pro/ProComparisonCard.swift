import SwiftUI

struct ProComparisonCard: View {
    /// After a purchase: the Free column drops off the card and Pro's marks pop.
    var isUnlocked = false

    private static let columnWidth: CGFloat = 52

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 26) {
            GridRow {
                Text("Features")
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The word sets the column's width: "Darmowy" is wider than the marks under it.
                Text("Free")
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
                    .modifier(FallsOff(isFallen: isUnlocked, order: 0, reduceMotion: reduceMotion))
                Text("Pro")
                    .foregroundStyle(HomeTheme.accent)
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            ForEach(Array(ProFeature.all.enumerated()), id: \.element.id) { row, feature in
                GridRow {
                    Text(feature.title)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    mark(feature.free, tint: .secondary)
                        .frame(minWidth: Self.columnWidth)
                        .modifier(FallsOff(isFallen: isUnlocked, order: row + 1, reduceMotion: reduceMotion))
                    mark(feature.pro, tint: HomeTheme.accent)
                        .frame(minWidth: Self.columnWidth)
                        .keyframeAnimator(initialValue: 1.0, trigger: isUnlocked) { mark, scale in
                            mark.scaleEffect(reduceMotion ? 1 : scale)
                        } keyframes: { _ in
                            LinearKeyframe(1, duration: 0.16 + Double(row) * 0.09)
                            CubicKeyframe(1.7, duration: 0.14)
                            SpringKeyframe(1, duration: 0.4, spring: .bouncy)
                        }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(feature.accessibilityLabel)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .background(
            HomeTheme.cardShape
                .fill(HomeTheme.background)
        )
        .overlay(
            HomeTheme.cardShape
                .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func mark(_ availability: ProFeature.Availability, tint: Color) -> some View {
        switch availability {
        case .included:
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
        case .missing:
            Image(systemName: "minus")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tertiary)
        case .limit(let value):
            // "5/dzień" is wider than a checkmark; the column grows rather than break it.
            Text(value)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(tint)
                .fixedSize()
        }
    }
}

/// A piece of the Free column knocked loose: it tips over and drops, one after another down the card.
private struct FallsOff: ViewModifier {
    var isFallen: Bool
    var order: Int
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        let falls = isFallen && !reduceMotion
        let tip = order.isMultiple(of: 2) ? 1.0 : -1.0
        return content
            .rotationEffect(.degrees(falls ? 70 * tip : 0))
            .offset(x: falls ? 22 * tip : 0, y: falls ? 260 : 0)
            .opacity(isFallen ? 0 : 1)
            .animation(reduceMotion ? nil : .easeIn(duration: 0.55).delay(0.16 + Double(order) * 0.09), value: isFallen)
    }
}

private struct ProFeature: Identifiable {
    enum Availability {
        case included, missing
        case limit(String)
    }

    let title: String
    let free: Availability
    let pro: Availability
    let accessibilityLabel: String

    var id: String { title }

    static let all = [
        ProFeature(
            title: String(localized: "Personal & shared expenses"),
            free: .included,
            pro: .included,
            accessibilityLabel: String(localized: "Personal and shared expenses: included on Free and Pro")
        ),
        ProFeature(
            title: String(localized: "People you split with"),
            free: .limit("\(FreePlan.people)"),
            pro: .limit("∞"),
            accessibilityLabel: String(localized: "People you split with: \(FreePlan.people) on Free, unlimited on Pro")
        ),
        ProFeature(
            title: String(localized: "Repeating expenses"),
            free: .limit("\(FreePlan.recurringExpenses)"),
            pro: .limit("∞"),
            accessibilityLabel: String(localized: "Repeating expenses: \(FreePlan.recurringExpenses) on Free, unlimited on Pro")
        ),
        ProFeature(
            title: String(localized: "AI receipt scans"),
            free: .limit(String(localized: "\(FreePlan.receiptScansPerMonth)/mo", comment: "A short monthly limit in the paywall's table")),
            pro: .limit(String(localized: "\(FreePlan.proReceiptScansPerDay)/day", comment: "A short daily limit in the paywall's table")),
            accessibilityLabel: String(localized: "AI receipt scans: \(FreePlan.receiptScansPerMonth) a month on Free, \(FreePlan.proReceiptScansPerDay) a day on Pro")
        ),
        ProFeature(
            title: String(localized: "Custom categories"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Custom categories: Pro only")
        ),
        ProFeature(
            title: String(localized: "Every app icon right away"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Every app icon right away: Pro only")
        ),
    ]
}
