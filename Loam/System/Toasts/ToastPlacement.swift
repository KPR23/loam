import SwiftUI

/// Where the toast sits above the bottom edge.
@MainActor
enum ToastPlacement {
    /// The window has no tab bar of its own, so this clears the app's.
    static let tabBarClearance: CGFloat = 64
    /// The minimized tab bar reaches this far above the safe area, which is less than the full one.
    private static let minimizedTabBarHeight: CGFloat = 42
    private static let gap: CGFloat = 8
    /// The system draws the Ask Loam bar this tall around content that can be shorter.
    private static let barHeight: CGFloat = 48
    /// The widest bar a toast covers from side to side. A wider one, on an iPad, stays in view under it.
    private static let widestCoveredBar: CGFloat = 480
    /// The least space under a toast over a sheet, the same as at its sides.
    private static let sheetMargin: CGFloat = 20
    /// A one-line toast, until the real one is measured.
    nonisolated static let usualToastHeight: CGFloat = 56

    /// The space under the toast, measured up from the bottom of `area`: the window without its safe areas and keyboard.
    static func bottomPadding(
        in area: CGRect,
        around surroundings: ToastSurroundings.Reading,
        toastHeight: CGFloat = usualToastHeight
    ) -> CGFloat {
        let resting = surroundings.isOverSheet
            ? sheetPadding(in: area, around: surroundings, toastHeight: toastHeight)
            : tabPadding(in: area, around: surroundings)
        return clearing(surroundings.dialog, from: resting, in: area, toastHeight: toastHeight)
    }

    private static func tabPadding(in area: CGRect, around surroundings: ToastSurroundings.Reading) -> CGFloat {
        // The system can report the bar where it was before it slid in, so its frame doesn't count here.
        if surroundings.isBarInTabBar { return minimizedTabBarHeight + gap }
        // A frame outside the lower half is from a bar that isn't laid out yet, one below `area` is behind the keyboard.
        guard let bar = surroundings.bar, bar.midY > area.midY, bar.midY < area.maxY else { return tabBarClearance }
        // A one-line toast lies centered on the bar, and a taller one grows up from there.
        if takesPlaceOfBar(surroundings) { return area.maxY - bar.midY - usualToastHeight / 2 }
        let barTop = min(bar.minY, bar.midY - barHeight / 2)
        return max(tabBarClearance, area.maxY - barTop + gap)
    }

    /// Whether a toast covers the Ask Loam bar rather than add a third row above it and the tab bar. Inside the
    /// minimized tab bar there is no room for a toast, so there it goes above.
    static func takesPlaceOfBar(_ surroundings: ToastSurroundings.Reading) -> Bool {
        guard let bar = surroundings.bar else { return false }
        return !surroundings.isOverSheet && !surroundings.isBarInTabBar && bar.width <= widestCoveredBar
    }

    /// No tab bar to clear here, so the toast goes down to the edge.
    private static func sheetPadding(in area: CGRect, around surroundings: ToastSurroundings.Reading, toastHeight: CGFloat) -> CGFloat {
        let isKeyboardShown = area.maxY < surroundings.windowBottom - surroundings.bottomSafeArea - 1
        let resting = isKeyboardShown
            ? FloatingKeyboardButton.keyboardGap + FloatingKeyboardButton.size + gap
            : max(gap, sheetMargin - surroundings.bottomSafeArea)
        return clearing(surroundings.bar, from: resting, in: area, toastHeight: toastHeight)
    }

    /// Raises the toast over something that is in its way, as long as it fits on screen there.
    private static func clearing(_ obstacle: CGRect?, from padding: CGFloat, in area: CGRect, toastHeight: CGFloat) -> CGFloat {
        guard let obstacle, obstacle.maxY > area.maxY - padding - toastHeight else { return padding }
        let raised = area.maxY - obstacle.minY + gap
        return raised + toastHeight <= area.height ? max(padding, raised) : padding
    }
}
