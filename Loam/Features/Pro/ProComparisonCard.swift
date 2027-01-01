import SwiftUI

struct ProComparisonCard: View {
    private static let columnWidth: CGFloat = 52

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 26) {
            GridRow {
                Text("Features")
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The word sets the column's width: "Darmowy" is wider than the marks under it.
                Text("Free")
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
                Text("Pro")
                    .foregroundStyle(HomeTheme.accent)
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            ForEach(ProFeature.all) { feature in
                GridRow {
                    Text(feature.title)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    mark(feature.free, tint: .secondary)
                        .frame(width: Self.columnWidth)
                    mark(feature.pro, tint: HomeTheme.accent)
                        .frame(width: Self.columnWidth)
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
            Text(value)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(tint)
        }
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
            title: String(localized: "Connections"),
            free: .limit("\(SubscriptionStore.freeConnectionLimit)"),
            pro: .limit("∞"),
            accessibilityLabel: String(localized: "Connections: \(SubscriptionStore.freeConnectionLimit) on Free, unlimited on Pro")
        ),
        ProFeature(
            title: String(localized: "Recurring expenses"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Recurring expenses: Pro only")
        ),
        ProFeature(
            title: String(localized: "Notes on expenses"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Notes on expenses: Pro only")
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
