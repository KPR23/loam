import SwiftUI

struct OnboardingPageView: View {
    var page: OnboardingPage
    var isCurrent: Bool

    var body: some View {
        // Centered on tall phones; scrolls instead of clipping at large text sizes.
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 32) {
                    switch page {
                    case .welcome:
                        if let video = LoamVideo.onboardingPreview {
                            LoopingVideoView(url: video, isPlaying: isCurrent)
                                .aspectRatio(9 / 19.5, contentMode: .fit)
                                .frame(maxHeight: 420)
                                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                                .accessibilityHidden(true)
                        } else {
                            LoamArcMark()
                        }
                        OnboardingPageHeader(page: page)
                    case .month:
                        OnboardingMonthPreview(isCurrent: isCurrent)
                        OnboardingPageHeader(page: page)
                    case .split:
                        OnboardingSplitPreview(isCurrent: isCurrent)
                        OnboardingPageHeader(page: page)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                // A phone-width column on wide windows (iPad, iPhone Duo's inner display), centred.
                .adaptiveColumn()
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
    }
}

#Preview {
    OnboardingPageView(page: .split, isCurrent: true)
        .background(HomeTheme.background)
}
