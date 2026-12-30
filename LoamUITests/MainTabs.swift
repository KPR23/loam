import XCTest

/// Finding the main tabs and the Add control on iPhone and iPad alike. The bottom tab bar shows on iPhone and
/// in narrow windows; a wide window (iPad, a foldable's inner screen) shows the tabs in a bar at the top or in
/// a sidebar instead, which XCUITest doesn't always report as a tab bar.
extension XCUIApplication {
    /// A main tab by its title in the app's language.
    func mainTab(_ title: String) -> XCUIElement {
        let tabBarButton = tabBars.buttons[title].firstMatch
        if tabBarButton.exists { return tabBarButton }
        let titled = NSPredicate(format: "label == %@", title)
        let sidebarItem = collectionViews.cells.matching(titled).firstMatch
        if sidebarItem.exists { return sidebarItem }
        let button = buttons.matching(titled).firstMatch
        // Nothing on screen yet: the tab bar's, so waiting on it behaves as it always has on iPhone.
        return button.exists ? button : tabBarButton
    }

    /// Waits for the main tabs after signing in. `firstTabTitle` is the Expenses tab's title in the app's
    /// language, used where the tabs aren't in a tab bar.
    func waitForMainTabs(firstTabTitle: String = "Expenses", timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if tabBars.buttons.firstMatch.exists || mainTab(firstTabTitle).exists { return true }
            // A wide window may expose the tabs in neither a tab bar nor a sidebar cell, but Home's own Add
            // expense button shows there once the member is signed in.
            if buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Add expense", "Dodaj wydatek")).firstMatch.exists { return true }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return false
    }

    /// Taps the part of a row that shows above the Ask Loam bar. The bar floats over the end of a list, and a tap
    /// on the middle of a row underneath it opens Ask Loam instead.
    func tapClearOfAskBar(_ row: XCUIElement) {
        let bar = buttons["Ask Loam AI"].firstMatch
        // The bar's glass reaches past its label, which is all its frame covers.
        guard bar.exists, row.frame.maxY > bar.frame.minY - 16 else { return row.tap() }
        let visibleHeight = bar.frame.minY - 16 - row.frame.minY
        guard visibleHeight >= 16 else {
            // Only for a row that is fully covered: scrolling also minimizes the tab bar, which hides the other tabs.
            swipeUp()
            return row.tap()
        }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: visibleHeight / 2 / row.frame.height)).tap()
    }
}
