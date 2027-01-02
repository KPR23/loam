import SwiftUI
import UIKit

/// One message at the bottom of the screen: an error, a missing or offline state, or a change that can still be undone.
/// Plain confirmations of what the person just saw happen get no toast, except for an added expense,
/// whose form closes at once.
struct Toast: Identifiable {
    enum Style {
        case success, error, warning, info, progress
    }

    /// A button on the trailing edge, such as Undo or Retry.
    struct Action {
        let title: String
        var feedbackSymbol = "arrow.clockwise.circle.fill"
        let perform: @MainActor () -> Void
    }

    let id = UUID()
    var style: Style
    var message: String
    var action: Action?
    var duration: TimeInterval
    /// Runs once when the toast leaves without its action being tapped: it timed out,
    /// was swiped away, or another toast replaced it. Undoable changes commit here.
    var onExpire: (@MainActor () -> Void)?

    /// How long a toast with a button stays: long enough to read it, decide and tap.
    static let actionDuration: TimeInterval = 7

    static func success(_ message: String) -> Toast {
        Toast(style: .success, message: message, duration: 2.5)
    }

    static func error(_ message: String, action: Action? = nil) -> Toast {
        Toast(style: .error, message: message, action: action, duration: 4)
    }

    static func warning(_ message: String) -> Toast {
        Toast(style: .warning, message: message, duration: 4)
    }

    static func info(_ message: String) -> Toast {
        Toast(style: .info, message: message, duration: 3)
    }

    /// Work still going on, with a spinner. It has no duration: whoever shows it takes it down.
    static func progress(_ message: String) -> Toast {
        Toast(style: .progress, message: message, duration: 0)
    }

    /// A finished change the person can take back for `actionDuration` seconds.
    static func undoable(
        _ message: String,
        undo: @escaping @MainActor () -> Void,
        commit: @escaping @MainActor () -> Void
    ) -> Toast {
        Toast(
            style: .success,
            message: message,
            action: Action(title: String(localized: "Undo"), feedbackSymbol: "arrow.uturn.backward.circle.fill", perform: undo),
            duration: actionDuration,
            onExpire: commit
        )
    }
}

/// Shows the app's toasts, one at a time. A new toast replaces the one on screen.
@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    @Published private(set) var current: Toast?
    /// When the current toast started, for the Undo countdown.
    @Published private(set) var shownAt = Date()
    /// How long the current toast stays, for the Undo countdown.
    @Published private(set) var currentDuration: TimeInterval = 0

    /// Says that the month on screen is still being updated. Any other toast shows over it.
    @Published private(set) var updating: Toast?

    /// Only the visual stays for a beat. The action has already run and can no longer expire.
    @Published private(set) var activated: Toast?
    private var expiry: Task<Void, Never>?
    /// Grows with every `show`, also one that only keeps the same words up, which leaves the toast's ID as it was.
    private(set) var showCount = 0

    var visible: Toast? { current ?? activated ?? updating }

    func setUpdating(_ isUpdating: Bool) {
        guard isUpdating != (updating != nil) else { return }
        updating = isUpdating ? .progress(String(localized: "Updating your data…")) : nil
    }

    func show(_ toast: Toast) {
        showCount += 1
        if toast.style == .error { ReviewPrompt.standard.recordError() }
        // The same words again, such as repeated offline refreshes, keep the toast already up.
        if let current, current.message == toast.message, current.style == toast.style,
           current.action == nil, toast.action == nil, toast.onExpire == nil {
            scheduleExpiry(for: current.id, after: duration(for: current))
            return
        }
        expireCurrent()
        current = toast
        shownAt = Date()
        currentDuration = duration(for: toast)
        if toast.style == .error { LoamFeedback.error() }
        UIAccessibility.post(notification: .announcement, argument: announcement(for: toast))
        scheduleExpiry(for: toast.id, after: currentDuration)
    }

    func showError(_ message: String, action: Toast.Action? = nil) {
        show(.error(message, action: action))
    }

    /// The action was tapped: it runs instead of the expiry.
    func performAction(of id: Toast.ID) {
        guard let toast = current, toast.id == id, let action = toast.action else { return }
        expiry?.cancel()
        activated = toast
        current = nil
        // Schedule first: the action itself may show a new toast, cancelling this animation.
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(440))
            guard !Task.isCancelled, self?.activated?.id == id else { return }
            self?.activated = nil
        }
        LoamFeedback.leave()
        action.perform()
    }

    /// Swiped or tapped away, or timed out.
    func dismiss(_ id: Toast.ID) {
        if updating?.id == id { updating = nil }
        guard current?.id == id else { return }
        LoamFeedback.leave()
        expireCurrent()
    }

    /// Ends the toast on screen now, committing anything it could still undo.
    /// Called before the app leaves the foreground, where a timer may never fire.
    func expireCurrent() {
        expiry?.cancel()
        expiry = nil
        if activated != nil { activated = nil }
        guard let toast = current else { return }
        current = nil
        toast.onExpire?()
    }

    private func scheduleExpiry(for id: Toast.ID, after duration: TimeInterval) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.dismiss(id)
        }
    }

    /// VoiceOver reads the toast before acting on it, so it stays longer.
    private func duration(for toast: Toast) -> TimeInterval {
        if LaunchEnvironment.keepsToastsLonger { return 60 }
        let base = max(toast.duration, toast.action == nil ? 0 : Toast.actionDuration)
        return UIAccessibility.isVoiceOverRunning ? base * 2 : base
    }

    private func announcement(for toast: Toast) -> String {
        guard let action = toast.action else { return toast.message }
        return String(localized: "\(toast.message) \(action.title) is available.")
    }
}

extension View {
    /// Shows `message` as an error toast, then clears it so the same message can show again.
    func errorToast(_ message: Binding<String?>) -> some View {
        onChange(of: message.wrappedValue) { _, newValue in
            guard let newValue else { return }
            ToastCenter.shared.showError(newValue)
            message.wrappedValue = nil
        }
    }
}
