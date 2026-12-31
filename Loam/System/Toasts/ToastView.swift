import SwiftUI
import UIKit

/// What a toast has to stay clear of in one app window: the sheet or dialog on top, and the bars at the bottom of it.
/// Read from UIKit whenever the toast lays out, since SwiftUI doesn't say what else is presented.
@MainActor
final class ToastSurroundings: ObservableObject {
    struct Reading {
        /// The bar at the bottom of the front screen, in window coordinates.
        var bar: CGRect?
        /// Whether that bar slid into the minimized tab bar.
        var isBarInTabBar = false
        /// Whether a sheet or a full-screen cover hides the tab bar.
        var isOverSheet = false
        /// A system dialog in front of that screen, in window coordinates.
        var dialog: CGRect?
        /// The window's bottom edge, and how much of it the home indicator takes.
        var windowBottom: CGFloat = 0
        var bottomSafeArea: CGFloat = 0
    }

    weak var appWindow: UIWindow?
    private let bars = NSMapTable<NSUUID, UIView>.strongToWeakObjects()
    /// In the order they appeared. Published, so a toast moves as soon as the tab bar minimizes under it.
    @Published private var shownBars: [(id: UUID, isInTabBar: Bool)] = []

    func attach(_ view: UIView, as id: UUID) {
        bars.setObject(view, forKey: id as NSUUID)
    }

    /// A bar rebuilt for another window width can appear before the old one leaves, so each hides only itself.
    func setBar(_ id: UUID, isShown: Bool, isInTabBar: Bool = false) {
        var bars = shownBars.filter { $0.id != id }
        if isShown { bars.append((id, isInTabBar)) }
        shownBars = bars
    }

    func read() -> Reading {
        guard let appWindow, let root = appWindow.rootViewController else { return Reading() }
        var reading = Reading(windowBottom: appWindow.bounds.maxY, bottomSafeArea: appWindow.safeAreaInsets.bottom)
        var front = root
        var next = root.presentedViewController
        while let controller = next, !controller.isBeingDismissed {
            if controller is UIAlertController {
                reading.dialog = controller.view.convert(controller.view.bounds, to: nil)
            } else if controller.modalPresentationStyle != .popover, !(controller is UISearchController) {
                front = controller
                reading.isOverSheet = true
                reading.dialog = nil
            }
            next = controller.presentedViewController
        }
        // A bar under the sheet doesn't count.
        for shown in shownBars.reversed() {
            guard let bar = bars.object(forKey: shown.id as NSUUID), bar.window === appWindow,
                  !reading.isOverSheet || bar.isDescendant(of: front.view) else { continue }
            reading.bar = bar.convert(bar.bounds, to: nil)
            reading.isBarInTabBar = shown.isInTabBar
            break
        }
        return reading
    }
}

private struct ToastSurroundingsKey: EnvironmentKey {
    static let defaultValue: ToastSurroundings? = nil
}

private extension EnvironmentValues {
    var toastSurroundings: ToastSurroundings? {
        get { self[ToastSurroundingsKey.self] }
        set { self[ToastSurroundingsKey.self] = newValue }
    }
}

/// Shows toasts over one app window and lets the bars in it say where they are.
struct ToastHost: ViewModifier {
    let center: ToastCenter
    let colorScheme: ColorScheme?
    let tint: Color
    @State private var surroundings = ToastSurroundings()

    func body(content: Content) -> some View {
        content
            .environment(\.toastSurroundings, surroundings)
            .background(
                ToastWindowInstaller(center: center, surroundings: surroundings) { onFrameChange in
                    ToastOverlay(center: center, surroundings: surroundings, onFrameChange: onFrameChange)
                        .preferredColorScheme(colorScheme)
                        .tint(tint)
                }
            )
    }
}

private struct ToastBarReporter: ViewModifier {
    let isInTabBar: Bool
    @Environment(\.toastSurroundings) private var surroundings
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .background {
                if let surroundings { ToastBarMarker(surroundings: surroundings, id: id) }
            }
            .onAppear { surroundings?.setBar(id, isShown: true, isInTabBar: isInTabBar) }
            .onChange(of: isInTabBar) { _, isInTabBar in surroundings?.setBar(id, isShown: true, isInTabBar: isInTabBar) }
            .onDisappear { surroundings?.setBar(id, isShown: false) }
    }
}

/// An empty view as large as the bar, which tells where the bar is and which sheet it belongs to.
private struct ToastBarMarker: UIViewRepresentable {
    let surroundings: ToastSurroundings
    let id: UUID

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        surroundings.attach(uiView, as: id)
    }
}

extension View {
    /// Toasts show above this bar while it's on screen. For bars at the bottom of a sheet, and for the Ask Loam bar,
    /// whose place they take instead. `isInTabBar` is for a bar that slid into the minimized tab bar.
    func keepsToastsAbove(isInTabBar: Bool = false) -> some View {
        modifier(ToastBarReporter(isInTabBar: isInTabBar))
    }
}

/// Where the toast sits above the bottom edge.
@MainActor
enum ToastPlacement {
    /// The window has no tab bar of its own, so this clears the app's.
    static let tabBarClearance: CGFloat = 64
    /// The minimized tab bar reaches this far above the safe area, which is less than the full one.
    private static let minimizedTabBarHeight: CGFloat = 42
    private static let gap: CGFloat = 8
    /// The system draws the Ask Loam bar this tall around content that can be shorter.
    private static let barHeight: CGFloat = 48
    /// The widest bar a toast covers from side to side. A wider one, on an iPad, stays in view under it.
    private static let widestCoveredBar: CGFloat = 480
    /// The least space under a toast over a sheet, the same as at its sides.
    private static let sheetMargin: CGFloat = 20
    /// A one-line toast, until the real one is measured.
    nonisolated static let usualToastHeight: CGFloat = 56

    /// The space under the toast, measured up from the bottom of `area`: the window without its safe areas and keyboard.
    static func bottomPadding(
        in area: CGRect,
        around surroundings: ToastSurroundings.Reading,
        toastHeight: CGFloat = usualToastHeight
    ) -> CGFloat {
        let resting = surroundings.isOverSheet
            ? sheetPadding(in: area, around: surroundings, toastHeight: toastHeight)
            : tabPadding(in: area, around: surroundings)
        return clearing(surroundings.dialog, from: resting, in: area, toastHeight: toastHeight)
    }

    private static func tabPadding(in area: CGRect, around surroundings: ToastSurroundings.Reading) -> CGFloat {
        // The system can report the bar where it was before it slid in, so its frame doesn't count here.
        if surroundings.isBarInTabBar { return minimizedTabBarHeight + gap }
        // A frame outside the lower half is from a bar that isn't laid out yet, one below `area` is behind the keyboard.
        guard let bar = surroundings.bar, bar.midY > area.midY, bar.midY < area.maxY else { return tabBarClearance }
        // A one-line toast lies centered on the bar, and a taller one grows up from there.
        if takesPlaceOfBar(surroundings) { return area.maxY - bar.midY - usualToastHeight / 2 }
        let barTop = min(bar.minY, bar.midY - barHeight / 2)
        return max(tabBarClearance, area.maxY - barTop + gap)
    }

    /// Whether a toast covers the Ask Loam bar rather than add a third row above it and the tab bar. Inside the
    /// minimized tab bar there is no room for a toast, so there it goes above.
    static func takesPlaceOfBar(_ surroundings: ToastSurroundings.Reading) -> Bool {
        guard let bar = surroundings.bar else { return false }
        return !surroundings.isOverSheet && !surroundings.isBarInTabBar && bar.width <= widestCoveredBar
    }

    /// No tab bar to clear here, so the toast goes down to the edge.
    private static func sheetPadding(in area: CGRect, around surroundings: ToastSurroundings.Reading, toastHeight: CGFloat) -> CGFloat {
        let isKeyboardShown = area.maxY < surroundings.windowBottom - surroundings.bottomSafeArea - 1
        let resting = isKeyboardShown
            ? FloatingKeyboardButton.keyboardGap + FloatingKeyboardButton.size + gap
            : max(gap, sheetMargin - surroundings.bottomSafeArea)
        return clearing(surroundings.bar, from: resting, in: area, toastHeight: toastHeight)
    }

    /// Raises the toast over something that is in its way, as long as it fits on screen there.
    private static func clearing(_ obstacle: CGRect?, from padding: CGFloat, in area: CGRect, toastHeight: CGFloat) -> CGFloat {
        guard let obstacle, obstacle.maxY > area.maxY - padding - toastHeight else { return padding }
        let raised = area.maxY - obstacle.minY + gap
        return raised + toastHeight <= area.height ? max(padding, raised) : padding
    }
}

/// The toast card near the bottom edge.
struct ToastOverlay: View {
    @ObservedObject var center: ToastCenter
    @ObservedObject var surroundings: ToastSurroundings
    /// Reports each card's frame in window coordinates, or nil once it's gone,
    /// so touches elsewhere pass through.
    let onFrameChange: (Toast.ID, CGRect?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Large text and an action under it make the card several times taller.
    @State private var toastHeight = ToastPlacement.usualToastHeight

    var body: some View {
        GeometryReader { proxy in
            // Looks again while a toast is up, so it moves when a sheet under it opens or closes. The reading happens
            // right here: SwiftUI can skip a nested closure that doesn't use the timeline's date.
            TimelineView(.animation(minimumInterval: 0.1, paused: center.visible == nil)) { _ in
                let reading = surroundings.read()
                toasts(
                    bottomPadding: ToastPlacement.bottomPadding(
                        in: proxy.frame(in: .global), around: reading, toastHeight: toastHeight
                    ),
                    takesPlaceOfBar: ToastPlacement.takesPlaceOfBar(reading)
                )
            }
        }
    }

    private func toasts(bottomPadding: CGFloat, takesPlaceOfBar: Bool) -> some View {
        VStack {
            Spacer(minLength: 0)
            // Stacked, so a replaced card leaves in place while the next one arrives over it.
            ZStack(alignment: .bottom) {
                if let toast = center.visible {
                    ToastCard(
                        toast: toast,
                        shownAt: center.shownAt,
                        duration: center.currentDuration
                    ) {
                        center.performAction(of: toast.id)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { toastHeight = $0 }
                    .modifier(ToastSwipe { center.dismiss(toast.id) })
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { onFrameChange(toast.id, proxy.frame(in: .global)) }
                                .onChange(of: proxy.frame(in: .global)) { _, frame in onFrameChange(toast.id, frame) }
                        }
                    )
                    // A replaced card can leave after the next one arrives, so each clears only its own frame.
                    .onDisappear { onFrameChange(toast.id, nil) }
                    .id(toast.id)
                    .transition(reduceMotion ? Self.fade : takesPlaceOfBar ? Self.coverAndReveal : Self.growAndDissolve)
                }
            }
        }
        // As wide as the tab bar and the Ask Loam bar.
        .padding(.horizontal, 20)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0.22), value: center.visible?.id)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: bottomPadding)
    }

    /// Over the Ask Loam bar it keeps its size, or the bar would stick out around it. It blurs into the bar and back.
    private static let coverAndReveal = AnyTransition.asymmetric(
        insertion: .modifier(active: ToastMotion(blur: 6), identity: ToastMotion())
            .combined(with: .opacity)
            .animation(.easeOut(duration: 0.25)),
        removal: .modifier(active: ToastMotion(blur: 8), identity: ToastMotion())
            .combined(with: .opacity)
            .animation(.easeInOut(duration: 0.4))
    )

    /// Grows in place with a little settle, and shrinks away in place. It never moves down, over what is under it.
    private static let growAndDissolve = AnyTransition.asymmetric(
        insertion: .modifier(active: ToastMotion(scale: 0.85), identity: ToastMotion())
            .animation(.spring(duration: 0.45, bounce: 0.25))
            .combined(with: .opacity.animation(.easeOut(duration: 0.2))),
        // It fades later than it shrinks, or the movement would be over before anyone sees it.
        removal: .modifier(active: ToastMotion(scale: 0.8, blur: 8), identity: ToastMotion())
            .animation(.smooth(duration: 0.4))
            .combined(with: .opacity.animation(.easeIn(duration: 0.3)))
    )

    /// Reduce Motion: no movement, only a short cross-fade.
    private static let fade = AnyTransition.opacity.animation(.easeInOut(duration: 0.2))
}

/// Swipe down to dismiss. No tap-to-dismiss: on the card it took taps meant for Undo.
/// The offset belongs to one toast, so a swiped card leaves from under the finger instead of jumping back first.
private struct ToastSwipe: ViewModifier {
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(y: max(dragOffset, 0) + min(dragOffset, 0) * 0.15)
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { dragOffset = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height > 24 || value.predictedEndTranslation.height > 60 {
                            onDismiss()
                        } else {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.2)) { dragOffset = 0 }
                        }
                    }
            )
    }
}

/// How far the card is from its resting look at the hidden end of a transition.
private struct ToastMotion: ViewModifier {
    var scale: CGFloat = 1
    var blur: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .blur(radius: blur)
    }
}

struct ToastCard: View {
    let toast: Toast
    let shownAt: Date
    let duration: TimeInterval
    let onAction: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var scaledIconSize: CGFloat = 36

    /// The gap around the icon: the same on its left, top and bottom.
    private let inset: CGFloat = 10

    private var isDark: Bool { colorScheme == .dark }

    private var iconSize: CGFloat { min(scaledIconSize, 56) }

    /// Concentric with the round icon: a capsule while the text fits beside it, and the same corners when it's taller.
    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: iconSize / 2 + inset, style: .continuous) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Large text: the message gets the full width and the action sits under it.
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        icon
                        message
                    }
                    actionButton
                }
            } else {
                HStack(spacing: 12) {
                    icon
                    message
                    actionButton
                }
            }
        }
        .padding(.leading, inset)
        // With an action, its button mirrors the icon: the same gap to the right edge as the icon's to the left.
        .padding(.trailing, toast.action == nil ? 20 : inset)
        .padding(.vertical, inset)
        .modifier(ToastSurface(shape: card, isDark: isDark))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(toast.message)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityActions {
            if let action = toast.action {
                Button(action.title, action: onAction)
            }
        }
    }

    private var icon: some View {
        Group {
            if toast.style == .progress {
                ProgressView()
                    .tint(toast.style.tint)
            } else {
                Image(systemName: toast.style.symbolName)
                    .font(.system(size: iconSize * 0.44, weight: .semibold))
                    .foregroundStyle(toast.style.tint)
            }
        }
            .frame(width: iconSize, height: iconSize)
            .background(toast.style.tint.opacity(isDark ? 0.22 : 0.14), in: Circle())
            .accessibilityHidden(true)
    }

    private var message: some View {
        Text(toast.message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HomeTheme.text)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var actionButton: some View {
        if let action = toast.action {
            Button(action: onAction) {
                HStack(spacing: 8) {
                    if toast.onExpire != nil {
                        ToastCountdown(shownAt: shownAt, duration: duration)
                    }
                    Text(action.title)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(HomeTheme.accent)
                .padding(.horizontal, 14)
                // As tall as the icon, so the two ends of the toast match.
                .frame(height: iconSize)
                .background(HomeTheme.accent.opacity(isDark ? 0.22 : 0.12), in: Capsule())
                // The tap area reaches past the button to 44 points.
                .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(LoamPressStyle())
        }
    }
}

/// White in light mode and a step lighter than cards in dark mode, with an outline and a shadow: a toast often lies
/// on cards of its own color, which would otherwise run into it.
private struct ToastSurface: ViewModifier {
    let shape: RoundedRectangle
    let isDark: Bool

    private var fill: Color { isDark ? Color(UIColor(hex: 0x3A3D46)) : .white }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(fill)
                    .shadow(color: .black.opacity(isDark ? 0.3 : 0.08), radius: 3, y: 1)
                    .shadow(color: .black.opacity(isDark ? 0.5 : 0.2), radius: 20, y: 8)
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(isDark ? 0.16 : 0.08), lineWidth: 1))
    }
}

/// A ring that empties while the change can still be undone.
private struct ToastCountdown: View {
    let shownAt: Date
    let duration: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let elapsed = context.date.timeIntervalSince(shownAt)
            let remaining = max(0, 1 - elapsed / max(duration, 0.1))
            ZStack {
                Circle()
                    .stroke(HomeTheme.accent.opacity(0.25), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: remaining)
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
        }
        .accessibilityHidden(true)
    }
}

extension Toast.Style {
    var symbolName: String {
        switch self {
        case .success: "checkmark"
        case .error: "exclamationmark"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info"
        case .progress: "arrow.triangle.2.circlepath"
        }
    }

    var tint: Color {
        switch self {
        case .success: .green
        case .error: .red
        case .warning: .orange
        case .info, .progress: HomeTheme.accent
        }
    }
}

/// Shows toasts in a window above the app, so they appear over sheets and alerts too.
/// Below the lock screen, which covers everything.
struct ToastWindowInstaller<Content: View>: UIViewRepresentable {
    @ObservedObject var center: ToastCenter
    let surroundings: ToastSurroundings
    @ViewBuilder let content: (_ onFrameChange: @escaping (Toast.ID, CGRect?) -> Void) -> Content

    func makeUIView(context: Context) -> ToastAnchorView<Content> {
        ToastAnchorView(surroundings: surroundings, makeContent: content)
    }

    func updateUIView(_ uiView: ToastAnchorView<Content>, context: Context) {
        uiView.update(visibleToast: center.visible?.id, makeContent: content)
    }

    static func dismantleUIView(_ uiView: ToastAnchorView<Content>, coordinator: ()) {
        uiView.tearDown()
    }
}

final class ToastAnchorView<Content: View>: UIView {
    private var toastWindow: ToastWindow?
    private var host: UIHostingController<Content>?
    private var makeContent: (_ onFrameChange: @escaping (Toast.ID, CGRect?) -> Void) -> Content
    private var hideWork: DispatchWorkItem?
    private let surroundings: ToastSurroundings

    init(surroundings: ToastSurroundings, makeContent: @escaping (_ onFrameChange: @escaping (Toast.ID, CGRect?) -> Void) -> Content) {
        self.surroundings = surroundings
        self.makeContent = makeContent
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window { surroundings.appWindow = window }
        installIfNeeded()
    }

    func update(visibleToast: Toast.ID?, makeContent: @escaping (_ onFrameChange: @escaping (Toast.ID, CGRect?) -> Void) -> Content) {
        self.makeContent = makeContent
        installIfNeeded()
        host?.rootView = content()
        guard let toastWindow else { return }
        hideWork?.cancel()
        toastWindow.visibleToast = visibleToast
        if visibleToast != nil {
            toastWindow.isHidden = false
        } else {
            // Kept up until the slide-out animation finishes.
            let work = DispatchWorkItem { [weak toastWindow] in
                toastWindow?.isHidden = true
                toastWindow?.toastFrames = [:]
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    func tearDown() {
        hideWork?.cancel()
        toastWindow?.isHidden = true
        toastWindow = nil
        host = nil
    }

    private func content() -> Content {
        makeContent { [weak self] id, frame in self?.toastWindow?.toastFrames[id] = frame }
    }

    private func installIfNeeded() {
        guard toastWindow == nil, let scene = window?.windowScene else { return }
        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        let toastWindow = ToastWindow(windowScene: scene)
        // Above sheets and alerts, below the lock screen at `.alert + 1`.
        toastWindow.windowLevel = .alert
        toastWindow.backgroundColor = .clear
        toastWindow.rootViewController = host
        toastWindow.isHidden = true
        self.host = host
        self.toastWindow = toastWindow
    }
}

/// Takes touches only on the toast itself; everything else reaches the app below.
/// Never key, so typing stays in the app's text fields.
final class ToastWindow: UIWindow {
    var toastFrames: [Toast.ID: CGRect] = [:]
    /// Only this toast's card takes touches. A replaced card can leave its frame behind,
    /// which would otherwise block the tab bar under it.
    var visibleToast: Toast.ID?

    func takesTouch(at point: CGPoint) -> Bool {
        guard let visibleToast, let frame = toastFrames[visibleToast] else { return false }
        return frame.insetBy(dx: 0, dy: -8).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard takesTouch(at: point) else { return nil }
        return super.hitTest(point, with: event)
    }

    override var canBecomeKey: Bool { false }
}
