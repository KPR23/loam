import SwiftUI
import UIKit

extension View {
    /// Hides the tab bar while this screen shows, and the Ask Loam bar with it. Use it instead of
    /// `toolbar(.hidden, for: .tabBar)`, which leaves the Ask Loam bar behind.
    func hidesTabBar(_ isHidden: Bool = true) -> some View {
        toolbar(isHidden ? .hidden : .automatic, for: .tabBar)
        #if ASK_LOAM
            .modifier(TabBarHidingReporter(isHidden: isHidden))
        #endif
    }
}

#if ASK_LOAM
/// The screens hiding the tab bar right now.
@MainActor
final class TabBarHiders: ObservableObject {
    @Published private var ids: Set<UUID> = []

    var isEmpty: Bool { ids.isEmpty }

    func set(_ id: UUID, isHiding: Bool) {
        guard ids.contains(id) != isHiding else { return }
        if isHiding { ids.insert(id) } else { ids.remove(id) }
    }
}

private struct TabBarHidersKey: EnvironmentKey {
    static let defaultValue: TabBarHiders? = nil
}

extension EnvironmentValues {
    var tabBarHiders: TabBarHiders? {
        get { self[TabBarHidersKey.self] }
        set { self[TabBarHidersKey.self] = newValue }
    }
}

private struct TabBarHidingReporter: ViewModifier {
    @Environment(\.tabBarHiders) private var hiders
    @State private var id = UUID()
    @State private var isOnScreen = false
    let isHidden: Bool

    func body(content: Content) -> some View {
        content
            .background(TransitionStartObserver { isOnScreen = $0 })
            .onChange(of: isHidden && isOnScreen) { _, isHiding in hiders?.set(id, isHiding: isHiding) }
            // Also covers a screen removed without a transition, such as when the window's width changes.
            .onDisappear {
                isOnScreen = false
                hiders?.set(id, isHiding: false)
            }
    }
}

/// Reports a screen coming and going as its transition starts, when the tab bar moves too. SwiftUI's
/// `onDisappear` waits for the end of the transition, which would bring the Ask Loam bar back late.
private struct TransitionStartObserver: UIViewControllerRepresentable {
    let onChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onChange = onChange
    }

    final class Controller: UIViewController {
        var onChange: ((Bool) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            report(false)
        }

        /// UIKit can call these while SwiftUI is updating its views, when state must not change.
        private func report(_ isOnScreen: Bool) {
            DispatchQueue.main.async { [weak self] in self?.onChange?(isOnScreen) }
        }
    }
}
#endif
