import SwiftUI
import UIKit

struct ToastOverlay: View {
    @ObservedObject var center: ToastCenter
    @ObservedObject var surroundings: ToastSurroundings
    /// Reports each card's frame in window coordinates, or nil once it's gone,
    /// so touches elsewhere pass through.
    let onFrameChange: (Toast.ID, CGRect?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A tall card gets its own surface. Keep that decision until it leaves, even if removing the
    /// accessory gives the text just enough extra width to fit on a single line again.
    @State private var oversizedID: Toast.ID?
    @State private var toastHeight = ToastPlacement.usualToastHeight
    @State private var expandedAccessory: ExpandedAccessory?

    private struct ExpandedAccessory: Equatable {
        let frame: CGRect
        let area: CGRect
    }

    var body: some View {
        GeometryReader { proxy in
            // Recheck the front sheet and keyboard while the card is visible.
            TimelineView(.animation(minimumInterval: 0.1, paused: center.visible == nil)) { _ in
                let area = proxy.frame(in: .global)
                let reading = surroundings.read()
                let bar = ToastPlacement.accessoryFrame(in: area, around: reading)
                let measured = bar.map { ExpandedAccessory(frame: $0, area: area) }
                // The place stays the same while the accessory moves into the tab bar and back.
                let cached = !reading.isOverSheet && expandedAccessory?.area == area ? expandedAccessory?.frame : nil
                let restingFrame = bar ?? cached
                let padding = ToastPlacement.bottomPadding(
                    in: area, around: reading, toastHeight: toastHeight,
                    clearsAccessory: needsRoomAboveAccessory, expandedAccessory: restingFrame
                )
                let coversAskBar = center.visible != nil
                    && ToastPlacement.coversAskBar(accessory: restingFrame, toastBottom: area.maxY - padding)
                toasts(coversAskBar: coversAskBar, availableHeight: area.height - padding)
                    .frame(maxWidth: restingFrame?.width ?? min(480, max(0, area.width - 40)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, padding)
                    .offset(x: (restingFrame?.midX ?? area.midX) - area.midX)
                    .onChange(of: measured, initial: true) { _, value in
                        if let value { expandedAccessory = value }
                    }
                    .onChange(of: coversAskBar, initial: true) { _, value in
                        surroundings.coversAskBar = value
                    }
            }
        }
    }

    private var needsRoomAboveAccessory: Bool {
        guard let toast = center.visible else { return false }
        return oversizedID == toast.id
    }

    private func toasts(coversAskBar: Bool, availableHeight: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            if let toast = center.visible {
                ToastCard(
                    toast: toast,
                    isActivated: center.activated?.id == toast.id,
                    shownAt: center.shownAt,
                    duration: center.currentDuration,
                    availableHeight: availableHeight
                ) {
                    center.performAction(of: toast.id)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    toastHeight = height
                    if height > ToastPlacement.usualToastHeight { oversizedID = toast.id }
                }
                .modifier(ToastSwipe { center.dismiss(toast.id) })
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { onFrameChange(toast.id, proxy.frame(in: .global)) }
                            .onChange(of: proxy.frame(in: .global)) { _, frame in onFrameChange(toast.id, frame) }
                    }
                )
                .onDisappear { onFrameChange(toast.id, nil) }
                .id(toast.id)
                .transition(reduceMotion || coversAskBar ? Self.fade : Self.growAndDissolve)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: center.visible?.id)
    }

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
