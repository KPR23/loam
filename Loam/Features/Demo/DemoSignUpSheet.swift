import SwiftUI

/// The way from the demo to an account, also shown in place of what needs one, such as real friends.
struct DemoSignUpSheet: View {
    @EnvironmentObject private var authSession: AuthSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Text("Create your account")
                            .font(.system(.title2, design: .rounded).bold())
                            .foregroundStyle(HomeTheme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text("Start with an empty month and your own friends. The sample data and anything you added to the demo will be removed.")
                            .font(.body)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 12) {
                        AppleSignInButton()
                        Button {
                            LoamFeedback.tap()
                            Task { await authSession.leaveDemo() }
                        } label: {
                            Text("Leave demo")
                        }
                        .buttonStyle(LoamSecondaryButtonStyle())
                    }

                    Text("Loam is free. What was marked PRO in the demo comes with a Loam Pro subscription.")
                        .font(.footnote)
                        .foregroundStyle(HomeTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    SignInLegalNotice()
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .adaptiveColumn()
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(HomeTheme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SheetCloseButton { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
