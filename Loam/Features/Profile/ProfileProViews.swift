import RevenueCatUI
import SwiftUI
import class RevenueCat.StoreProduct

/// The Pro profile photo with the PRO mark hanging off its bottom edge. The mark tilts with the phone.
struct ProProfileAvatar: View {
    let userId: UUID?
    var name: String?

    var body: some View {
        AvatarView(userId: userId, size: ProfileView.avatarSize, name: name)
            .overlay(alignment: .bottom) {
                TiltingProMark(height: 22)
                    .offset(y: 11)
                    .accessibilityLabel("Loam Pro")
            }
            // The mark hangs below the photo, so it needs room under it.
            .padding(.bottom, 11)
    }
}

/// The entry point to Loam Pro at the top of Profile, for free accounts and the demo.
struct ProUpgradeSection: View {
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @EnvironmentObject private var authSession: AuthSession
    /// Redraws the demo card's accent wash when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue
    @State private var showsPaywall = false

    var body: some View {
        if authSession.isTryingDemo {
            Section {
                Button { showsPaywall = true } label: {
                    ProUpgradeCard(
                        status: "Free in the demo",
                        summary: "Everything marked PRO works here, so try it all. With your own account it takes a subscription.",
                        action: "See what’s in Pro"
                    )
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showsPaywall) { DemoProSheet() }
                .listCardRow(ProUpgradeCard.background)
            }
        } else if subscriptions.isAvailable && !subscriptions.isPro {
            Section {
                Button { showsPaywall = true } label: {
                    ProUpgradeRow()
                }
                .buttonStyle(.plain)
                .proPaywall(isPresented: $showsPaywall, source: "profile_upgrade")
            }
            .listRowCard()
        }
    }
}

private struct ProUpgradeRow: View {
    var body: some View {
        ListRowLayout {
            ProMark(height: 22)
                .accessibilityHidden(true)
        } content: {
            Text("Upgrade to Loam Pro")
                .font(.system(.body, design: .rounded, weight: .semibold))
                .foregroundStyle(HomeTheme.text)
            Text("Unlimited friends, recurring bills and custom categories")
                .font(.subheadline)
                .foregroundStyle(HomeTheme.secondary)
        } trailing: {
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
    }
}

/// A card that says what Pro is and ends in what looks like a button; the whole card is one.
private struct ProUpgradeCard: View {
    let status: LocalizedStringKey
    /// Names what Pro unlocks instead of repeating the paywall's tagline.
    let summary: LocalizedStringKey
    let action: LocalizedStringKey

    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    /// The row's surface washed with the accent, so the card stands apart from the plain rows below.
    static var background: some View {
        HomeTheme.surface
            .overlay(
                LinearGradient(
                    colors: [HomeTheme.solidAccent.opacity(0.16), HomeTheme.solidAccent.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProMark(height: 24)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Text(status)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Loam Pro")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(action)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(HomeTheme.accentFill, in: Capsule())
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action)
        .accessibilityHint(summary)
        .accessibilityAddTraits(.isButton)
    }
}

/// Pro opens the category editor; Free accounts see the paywall.
struct CategoriesRow: View {
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @EnvironmentObject private var authSession: AuthSession
    @State private var showsPaywall = false

    var body: some View {
        if subscriptions.isPro {
            NavigationLink {
                CategorySettingsView()
            } label: {
                ListRow("Categories", symbol: "square.grid.2x2") { if authSession.isTryingDemo { DemoProBadge() } }
            }
        } else {
            Button { showsPaywall = true } label: {
                ListRow("Categories", symbol: "square.grid.2x2") { ProBadge() }
            }
            .accessibilityHint("Custom categories need Loam Pro")
            .proPaywall(isPresented: $showsPaywall, source: "custom_categories")
        }
    }
}

/// Always shown, so every account can check its plan.
struct SubscriptionRow: View {
    @EnvironmentObject private var subscriptions: SubscriptionStore

    var body: some View {
        NavigationLink {
            SubscriptionView()
        } label: {
            ListRow(
                "Subscription",
                symbol: "creditcard",
                value: subscriptions.isPro ? "Loam Pro" : String(localized: "subscription-free", defaultValue: "Free", comment: "The Subscription row's value on the free plan")
            )
        }
    }
}

/// The account's plan. Free accounts can open the paywall from here; Pro accounts
/// manage their plan in RevenueCat's Customer Center.
private struct SubscriptionView: View {
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var showsPaywall = false
    @State private var showsCustomerCenter = false
    @State private var groupProduct: StoreProduct?

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    ProMark(height: 32)
                        .saturation(subscriptions.isPro ? 1 : 0)
                        .opacity(subscriptions.isPro ? 1 : 0.6)
                        .accessibilityHidden(true)
                    VStack(spacing: 4) {
                        Text(subscriptions.isPro ? "You’re on Loam Pro" : "You’re not subscribed")
                            .font(.system(.title2, design: .rounded).weight(.semibold))
                        Text(statusDetail)
                            .font(.subheadline)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                if subscriptions.isPro {
                    Button { showsCustomerCenter = true } label: {
                        ListRow("Manage subscription", symbol: "gearshape")
                    }
                    if #available(iOS 27.3, *), let groupProduct {
                        GroupInviteButton(product: groupProduct)
                    }
                } else {
                    Button { showsPaywall = true } label: {
                        ListRow("Upgrade to Loam Pro", symbol: "arrow.up.circle")
                    }
                    Button { subscriptions.presentCodeRedemption() } label: {
                        ListRow("Redeem code", symbol: "giftcard")
                    }
                }
            }
            .listRowCard()
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background)
        .navigationTitle("Subscription")
        .navigationBarTitleDisplayMode(.inline)
        .proPaywall(isPresented: $showsPaywall, source: "profile_subscription")
        .presentCustomerCenter(isPresented: $showsCustomerCenter)
        .task(id: subscriptions.isPro) { groupProduct = await subscriptions.ownedGroupProduct() }
    }

    private var statusDetail: String {
        guard subscriptions.isPro else {
            return String(localized: "You’re on the free plan. Upgrade to share every bill, with everyone.")
        }
        guard let entitlement = subscriptions.customerInfo?.entitlements[SubscriptionStore.entitlementId],
              let expiration = entitlement.expirationDate
        else { return String(localized: "Thanks for supporting Loam.") }
        let date = expiration.formatted(date: .long, time: .omitted)
        if entitlement.periodType == .trial {
            return entitlement.willRenew ? String(localized: "Free trial, Pro starts on \(date).") : String(localized: "Free trial, ends on \(date).")
        }
        return entitlement.willRenew ? String(localized: "Renews on \(date).") : String(localized: "Ends on \(date).")
    }
}
