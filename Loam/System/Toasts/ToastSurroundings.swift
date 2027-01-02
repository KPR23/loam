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

    /// A toast rests where the expanded Ask Loam bar is.
    @Published var coversAskBar = false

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

extension EnvironmentValues {
    @Entry var toastCoversAskBar = false
}

private extension EnvironmentValues {
    var toastSurroundings: ToastSurroundings? {
        get { self[ToastSurroundingsKey.self] }
        set { self[ToastSurroundingsKey.self] = newValue }
    }
}

/// Shows toasts over one app window and lets the bars in it say where they are.
struct ToastHost: ViewModifier {
    @ObservedObject var center: ToastCenter
    let colorScheme: ColorScheme?
    let tint: Color
    @StateObject private var surroundings = ToastSurroundings()

    func body(content: Content) -> some View {
        content
            .environment(\.toastSurroundings, surroundings)
            .environment(\.toastCoversAskBar, center.visible != nil && surroundings.coversAskBar)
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
