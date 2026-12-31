import SwiftUI
import UIKit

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
