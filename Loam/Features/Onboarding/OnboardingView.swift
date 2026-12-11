import SwiftUI

/// Shown once before the first sign-in: what Loam does in three short pages. Notifications are asked
/// for later, in context, once there's something to be notified about.
struct OnboardingView: View {
    static let completedKey = "loam.onboardingCompleted"

    var onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: OnboardingPage = .welcome

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page.next != nil {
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
                    OnboardingPageView(page: item, isCurrent: item == page)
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
            OnboardingProgress.reached(.welcome)
        }
        .onChange(of: page) { _, newPage in OnboardingProgress.reached(newPage) }
    }

    private func advance() {
        LoamFeedback.tap()
        if let next = page.next {
            page = next
        } else {
            OnboardingProgress.finished()
            onFinish()
        }
    }

    private func skip() {
        LoamFeedback.tap()
        OnboardingProgress.skipped(from: page)
        OnboardingProgress.finished()
        onFinish()
    }
}

#Preview {
    OnboardingView {}
}
