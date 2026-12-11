import SwiftUI

/// Shown once before the first sign-in: what Loam does, then the optional permissions.
struct OnboardingView: View {
    static let completedKey = "loam.onboardingCompleted"

    var onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var permissions = OnboardingPermissions()
    @State private var page: OnboardingPage = .welcome

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page != .permissions {
                    Button("Skip", action: skip)
                        .font(.body.weight(.medium))
                        .tint(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .transition(.opacity)
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 16)

            TabView(selection: $page) {
                ForEach(OnboardingPage.allCases) { item in
                    OnboardingPageView(page: item, isCurrent: item == page, permissions: permissions)
                        .tag(item)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            VStack(spacing: 24) {
                OnboardingPageIndicator(current: page)

                Button(action: advance) {
                    Text(page.actionTitle)
                        .contentTransition(.opacity)
                }
                .buttonStyle(LoamPrimaryButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .adaptiveColumn()
        }
        .background(HomeTheme.background)
        .animation(reduceMotion ? nil : .snappy, value: page)
        .task {
            OnboardingProgress.begin()
            await permissions.refresh()
        }
        .onChange(of: page) { _, newPage in OnboardingProgress.reached(newPage) }
        .onChange(of: scenePhase) { _, phase in
            // People who turned notifications on in Settings come back to a checkmark.
            if phase == .active { Task { await permissions.refresh() } }
        }
    }

    private func advance() {
        LoamFeedback.tap()
        if let next = page.next {
            page = next
        } else {
            OnboardingProgress.finished(notificationsAllowed: permissions.notifications == .allowed)
            onFinish()
        }
    }

    /// Skipping the story still lands on permissions, which people can then decline in one tap.
    private func skip() {
        LoamFeedback.tap()
        OnboardingProgress.skipped(from: page)
        page = .permissions
    }
}

#Preview {
    OnboardingView {}
}
