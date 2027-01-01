import SwiftUI

/// Plays after a purchase: the PRO mark stamps the comparison card, the Free column drops off it, and the
/// dots knocked loose settle into Loam's arc. A tap skips it. Reduce Motion gets the end state, faded in.
struct ProCelebration: View {
    var onFinish: () -> Void

    private enum Stage: Int, Comparable {
        case hidden, raised, stamped, settled

        static func < (lhs: Stage, rhs: Stage) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage = Stage.hidden
    @State private var isFinished = false

    private static let arcHeight: CGFloat = 210
    private static let spacing: CGFloat = 28

    var body: some View {
        VStack(spacing: Self.spacing) {
            arc
                .frame(height: Self.arcHeight)
                .zIndex(1)

            ProComparisonCard(isUnlocked: stage >= .stamped)
                .overlay(alignment: .topTrailing) { stamp }
                // The card gives under the stamp.
                .keyframeAnimator(initialValue: 1.0, trigger: stage >= .stamped) { card, scale in
                    card.scaleEffect(reduceMotion ? 1 : scale)
                } keyframes: { _ in
                    CubicKeyframe(0.93, duration: 0.09)
                    SpringKeyframe(1, duration: 0.5, spring: .bouncy)
                }
        }
        .padding(.horizontal, 24)
        .adaptiveColumn()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HomeTheme.background.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture(perform: finish)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Welcome to Loam Pro")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, finish)
        .task { await play() }
    }

    private var stamp: some View {
        // Reduce Motion never lifts it, so it only fades in, already in place.
        let raised = !reduceMotion && stage < .stamped
        return ProMark(height: 44)
            .shadow(color: .black.opacity(raised ? 0.22 : 0.1), radius: raised ? 24 : 4, y: raised ? 30 : 3)
            .scaleEffect(raised ? 2.4 : 1)
            .rotationEffect(.degrees(raised ? -16 : 9))
            .offset(x: raised ? -100 : 14, y: raised ? -130 : -22)
            .opacity(stage == .hidden ? 0 : 1)
            .accessibilityHidden(true)
    }

    /// The dots fly from under the stamp to their places on the arc, left horn first.
    private var arc: some View {
        GeometryReader { geometry in
            let layout = BudgetArcLayout.dots
            let tiles = layout.makeTiles(in: geometry.size)
            let impact = CGPoint(x: geometry.size.width - 36, y: geometry.size.height + Self.spacing)
            let colors = ExpenseCategory.allCases.filter { $0 != .other }.map(\.defaultColor)
            let isFlying = stage >= .stamped

            ZStack {
                ForEach(Array(tiles.enumerated()), id: \.offset) { index, tile in
                    Circle()
                        .fill(colors[index * colors.count / tiles.count])
                        .frame(width: tile.size, height: tile.size)
                        .scaleEffect(isFlying || reduceMotion ? 1 : 0.2)
                        .position(isFlying || reduceMotion ? tile.point : impact)
                        .opacity(isFlying ? 1 : 0)
                        .animation(
                            reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.75, bounce: 0.28)
                                .delay(Double(tiles.count - index) * 0.008),
                            value: isFlying
                        )
                }

                Text("Welcome to Loam Pro")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(HomeTheme.text)
                    .multilineTextAlignment(.center)
                    .frame(width: layout.labelMaxWidth(in: geometry.size))
                    .opacity(stage == .settled ? 1 : 0)
                    .offset(y: stage == .settled || reduceMotion ? 0 : 10)
                    .position(layout.labelAnchor(in: geometry.size))
            }
        }
    }

    private func play() async {
        guard !reduceMotion else {
            withAnimation(.easeInOut(duration: 0.3)) { stage = .settled }
            LoamFeedback.success()
            if await pause(.seconds(2)) { finish() }
            return
        }
        guard await pause(.milliseconds(200)) else { return }
        withAnimation(.spring(duration: 0.45, bounce: 0.3)) { stage = .raised }
        guard await pause(.milliseconds(550)) else { return }
        withAnimation(.easeIn(duration: 0.16)) { stage = .stamped }
        guard await pause(.milliseconds(160)) else { return }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        // One soft tick per row as the Free column comes off.
        for _ in 0..<5 {
            guard await pause(.milliseconds(90)) else { return }
            LoamFeedback.tap()
        }
        guard await pause(.milliseconds(250)) else { return }
        withAnimation(.smooth(duration: 0.4)) { stage = .settled }
        LoamFeedback.success()
        if await pause(.seconds(1.8)) { finish() }
    }

    /// False once the animation was skipped or its sheet went away, so nothing more moves or taps. A view
    /// that disappears without either still has to finish: the purchase waits for it.
    private func pause(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
        } catch {
            finish()
        }
        return !isFinished
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        onFinish()
    }
}

#Preview {
    ProCelebration {}
}
