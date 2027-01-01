import SwiftUI

/// Asked once per account after sign-in, before sharing app usage events. Both answers are
/// one tap and the same size, nothing is pre-selected, and Profile > Settings changes it later.
struct AnalyticsConsentSheet: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            // The explanation scrolls at large text sizes, so both answers stay in reach below it.
            GeometryReader { geometry in
                ScrollView {
                    explanation
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }

            VStack(spacing: 12) {
                Button { onAnswer(true) } label: {
                    Text("Share usage data")
                }
                .buttonStyle(LoamPrimaryButtonStyle())

                Button { onAnswer(false) } label: {
                    Text("Don’t share")
                }
                .buttonStyle(LoamSecondaryButtonStyle())
            }
        }
        .padding(24)
        .adaptiveColumn()
        .background(HomeTheme.background)
        .interactiveDismissDisabled()
        .presentationDetents([.large])
        // A centred card on regular width (iPad, iPhone Duo's inner display) rather than a full-width page.
        .adaptiveSheetSizing(.form)
    }

    private var explanation: some View {
        VStack(spacing: 24) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Help improve Loam")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                Text("Share usage events with PostHog to help improve Loam. Events include a random account ID and a device identifier.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 14) {
                point("checkmark.circle.fill", .green, "When you open the app, how onboarding and the demo went, and actions like adding an expense, repaying, inviting or connecting a friend, or opening the Pro screen.")
                point("xmark.circle.fill", .red, "Usage events exclude expense amounts, notes, names and photos. RevenueCat reports subscription changes to PostHog separately.")
                point("slider.horizontal.3", .secondary, "Change your mind any time in Settings. Crash reports (device model, iOS and app version, never your expenses) are sent unless you turn them off there.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Link("Read the privacy policy", destination: LegalPages.privacyPolicy)
                .font(.subheadline)
        }
    }

    private func point(_ symbol: String, _ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(HomeTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
