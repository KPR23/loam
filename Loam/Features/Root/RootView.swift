import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var authSession: AuthSession
    @AppStorage(OnboardingView.completedKey) private var hasCompletedOnboarding = false

    /// Whether onboarding was ever finished or reset here, as opposed to never recorded.
    private var hasRecordedOnboarding: Bool {
        UserDefaults.standard.object(forKey: OnboardingView.completedKey) != nil
    }

    /// A new user has nothing to compare with, so the version they start on isn't announced as news.
    private func finishOnboarding() {
        WhatsNew.markSeen()
        hasCompletedOnboarding = true
    }

    var body: some View {
        Group {
            switch authSession.state {
            case .loading:
                ProgressView("Loading…")
            case .signedOut:
                // A pending deletion's status lives on the sign-in screen. UI tests drive sign-in directly.
                if hasCompletedOnboarding || authSession.deletionPending || LaunchEnvironment.isUITesting {
                    AuthView()
                        .transition(.opacity)
                } else {
                    OnboardingView { finishOnboarding() }
                        .transition(.opacity)
                }
            case .signedIn:
                // Someone who signs up again right after deleting an account skipped
                // onboarding on the sign-in screen, where the deletion status showed instead.
                if hasCompletedOnboarding || !hasRecordedOnboarding || LaunchEnvironment.isUITesting {
                    // Separate branches, so no open screen or sheet of the demo carries over to a new account.
                    if authSession.isTryingDemo {
                        DemoContainer { MainTabView() }
                    } else {
                        MainTabView()
                    }
                } else {
                    OnboardingView { finishOnboarding() }
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: authSession.state)
        .animation(.easeInOut(duration: 0.35), value: hasCompletedOnboarding)
        .onChange(of: authSession.state, initial: true) { _, state in
            switch state {
            case .loading:
                // Decided before any signed-out screen shows, so returning people never glimpse onboarding.
                // Only versions that kept no flag at all; a deleted account leaves it explicitly false.
                if !hasRecordedOnboarding, OnboardingHistory.hasUsedLoam() {
                    hasCompletedOnboarding = true
                }
            case .signedIn:
                if !hasRecordedOnboarding { hasCompletedOnboarding = true }
            case .signedOut:
                break
            }
        }
        .background(KeyboardDismissalInstaller())
    }
}

extension View {
    /// Keeps the floating hide button away where it would cover something, such as buttons right above the keyboard.
    func hidesFloatingKeyboardButton(_ isHidden: Bool = true) -> some View {
        modifier(FloatingKeyboardButtonSuppression(isHidden: isHidden))
    }

    /// Lets a form scroll the field being edited above the floating hide button, not just above the keyboard.
    func keepsFieldsClearOfKeyboardButton() -> some View {
        modifier(FloatingKeyboardButtonRoom())
    }
}

extension View {
    /// For a screen that is all typing: no hide button, and a tap outside the field leaves the keyboard up.
    func keepsKeyboardUp() -> some View {
        hidesFloatingKeyboardButton()
            .keepsKeyboardOnTap()
    }

    /// Leaves the keyboard up when something other than a field is tapped, for a step that is typed on from start to end.
    func keepsKeyboardOnTap(_ isKept: Bool = true) -> some View {
        background {
            if isKept { KeyboardKeeper() }
        }
    }
}

@MainActor
enum FloatingKeyboardButton {
    static let size: CGFloat = 48
    static let keyboardGap: CGFloat = 16
    static let suppressionDidChange = Notification.Name("loam.floatingKeyboardButtonSuppressionDidChange")

    fileprivate(set) static var suppressionCount = 0 {
        didSet { NotificationCenter.default.post(name: suppressionDidChange, object: nil) }
    }

    /// Markers of the screens that keep the keyboard up; each counts only in the window it is in.
    static let keyboardKeepers = NSHashTable<UIView>.weakObjects()
}

private struct FloatingKeyboardButtonSuppression: ViewModifier {
    let isHidden: Bool
    @State private var isCounted = false

    func body(content: Content) -> some View {
        content
            .onAppear { count(isHidden) }
            .onDisappear { count(false) }
            .onChange(of: isHidden) { _, isHidden in count(isHidden) }
    }

    private func count(_ counts: Bool) {
        guard counts != isCounted else { return }
        isCounted = counts
        FloatingKeyboardButton.suppressionCount += counts ? 1 : -1
    }
}

private struct FloatingKeyboardButtonRoom: ViewModifier {
    @State private var isKeyboardShown = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: isKeyboardShown ? FloatingKeyboardButton.size + 2 * FloatingKeyboardButton.keyboardGap : 0)
                    .allowsHitTesting(false)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in isKeyboardShown = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in isKeyboardShown = false }
    }
}

private struct KeyboardKeeper: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        FloatingKeyboardButton.keyboardKeepers.add(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Install once per window so presented sheets receive the same behavior.
private struct KeyboardDismissalInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardDismissalView {
        KeyboardDismissalView()
    }

    func updateUIView(_ uiView: KeyboardDismissalView, context: Context) {}

    static func dismantleUIView(_ uiView: KeyboardDismissalView, coordinator: ()) {
        uiView.removeRecognizer()
    }
}

private final class KeyboardDismissalView: UIView, UIGestureRecognizerDelegate {
    private let keyboardGap = FloatingKeyboardButton.keyboardGap
    private var isKeyboardVisible = false
    private var hideButtonBottomConstraint: NSLayoutConstraint?
    private var hideKeyboardWindow: HideKeyboardWindow?

    private lazy var dismissalTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()

    private lazy var hideKeyboardButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "keyboard.chevron.compact.down")
        configuration.baseForegroundColor = .systemBlue
        configuration.background.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2A2C33) : .systemBackground }
        configuration.background.cornerRadius = 24
        configuration.contentInsets = .init(top: 12, leading: 12, bottom: 12, trailing: 12)

        let button = UIButton(configuration: configuration)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = String(localized: "Hide keyboard")
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.12
        button.layer.shadowRadius = 4
        button.layer.shadowOffset = CGSize(width: 0, height: 2)
        button.addTarget(self, action: #selector(dismissKeyboard), for: .touchUpInside)
        return button
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        removeRecognizer()
        guard let window else { return }
        window.addGestureRecognizer(dismissalTap)
        installHideKeyboardButton(in: window)
        observeKeyboard()
    }

    func removeRecognizer() {
        dismissalTap.view?.removeGestureRecognizer(dismissalTap)
        // Not in deinit on purpose: didMoveToWindow re-observes after every move.
        NotificationCenter.default.removeObserver(self) // swiftlint:disable:this notification_center_detachment
        hideKeyboardButton.removeFromSuperview()
        hideKeyboardWindow?.isHidden = true
        hideKeyboardWindow = nil
        hideButtonBottomConstraint = nil
    }

    @objc private func dismissKeyboard() {
        window?.endEditing(true)
    }

    /// The button lives in its own window above the app so sheets and their dimming never cover it.
    private func installHideKeyboardButton(in window: UIWindow) {
        guard let scene = window.windowScene else { return }
        let buttonWindow = HideKeyboardWindow(windowScene: scene)
        buttonWindow.windowLevel = .normal + 1
        buttonWindow.backgroundColor = .clear
        buttonWindow.rootViewController = UIViewController()
        buttonWindow.rootViewController?.view.backgroundColor = .clear
        buttonWindow.button = hideKeyboardButton
        buttonWindow.isHidden = false
        hideKeyboardWindow = buttonWindow
        buttonWindow.addSubview(hideKeyboardButton)
        hideButtonBottomConstraint = hideKeyboardButton.bottomAnchor.constraint(
            equalTo: buttonWindow.bottomAnchor,
            constant: -keyboardGap
        )
        NSLayoutConstraint.activate([
            hideKeyboardButton.trailingAnchor.constraint(equalTo: buttonWindow.trailingAnchor, constant: -16),
            hideButtonBottomConstraint!,
            hideKeyboardButton.widthAnchor.constraint(equalToConstant: FloatingKeyboardButton.size),
            hideKeyboardButton.heightAnchor.constraint(equalToConstant: FloatingKeyboardButton.size)
        ])
        hideKeyboardButton.isHidden = true
    }

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateButtonVisibility),
            name: FloatingKeyboardButton.suppressionDidChange,
            object: nil
        )
    }

    @objc private func updateButtonVisibility() {
        hideKeyboardButton.isHidden = !isKeyboardVisible || FloatingKeyboardButton.suppressionCount != 0
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let window,
              let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue,
              let hideButtonBottomConstraint else { return }

        let keyboardFrame = window.convert(frameValue.cgRectValue, from: nil)
        let layoutWindow: UIWindow = hideKeyboardWindow ?? window
        let keyboardHeight = max(0, window.bounds.maxY - keyboardFrame.minY)
        isKeyboardVisible = keyboardHeight > 0
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
        let curveValue = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
        let options = UIView.AnimationOptions(rawValue: curveValue << 16)

        // Avoid leaving the control visible after the keyboard has already gone away.
        updateButtonVisibility()

        hideButtonBottomConstraint.constant = -(keyboardHeight + keyboardGap)
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState]) {
            layoutWindow.layoutIfNeeded()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Controls perform their own actions. In particular, this prevents the keyboard
        // toolbar's Hide button from triggering a second, competing keyboard dismissal.
        guard !FloatingKeyboardButton.keyboardKeepers.allObjects.contains(where: { $0.window === window }) else {
            return false
        }
        var view = touch.view
        while let current = view {
            if current is UIControl || current is UITextField || current is UITextView {
                return false
            }
            view = current.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Takes touches only on the hide-keyboard button; never key, so typing stays in the app.
private final class HideKeyboardWindow: UIWindow {
    weak var button: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let button, !button.isHidden, button.frame.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }

    override var canBecomeKey: Bool { false }
}
