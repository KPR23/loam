import SwiftUI

/// The app while someone tries it without an account: a bar that says so, and the tour on top.
struct DemoContainer<Content: View>: View {
    @ViewBuilder let content: Content

    @ObservedObject private var tour = DemoTour.shared

    var body: some View {
        VStack(spacing: 0) {
            DemoBar()
                .demoTourTarget(.account)
            content
        }
        .accessibilityHidden(tour.step != nil)
        .overlay {
            if let step = tour.step {
                DemoTourOverlay(step: step)
                    .transition(.opacity)
            }
        }
        .onDisappear { tour.end() }
    }
}

/// Says this is the demo and leads to an account. The whole strip is the button, and its color runs up
/// behind the status bar. The color stays the same whatever the accent, since most accents are too pale
/// to read on a tint of themselves.
private struct DemoBar: View {
    @State private var showsSignUp = false
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    /// The housing category's indigo, and the system blue in dark mode, where indigo is too dark. With
    /// these tints the text has a contrast of at least 4.5.
    private var color: Color { isDark ? .blue : Color(hex: "3D47E0") ?? .indigo }
    private var tint: Color { color.opacity(isDark ? 0.10 : 0.13) }

    var body: some View {
        Button {
            LoamFeedback.tap()
            showsSignUp = true
        } label: {
            HStack(spacing: 8) {
                Text("Demo with sample data")
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text("Create account").fontWeight(.semibold)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                }
            }
            .font(.subheadline)
            .foregroundStyle(color)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Create account")
        .accessibilityValue("Demo with sample data")
        .background(tint.ignoresSafeArea(edges: .top))
        .background(HomeTheme.background.ignoresSafeArea(edges: .top))
        .sheet(isPresented: $showsSignUp) { DemoSignUpSheet() }
    }
}
