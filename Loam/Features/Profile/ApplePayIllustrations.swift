import SwiftUI

/// A sample payment, drawn in the user's own currency and Dining category.
private enum ApplePaySample {
    static var amount: String {
        Decimal(string: "18.50")!.formatted(.currency(code: AppPreferences.defaultCurrencyCode))
    }
    static var merchant: String { String(localized: "Corner Café") }
    static let category = ExpenseCategory.dining
}

/// Loam's notification for a logged payment.
private struct ApplePayNotificationMock: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ApplePayLoamGlyph(size: 38)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: "Loam")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("now")
                        .font(.caption)
                        .foregroundStyle(HomeTheme.secondary)
                }
                Text("Added \(ApplePaySample.merchant), \(ApplePaySample.amount)")
                    .font(.subheadline)
                Text("Tap to see or change it.")
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }
}

/// A stand-in for Loam's icon inside the drawings.
private struct ApplePayLoamGlyph: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "wave.3.right")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [HomeTheme.solidAccent.opacity(0.8), HomeTheme.solidAccent], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            )
    }
}

/// Page 1: Loam's notification floating over a tap-to-pay glyph.
struct ApplePayIntroHero: View {
    var body: some View {
        ZStack(alignment: .top) {
            Circle()
                .fill(HomeTheme.accentFill.opacity(0.12))
                .frame(width: 240, height: 240)
                .overlay {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 96, weight: .light))
                        .foregroundStyle(HomeTheme.accentFill)
                }
                .padding(.top, 70)
            ApplePayNotificationMock()
                .frame(maxWidth: 340)
        }
        .accessibilityHidden(true)
    }
}

/// Page 2: the Apple Pay payment travels through Shortcuts and lands in Loam as an expense.
struct ApplePayFlowIllustration: View {
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Apple Pay")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: "\(ApplePaySample.merchant) −\(ApplePaySample.amount)")
                        .font(.subheadline)
                        .foregroundStyle(HomeTheme.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)

            HStack(spacing: IconAndTextLabelStyle.compactSpacing) {
                Image(systemName: "arrow.down")
                Image(systemName: "square.2.layers.3d.fill")
                Text("Shortcuts")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(HomeTheme.secondary)
            .padding(.vertical, 4)

            VStack(spacing: 14) {
                Text("Today")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HomeTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    CategoryIconTile(systemImage: ApplePaySample.category.systemImage, color: ApplePaySample.category.color, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: ApplePaySample.merchant)
                            .font(.body.weight(.semibold))
                        Text(verbatim: ApplePaySample.category.displayName)
                            .font(.subheadline)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    Spacer()
                    Text(verbatim: ApplePaySample.amount)
                        .font(.body.weight(.semibold).monospacedDigit())
                }
            }
            .padding(16)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
            .overlay(
                HomeTheme.cardShape
                    .strokeBorder(HomeTheme.accentFill.opacity(0.35), lineWidth: 1.5)
            )
        }
        .frame(maxWidth: 360)
        .accessibilityHidden(true)
    }
}

/// Simplified drawings of the Shortcuts screens each step refers to.
struct ApplePayStepIllustration: View {
    enum Kind { case trigger, cards, action, notification }
    let kind: Kind

    var body: some View {
        Group {
            switch kind {
            case .trigger: trigger
            case .cards: cards
            case .action: action
            case .notification: ApplePayNotificationMock()
            }
        }
        .frame(maxWidth: 340)
    }

    private var trigger: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "wallet.pass.fill")
                    .foregroundStyle(.blue)
                Text("When card is tapped")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.down.circle")
                    .foregroundStyle(.blue)
            }
            .padding(.vertical, 10)
            Divider()
            mockRow("Cards") { Text("Any Card").foregroundStyle(.blue) }
            Divider()
            mockRow("Automation", highlighted: true) { MockToggle(isOn: true) }
            Divider()
            mockRow("Notify") { MockToggle(isOn: false) }
        }
        .mockPanel()
    }

    private var cards: some View {
        VStack(spacing: 0) {
            Text("Cards")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            Divider()
            mockRow("Any Card") { Image(systemName: "checkmark").foregroundStyle(.blue) }
            Divider()
            mockRow("Debit card") { EmptyView() }
            Divider()
            mockRow("Credit card") { EmptyView() }
        }
        .mockPanel()
    }

    private var action: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ApplePayLoamGlyph(size: 24)
                Text("Log Wallet Payment")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .padding(.vertical, 10)
            Divider()
            mockRow("Amount") { MockVariable("Amount") }
            Divider()
            mockRow("Merchant") { MockVariable("Merchant") }
            Divider()
            mockRow("Currency Code") {
                Text("Empty").foregroundStyle(HomeTheme.tertiary)
            }
        }
        .mockPanel()
    }

    private func mockRow<Trailing: View>(
        _ title: LocalizedStringKey,
        highlighted: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            trailing()
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(highlighted ? HomeTheme.accentFill.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, -8)
    }
}

private struct MockToggle: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Color.green : Color(.systemGray4))
            .frame(width: 44, height: 26)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).padding(2.5)
            }
    }
}

private struct MockVariable: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wallet.pass")
            Text(title)
        }
        .font(.subheadline)
        .foregroundStyle(.blue)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private extension View {
    /// A rounded card that stands in for a Shortcuts screen.
    func mockPanel() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
            .overlay(
                HomeTheme.cardShape
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
