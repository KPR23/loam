import SwiftUI
import UIKit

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
        uiView.update(visibleToast: center.visible?.id, acceptsTouches: center.activated == nil, makeContent: content)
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

    func update(visibleToast: Toast.ID?, acceptsTouches: Bool, makeContent: @escaping (_ onFrameChange: @escaping (Toast.ID, CGRect?) -> Void) -> Content) {
        self.makeContent = makeContent
        installIfNeeded()
        host?.rootView = content()
        guard let toastWindow else { return }
        hideWork?.cancel()
        toastWindow.visibleToast = acceptsTouches ? visibleToast : nil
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
