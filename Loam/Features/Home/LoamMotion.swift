import SwiftUI
import UIKit

/// Feedback belongs to deliberate actions, never view appearance or background refreshes.
@MainActor
enum LoamMotion {
    static let smooth = Animation.smooth(duration: 0.3)
    /// A field opening for typing, a little quicker so it keeps up with the keyboard.
    static let field = Animation.smooth(duration: 0.15)

    /// Runs a change with the app's spring, or at once under Reduce Motion.
    @MainActor
    static func animate(_ change: () -> Void) {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : smooth, change)
    }
}

enum LoamFeedback {
    static func tap() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
    }

    /// Something leaving the screen. Crisper than `tap`, which is too faint to notice here.
    static func leave() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 1)
    }

    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
