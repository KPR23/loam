import SwiftUI

/// Where the toast sits above the bottom edge.
@MainActor
enum ToastPlacement {
    /// The window has no tab bar of its own, so this clears the app's.
    static let tabBarClearance: CGFloat = 64
    private static let gap: CGFloat = 8
    /// The least space under a toast over a sheet, the same as at its sides.
    private static let sheetMargin: CGFloat = 20
    /// The native accessory draws this much glass around its shorter content.
    nonisolated static let usualToastHeight: CGFloat = 48

    /// The space under the toast, measured up from the bottom of `area`: the window without its safe areas and keyboard.
    static func bottomPadding(
        in area: CGRect,
        around surroundings: ToastSurroundings.Reading,
        toastHeight: CGFloat = usualToastHeight,
        clearsAccessory: Bool = false,
        expandedAccessory: CGRect? = nil
    ) -> CGFloat {
        let resting = surroundings.isOverSheet
            ? sheetPadding(in: area, around: surroundings, toastHeight: toastHeight)
            : tabPadding(in: area, accessory: expandedAccessory ?? accessoryFrame(in: area, around: surroundings), clearsAccessory: clearsAccessory)
        return clearing(surroundings.dialog, from: resting, in: area, toastHeight: toastHeight)
    }

    private static func tabPadding(in area: CGRect, accessory: CGRect?, clearsAccessory: Bool) -> CGFloat {
        guard let frame = accessory else { return tabBarClearance }
        let bottom = clearsAccessory ? frame.minY - gap : frame.maxY
        return max(0, area.maxY - bottom)
    }

    /// The marker follows the contents. Borrow the accessory's actual width, even beside an iPad sidebar.
    static func accessoryFrame(in area: CGRect, around surroundings: ToastSurroundings.Reading) -> CGRect? {
        guard !surroundings.isOverSheet, !surroundings.isBarInTabBar,
              let bar = surroundings.bar, !bar.isEmpty, bar.midY > area.midY,
              bar.midY + usualToastHeight / 2 <= area.maxY else { return nil }
        return CGRect(x: bar.minX, y: bar.midY - usualToastHeight / 2, width: bar.width, height: usualToastHeight)
    }

    /// Whether the toast rests on the expanded accessory's place, so its contents have to make way.
    static func coversAskBar(accessory: CGRect?, toastBottom: CGFloat) -> Bool {
        accessory.map { abs($0.maxY - toastBottom) < 1 } ?? false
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
