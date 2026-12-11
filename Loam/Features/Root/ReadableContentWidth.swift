import SwiftUI

enum ReadableContentWidth {
    /// Wide enough for a list or form to read as one column, narrow enough that a row's title and its
    /// amount stay within one glance on an iPad in landscape.
    static let standard: CGFloat = 700
}

extension View {
    /// Keeps a scroll view's content to `maxWidth`, centred, once its container is wider (an iPad, or a
    /// foldable's inner screen). The scroll view and its background still span the whole width, so it
    /// scrolls from anywhere. In anything narrower, an iPhone included, nothing changes.
    ///
    /// Apply it to the `List`, `Form` or `ScrollView` itself, inside its `NavigationStack`, so the
    /// navigation bar keeps its full width.
    func readableContentWidth(_ maxWidth: CGFloat = ReadableContentWidth.standard) -> some View {
        modifier(ReadableContentWidthModifier(maxWidth: maxWidth))
    }
}

private struct ReadableContentWidthModifier: ViewModifier {
    let maxWidth: CGFloat

    @State private var containerWidth: CGFloat = 0

    func body(content: Content) -> some View {
        // Extra safe area, unlike padding, leaves the scroll view full width and only moves its content.
        // A margin of 0 adds nothing, so the view keeps one identity as the window is resized.
        content
            .safeAreaPadding(.horizontal, sideMargin)
            // Measured outside the extra safe area, so the margin can't feed back into what it's computed from.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
    }

    private var sideMargin: CGFloat {
        max(0, ((containerWidth - maxWidth) / 2).rounded(.down))
    }
}
