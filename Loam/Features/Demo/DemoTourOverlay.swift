import SwiftUI

/// Dims the app except for what the current step is about, and explains it in a bubble beside it.
struct DemoTourOverlay: View {
    let step: DemoTour.Step

    @ObservedObject private var tour = DemoTour.shared
    @EnvironmentObject private var navigator: AppNavigator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The step whose target had its chance to appear; its bubble then shows even without one.
    @State private var waitedFor: DemoTour.Step?
    @AccessibilityFocusState private var focusesBubble: Bool

    private static let gap: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let screen = CGSize(
                width: geometry.size.width + insets.leading + insets.trailing,
                height: geometry.size.height + insets.top + insets.bottom
            )
            let target = target(in: geometry)
            ZStack {
                DimmedCutout(hole: target ?? CGRect(x: screen.width / 2, y: screen.height / 2, width: 0, height: 0), isRound: step == .addExpense)
                    .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                    // Taps belong to the bubble while the tour runs.
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)
                if target != nil || waitedFor == step {
                    ZStack {
                        if let target { pointer(to: target, isBelow: target.midY < screen.height / 2) }
                        placedBubble(target: target, size: screen, safeArea: insets)
                    }
                    .id(step)
                    .transition(.opacity)
                }
            }
            .ignoresSafeArea()
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: tour.frames[step])
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: waitedFor)
        .task(id: step) { await waitForTarget() }
    }

    /// The lit area in the overlay's own coordinates, which start at the window's top edge.
    private func target(in geometry: GeometryProxy) -> CGRect? {
        guard let frame = tour.frames[step] else { return nil }
        let origin = geometry.frame(in: .global).origin
        return frame
            .offsetBy(dx: geometry.safeAreaInsets.leading - origin.x, dy: geometry.safeAreaInsets.top - origin.y)
            .insetBy(dx: step.sideInset, dy: 0)
    }

    private func waitForTarget() async {
        navigator.pendingScreen = step.screen
        // Another tab needs a moment to load its rows, and the tab bar to settle.
        for _ in 0..<15 where tour.frames[step] == nil {
            if step == .addExpense { tour.findAddExpenseTab() }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
        }
        waitedFor = step
        focusesBubble = true
    }

    /// Under the target when it is in the upper half, above it otherwise, and centred without one.
    private func placedBubble(target: CGRect?, size: CGSize, safeArea: EdgeInsets) -> some View {
        let isBelow = target.map { $0.midY < size.height / 2 } ?? false
        let alignment: Alignment = target == nil ? .center : isBelow ? .top : .bottom
        return bubble
            .padding(.horizontal, 16)
            .adaptiveColumn(maxWidth: 440)
            .frame(maxHeight: .infinity, alignment: alignment)
            .padding(.top, isBelow ? (target?.maxY ?? 0) + Self.gap : safeArea.top)
            .padding(.bottom, target == nil || isBelow ? safeArea.bottom : size.height - (target?.minY ?? 0) + Self.gap)
    }

    /// Joins the bubble to what it is about.
    private func pointer(to target: CGRect, isBelow: Bool) -> some View {
        let size = CGSize(width: 20, height: 9)
        // A hair into the bubble, so no line shows between them.
        let distance = Self.gap - size.height / 2 + 0.5
        return BubblePointer()
            .fill(HomeTheme.surface)
            .rotationEffect(.degrees(isBelow ? 0 : 180))
            .frame(width: size.width, height: size.height)
            .position(x: target.midX, y: isBelow ? target.maxY + distance : target.minY - distance)
            .accessibilityHidden(true)
    }

    private var bubble: some View {
        // Scrolls only when large text doesn't fit beside the target.
        ViewThatFits(in: .vertical) {
            bubbleContent
            ScrollView { bubbleContent }
        }
        .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: HomeTheme.listCardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, end)
    }

    private var bubbleContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(step.title)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .foregroundStyle(HomeTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focusesBubble)
                    Button(action: end) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HomeTheme.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("End tour")
                    // A full-size tap area that doesn't push the text around.
                    .padding(-14)
                }
                Text(step.message)
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("\(step.rawValue + 1) of \(DemoTour.Step.allCases.count)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.secondary)
                Spacer(minLength: 12)
                Button(action: advance) {
                    Text(step.next == nil ? "Start exploring" : "Next")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(HomeTheme.accentFill)
            }
        }
        .padding(18)
    }

    private func advance() {
        LoamFeedback.tap()
        guard step.next != nil else { return close() }
        tour.advance()
    }

    private func end() {
        LoamFeedback.tap()
        close()
    }

    private func close() {
        navigator.pendingScreen = .expenses
        withAnimation(.easeOut(duration: 0.2)) { tour.end() }
    }
}

/// A triangle pointing up.
private struct BubblePointer: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// The whole screen with a rounded hole in it. Fill it with the even-odd rule.
private struct DimmedCutout: Shape {
    var hole: CGRect
    /// The Add button is a circle; everything else has a card's corners.
    var isRound: Bool

    var animatableData: CGRect.AnimatableData {
        get { hole.animatableData }
        set { hole.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let roundest = min(hole.width, hole.height) / 2
        let radius = isRound ? roundest : min(HomeTheme.listCardRadius, roundest)
        path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius), style: isRound ? .circular : .continuous)
        return path
    }
}
