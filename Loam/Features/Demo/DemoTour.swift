import SwiftUI
import UIKit

/// The short tour over the demo: which step is showing, and where on screen the things it points at are.
@MainActor
final class DemoTour: ObservableObject {
    static let shared = DemoTour()

    enum Step: Int, CaseIterable {
        case month, addExpense, balances, account

        var next: Step? { Step(rawValue: rawValue + 1) }

        var title: LocalizedStringKey {
            switch self {
            case .month: "Your month at a glance"
            case .addExpense: "Add an expense in seconds"
            case .balances: "Your balances and history"
            case .account: "Now try it yourself"
            }
        }

        var message: LocalizedStringKey {
            switch self {
            case .month: "Everything you spent this month, with each category in its own color."
            case .addExpense: "Tap + and type the amount. You can split it with a friend right there."
            case .balances: "See who owes whom and how much. Tap a friend for the expenses you’ve shared and the repayments between you."
            case .account: "Add, split and settle up as much as you like. Loam Pro is on too, so try whatever is marked PRO. The sample data disappears when you create an account."
            }
        }

        /// The tab the step's target is on.
        var screen: LoamScreen { self == .balances ? .balances : .expenses }

        /// The bar runs the whole width, so its lit area is pulled in from the screen's edges.
        var sideInset: CGFloat { self == .account ? 8 : 0 }
    }

    @Published private(set) var step: Step? {
        didSet { if let step { DemoReport.shared.reached(step) } }
    }
    /// In the window's coordinates.
    @Published private(set) var frames: [Step: CGRect] = [:]

    func start() {
        frames = [:]
        step = .month
    }

    func advance() { step = step?.next }

    func end() {
        step = nil
        frames = [:]
    }

    func report(_ frame: CGRect, for target: Step) {
        // Nothing to point at most of the time, and lists report on every scrolled frame.
        guard step != nil, frames[target] != frame, !frame.isEmpty else { return }
        frames[target] = frame
    }

    /// The Add expense tab is drawn by the system, so its frame has to be asked for.
    func findAddExpenseTab() {
        guard frames[.addExpense] == nil, MainTabView.usesAddExpenseTab else { return }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            guard let item = Self.tabBarController(under: window.rootViewController)?.tabBar.items?.last else { continue }
            guard let frame = item.frame(in: window), window.bounds.contains(frame) else { continue }
            return report(frame, for: .addExpense)
        }
    }

    private static func tabBarController(under controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let found = controller as? UITabBarController { return found }
        return controller.children.lazy.compactMap { tabBarController(under: $0) }.first
    }
}

extension View {
    /// Tells the demo's tour where this view is; nil marks nothing.
    func demoTourTarget(_ step: DemoTour.Step?) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if let step { DemoTour.shared.report(frame, for: step) }
        }
    }
}
