import SwiftUI

/// Shared sizes and helpers for screens that reflow from compact to regular width: iPhone, iPhone Duo's
/// outer (compact) and inner (regular) displays, iPad, Split View and freely resized windows.
/// Layout follows the container's size and size classes, never the device, its orientation or the screen.
/// See docs/adaptive-layout.md.
enum AdaptiveLayout {
    /// The widest a centred column of mostly text gets: sign-in, onboarding, consent, the paywall.
    static let readableColumnWidth: CGFloat = 560
    /// The widest a form gets, such as adding an expense.
    static let formColumnWidth: CGFloat = 640

    /// How a sheet sizes itself on regular width. iPhone and compact width always show sheets edge to edge.
    enum SheetSizing {
        /// A compact card for short forms and prompts.
        case form
        /// A larger card for content that uses the room, such as a map.
        case page
    }
}

extension View {
    /// Centres the view in the space it's offered and caps its width at `maxWidth`.
    ///
    /// Narrower than the cap (every iPhone in portrait, iPhone Duo's outer display, narrow Split View),
    /// the view fills the width as before; wider, the extra space becomes equal margins. It follows the
    /// container continuously as a window resizes, with no breakpoints. Apply backgrounds that should
    /// reach the edges after this modifier.
    func adaptiveColumn(
        maxWidth: CGFloat = AdaptiveLayout.readableColumnWidth,
        alignment: Alignment = .center
    ) -> some View {
        frame(maxWidth: maxWidth, alignment: alignment)
            .frame(maxWidth: .infinity)
    }

    /// Sizes the sheet this view is the content of, where the system supports it (iOS 18 and later).
    /// Earlier systems keep their default sheet.
    func adaptiveSheetSizing(_ sizing: AdaptiveLayout.SheetSizing = .form) -> some View {
        modifier(AdaptiveSheetSizingModifier(sizing: sizing))
    }
}

extension EnvironmentValues {
    /// Whether the container is regular width: iPad full screen and wide Split View, iPhone Duo's inner
    /// display, some iPhones in landscape. Read it with `@Environment(\.isRegularWidth)`; it changes as
    /// the window resizes or the device folds, so never cache it.
    var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }
}

private struct AdaptiveSheetSizingModifier: ViewModifier {
    let sizing: AdaptiveLayout.SheetSizing

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            switch sizing {
            case .form:
                content.presentationSizing(.form)
            case .page:
                content.presentationSizing(.page)
            }
        } else {
            content
        }
    }
}
