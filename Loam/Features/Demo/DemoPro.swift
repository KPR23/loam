import SwiftUI

/// Marks a Loam Pro feature that works in the demo.
struct DemoProBadge: View {
    var body: some View {
        ProBadge()
            .accessibilityLabel("Part of Loam Pro, free in the demo")
    }
}

/// What the demo unlocks and what it takes once there is an account.
struct DemoProSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showsSignUp = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 10) {
                        ProEmblem()
                            .padding(.bottom, 14)
                        Text("Loam Pro")
                            .font(.system(.largeTitle, design: .rounded).bold())
                            .foregroundStyle(HomeTheme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text("Try whatever is marked PRO right here. Connecting with friends takes an account, where Loam is free and Pro is an optional subscription.")
                            .font(.body)
                            .foregroundStyle(HomeTheme.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ProComparisonCard()
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .adaptiveColumn()
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button {
                    LoamFeedback.tap()
                    showsSignUp = true
                } label: {
                    Text("Create account")
                }
                .buttonStyle(.loamPrimary)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .adaptiveColumn()
                .background(HomeTheme.background)
            }
            .background(HomeTheme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SheetCloseButton { dismiss() } }
            }
        }
        .sheet(isPresented: $showsSignUp) { DemoSignUpSheet() }
    }
}

extension View {
    /// In the demo, says under the field that it is paid.
    func demoProNote() -> some View { modifier(DemoProNote()) }
}

private struct DemoProNote: ViewModifier {
    @EnvironmentObject private var authSession: AuthSession

    func body(content: Content) -> some View {
        if authSession.isTryingDemo {
            content.fieldNote("Repeating expenses and notes belong to the paid Loam Pro plan. In the demo you can try them for free.")
        } else {
            content
        }
    }
}
