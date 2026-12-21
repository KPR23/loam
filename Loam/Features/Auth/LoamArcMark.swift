import SwiftUI

/// The wordmark over the Afterglow wave, so the first screens look like the product rather than a
/// separate brand. The wave fades in once; with Reduce Motion it's simply there.
struct LoamArcMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var wordSize: CGFloat = 48
    @State private var isLit = false

    private static let shares = [
        WaveShare(id: "personal", amount: 3, color: Aurora.personal),
        WaveShare(id: "split", amount: 2, color: Aurora.split)
    ]

    var body: some View {
        VStack(spacing: 0) {
            Text("Loam")
                .font(.system(size: wordSize, weight: .bold))
                .foregroundStyle(HomeTheme.text)
            AfterglowWave(shares: Self.shares)
                .frame(height: 170)
                .padding(.horizontal, -20)
                .opacity(isLit ? 1 : 0)
        }
        .frame(height: 240)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loam")
        .accessibilityAddTraits(.isHeader)
        .task {
            guard !isLit else { return }
            guard !reduceMotion else { isLit = true; return }
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(.easeOut(duration: 1.1)) { isLit = true }
        }
    }
}

#Preview {
    LoamArcMark()
        .padding(20)
        .background(Aurora.night)
}
