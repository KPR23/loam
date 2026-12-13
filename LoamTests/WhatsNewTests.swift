import XCTest
@testable import Loam

final class WhatsNewTests: XCTestCase {
    private func release(_ version: String) -> WhatsNewRelease {
        WhatsNewRelease(version: version, items: [])
    }

    private func shown(lastSeen: String?, current: String, among versions: [String]) -> String? {
        WhatsNew.release(lastSeen: lastSeen, current: current, in: versions.map(release))?.version
    }

    func testAnUpdateShowsTheNewReleaseOnce() {
        XCTAssertEqual(shown(lastSeen: "1.2.1", current: "1.2.2", among: ["1.2.2"]), "1.2.2")
        XCTAssertNil(shown(lastSeen: "1.2.2", current: "1.2.2", among: ["1.2.2"]))
    }

    func testAnInstallThatNeverRecordedAVersionSeesTheCurrentRelease() {
        XCTAssertEqual(shown(lastSeen: nil, current: "1.2.2", among: ["1.2.2"]), "1.2.2")
    }

    func testAVersionWithoutNotesShowsNothing() {
        XCTAssertNil(shown(lastSeen: "1.2.2", current: "1.2.3", among: ["1.2.2"]))
    }

    func testSkippingAReleaseStillShowsTheNewestOneUpToTheCurrentVersion() {
        XCTAssertEqual(shown(lastSeen: "1.2.1", current: "1.3.0", among: ["1.2.2", "1.3.0"]), "1.3.0")
        XCTAssertEqual(shown(lastSeen: "1.2.1", current: "1.3.0", among: ["1.2.2"]), "1.2.2")
    }

    func testNotesForAFutureVersionStayHidden() {
        XCTAssertNil(shown(lastSeen: "1.2.1", current: "1.2.2", among: ["1.3.0"]))
    }

    func testVersionsCompareAsNumbers() {
        XCTAssertEqual(shown(lastSeen: "1.9.0", current: "1.10.0", among: ["1.10.0"]), "1.10.0")
        XCTAssertNil(shown(lastSeen: "1.10.0", current: "1.10.0", among: ["1.9.0"]))
    }

    func testMarkingSeenIsRemembered() {
        let domain = "app.loam.tests.whats-new"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }

        WhatsNew.markSeen(version: "1.2.2", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: WhatsNew.lastSeenKey), "1.2.2")
    }

    func testEveryReleaseHasItems() {
        for release in WhatsNew.releases {
            XCTAssertFalse(release.items.isEmpty, "\(release.version) has no items")
        }
    }
}
