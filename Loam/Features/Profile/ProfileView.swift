import SwiftUI

private struct ProfileHeader: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var subscriptions: SubscriptionStore

    var body: some View {
        VStack(spacing: 12) {
            if showsProHeader {
                ProProfileAvatar(userId: authSession.userId, name: authSession.displayName)
            } else {
                AvatarView(userId: authSession.userId, size: ProfileView.avatarSize, name: authSession.displayName)
            }
            VStack(spacing: 4) {
                Text(authSession.displayName ?? String(localized: "You"))
                    .font(.system(.title, design: .rounded).weight(.semibold))
                Text(authSession.email ?? String(localized: "Your own little corner of Loam."))
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .textSelection(.enabled)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    /// Debug builds can show the Pro header on a free account (launch with
    /// `-loam.debug.proHeader YES`), so it can be checked without a subscription.
    private var showsProHeader: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "loam.debug.proHeader") { return true }
        #endif
        return subscriptions.isPro
    }
}

private struct SignOutSection: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var appLock: AppLock
    @State private var showsSignOut = false
    @State private var isSigningOut = false

    var body: some View {
        Section {
            Button { showsSignOut = true } label: {
                ListRow("Sign out", symbol: "rectangle.portrait.and.arrow.right", destructive: true) {
                    if isSigningOut { ProgressView() }
                }
            }
            .disabled(isSigningOut)
            .confirmationDialog("Sign out of Loam?", isPresented: $showsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    isSigningOut = true
                    Task {
                        await authSession.signOut()
                        // The next person to sign in here starts without the lock.
                        if authSession.state == .signedOut { appLock.reset() }
                        isSigningOut = false
                    }
                }
            } message: {
                Text("You can sign back in whenever you’re ready.")
            }
        }
        .listRowCard()
    }
}

/// Nothing in the demo is worth keeping, so leaving it needs no confirmation.
private struct LeaveDemoSection: View {
    @EnvironmentObject private var authSession: AuthSession

    var body: some View {
        Section {
            Button { Task { await authSession.leaveDemo() } } label: {
                ListRow("Leave demo", symbol: "rectangle.portrait.and.arrow.right", destructive: true)
            }
        }
        .listRowCard()
    }
}

/// Its own section with a footer, so people learn the automation exists without digging.
private struct ApplePaySection: View {
    var body: some View {
        Section {
            NavigationLink { ApplePayAutomationView() } label: {
                ListRow("Auto-add Apple Pay payments", symbol: "wave.3.right")
            }
        } footer: {
            Text("Pay with Apple Pay and the expense adds itself. Set up in a minute.")
        }
        .listRowCard()
    }
}

struct ProfileView: View {
    static let avatarSize: CGFloat = 96

    @EnvironmentObject private var authSession: AuthSession

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ProfileHeader()
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                // A little more room than between the rows below, so the header stands on its own.
                .listSectionSpacing(28)

                #if DEBUG
                // First, so it is at hand while checking a build. It can clear every expense, and the demo allows no deleting.
                if !authSession.isTryingDemo {
                    Section {
                        NavigationLink {
                            ProfileDeveloperView()
                        } label: {
                            ListRow("Developer", symbol: "hammer")
                        }
                    }
                    .listRowCard()
                }
                #endif

                ProUpgradeSection()

                if authSession.deletionPending {
                    AccountDeletionSection()
                }

                Section {
                    if !authSession.isTryingDemo {
                        NavigationLink { PersonalDetailsView() } label: {
                            ListRow("Personal details", symbol: "person.text.rectangle")
                        }
                    }
                    NavigationLink { FriendsView() } label: {
                        ListRow("Friends", symbol: "person.2")
                    }
                    CategoriesRow()
                    // The demo has no plan of its own.
                    if !authSession.isTryingDemo {
                        SubscriptionRow()
                        PlanLimitsRow()
                    }
                }
                .listRowCard()

                if !authSession.isTryingDemo { ApplePaySection() }

                Section {
                    NavigationLink { AppSettingsView() } label: {
                        ListRow("Settings", symbol: "gearshape")
                    }
                    Link(destination: URL(string: "mailto:support@loamspend.com")!) {
                        ListRow("Give feedback", symbol: "star")
                    }
                    .accessibilityHint("Opens an email addressed to Loam support")
                    Link(destination: AppStoreLinks.writeReview) {
                        ListRow("Rate Loam", symbol: "heart")
                    }
                    .accessibilityHint("Opens Loam's page in the App Store to write a review")
                    Link(destination: URL(string: "mailto:kprcode@icloud.com")!) {
                        ListRow("Contact support", symbol: "envelope")
                    }
                    .accessibilityHint("Opens an email addressed to Loam support")
                    NavigationLink {
                        AboutAndLegalView()
                    } label: {
                        ListRow("About & legal", symbol: "info.circle")
                    }
                }
                .listRowCard()

                if authSession.isTryingDemo { LeaveDemoSection() } else { SignOutSection() }

                // Dev and RC builds only: which branch and commit this is, so it's clear what is installed.
                if let stamp = BuildStamp.current {
                    Section {
                    } footer: {
                        Text(verbatim: stamp.summary)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .textSelection(.enabled)
                    }
                }
            }
            .readableContentWidth()
            .listStyle(.insetGrouped)
            .contentMargins(.top, 2, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background)
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    static var version: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return String(localized: "Version \(version) (\(build))")
    }
}

#Preview {
    ProfileView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
        .environmentObject(SubscriptionStore())
        .environmentObject(AppLock())
}
