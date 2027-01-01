import UIKit
import XCTest
@testable import Loam

final class AppIconTests: XCTestCase {
    private func unlocked(_ count: Int) -> [AppIcon] {
        AppIcon.allCases.filter { $0.isUnlocked(expenseCount: count, primary: .cream) }
    }

    func testThreeIconsAreFreeAndTheHardestTakes500Expenses() {
        XCTAssertEqual(unlocked(0), [.cream, .coral, .graphite])
        XCTAssertFalse(unlocked(499).contains(.confetti))
        XCTAssertEqual(unlocked(500), AppIcon.allCases)
    }

    func testIconsAreListedFromEasiestToHardest() {
        let required = AppIcon.allCases.map(\.requiredExpenses)
        XCTAssertEqual(required, required.sorted())
    }

    func testTheNextIconIsTheFirstLockedOne() {
        XCTAssertEqual(AppIcon.next(expenseCount: 0, primary: .cream), .lime)
        XCTAssertEqual(AppIcon.next(expenseCount: 10, primary: .cream), .rose)
        XCTAssertNil(AppIcon.next(expenseCount: 500, primary: .cream))
    }

    func testOnlyCrossingAThresholdUnlocks() {
        XCTAssertNil(AppIcon.newlyUnlocked(from: 10, to: 24, primary: .cream))
        XCTAssertEqual(AppIcon.newlyUnlocked(from: 9, to: 10, primary: .cream), .lime)
        XCTAssertEqual(AppIcon.newlyUnlocked(from: 0, to: 60, primary: .cream), .forest)
    }

    func testTheInstalledIconIsAlwaysAvailableAndHasNoAlternateName() {
        XCTAssertTrue(AppIcon.blueprint.isUnlocked(expenseCount: 0, primary: .blueprint))
        XCTAssertNil(AppIcon.blueprint.alternateName(primary: .blueprint))
        XCTAssertEqual(AppIcon.cream.alternateName(primary: .blueprint), "AppIcon")
    }

    /// A missing name in LOAM_ALTERNATE_APP_ICONS would only show up as an error when someone picks the icon.
    func testThisBuildContainsEveryIconAndPreview() {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]
        let expected = AppIcon.allCases.compactMap { $0.alternateName() }
        XCTAssertEqual(Set(alternates.keys), Set(expected))
        XCTAssertEqual(expected.count, AppIcon.allCases.count - 1)
        for icon in AppIcon.allCases {
            XCTAssertNotNil(UIImage(named: icon.previewName), "\(icon) has no preview")
        }
    }

    @MainActor
    func testProgressIsKeptPerAccountAndNeverGoesDown() {
        let domain = "app.loam.tests.app-icon"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let (julia, philip) = (UUID(), UUID())
        let store = AppIconStore(defaults: defaults)

        store.use(julia)
        XCTAssertNil(store.record(24, for: julia), "The first count should unlock quietly")
        XCTAssertEqual(store.record(25, for: julia), .rose)
        XCTAssertNil(store.record(3, for: julia))
        XCTAssertEqual(store.expenseCount, 25)

        store.use(philip)
        XCTAssertEqual(store.expenseCount, 0)
        store.use(julia)
        XCTAssertEqual(store.expenseCount, 25)
    }

    @MainActor
    func testProUnlocksEveryIconOnlyWhileItLasts() throws {
        let domain = "app.loam.tests.app-icon-pro"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let julia = UUID()
        let store = AppIconStore(defaults: defaults, current: .forest)
        store.use(julia)
        XCTAssertNil(store.record(0, for: julia))
        XCTAssertFalse(store.isUnlocked(.lime))
        XCTAssertNotNil(store.next)

        store.hasPro = true
        XCTAssertTrue(AppIcon.allCases.allSatisfy(store.isUnlocked))
        XCTAssertNil(store.next)
        _ = store.record(10, for: julia)

        store.hasPro = false
        XCTAssertTrue(store.isUnlocked(.lime), "Expenses added with Pro should count after it ends")
        XCTAssertTrue(store.isUnlocked(.forest), "The icon that is on should stay available")
        XCTAssertFalse(store.isUnlocked(.rose))
        XCTAssertFalse(store.isUnlocked(.confetti))
    }

    #if DEBUG
    @MainActor
    func testTheDeveloperSwitchUnlocksEveryIconWithoutChangingProgress() {
        let domain = "app.loam.tests.app-icon-unlock-all"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = AppIconStore(defaults: defaults)
        XCTAssertFalse(store.isUnlocked(.confetti))

        store.unlocksAllIcons = true
        XCTAssertTrue(AppIcon.allCases.allSatisfy(store.isUnlocked))
        XCTAssertEqual(store.expenseCount, 0)
        XCTAssertTrue(AppIconStore(defaults: defaults).isUnlocked(.confetti), "The switch should survive a relaunch")

        store.unlocksAllIcons = false
        XCTAssertFalse(store.isUnlocked(.confetti))
    }
    #endif
}
