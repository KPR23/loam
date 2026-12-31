import SwiftUI

/// Native buttons retain their activation/accessibility behavior; only the label animates.
struct LoamPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// The full-width capsule for a screen's one main action, matching the paywall's purchase button.
struct LoamPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.primary, in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// The quieter twin of `LoamPrimaryButtonStyle`: the same size and shape on a tinted surface,
/// for the option next to a screen's main action.
struct LoamSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.primary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// Keep the action's width stable while communicating an in-flight save.
struct SavingActionLabel: View {
    let title: LocalizedStringKey
    let isSaving: Bool

    var body: some View {
        Text(title)
            .opacity(isSaving ? 0 : 1)
            .overlay {
                if isSaving { ProgressView().accessibilityHidden(true) }
            }
            .accessibilityLabel(isSaving ? "Saving" : title)
    }
}
