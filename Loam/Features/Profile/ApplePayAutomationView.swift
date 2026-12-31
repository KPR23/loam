import SwiftUI
import UIKit

/// Introduces the Apple Pay automation in two short pages, then shows how to set it up. iOS
/// doesn't let an app create a personal automation itself, so the setup screen takes the user to
/// Shortcuts with as few steps as each iOS version and build allows.
struct ApplePayAutomationView: View {
    @State private var page = 0
    @State private var showsSetup = false
    /// Coming back from the setup steps shows the intro again; count it once.
    @State private var reportedView = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ApplePayIntroPage(
                    title: "Pay with Apple Pay.\nLoam adds the expense automatically.",
                    subtitle: "Each card payment becomes an expense by itself, with the category already picked."
                ) {
                    ApplePayIntroHero()
                }
                .tag(0)

                ApplePayIntroPage(
                    title: "Apple's Shortcuts app passes each payment to Loam",
                    subtitle: "You set it up once. Loam only sees the amount and the shop, never your card."
                ) {
                    ApplePayFlowIllustration()
                }
                .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.snappy, value: page)

            ApplePayPageDots(count: 2, current: page)
                .padding(.bottom, 16)

            ApplePayPrimaryButton(page == 0 ? "Next" : "Set it up") {
                if page == 0 {
                    page = 1
                } else {
                    showsSetup = true
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Apple Pay")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .navigationDestination(isPresented: $showsSetup) {
            ApplePaySetupView()
        }
        .onAppear {
            guard !reportedView else { return }
            reportedView = true
            Telemetry.capture(.applePayIntroViewed)
        }
    }
}

private struct ApplePayIntroPage<Art: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder let art: () -> Art

    var body: some View {
        // Scrolls only when the text is too large to fit, such as at accessibility sizes.
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    Text(title)
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .foregroundStyle(HomeTheme.text)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(HomeTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 16)
                    art()
                    Spacer(minLength: 16)
                }
                .padding(.horizontal, 24)
                .frame(minHeight: proxy.size.height)
            }
            .readableContentWidth()
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct ApplePayPrimaryButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            // Drawn by hand to match the rest of Loam's prominent buttons.
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(HomeTheme.accentFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ApplePayPageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? HomeTheme.text : HomeTheme.tertiary)
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }
}
