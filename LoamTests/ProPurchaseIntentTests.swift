import XCTest
@testable import Loam

final class ProPurchaseIntentTests: XCTestCase {
    @MainActor func testColdStartWaitsForAccountAndCanOnlyStartOnce() {
        var intent = ProPurchaseIntent()
        let id = UUID()
        intent.receive("loam_pro_monthly") { _ in }
        intent.accountChanged(to: nil)
        intent.accountChanged(to: id)
        XCTAssertNotNil(intent.take(for: id, alreadyPro: false))
        XCTAssertNil(intent.take(for: id, alreadyPro: false))
        intent.receive("loam_pro_monthly") { _ in }
        intent.finish()
        XCTAssertNil(intent.take(for: id, alreadyPro: false))
        intent.receive("loam_pro_yearly") { _ in }
        XCTAssertNotNil(intent.take(for: id, alreadyPro: false))
    }

    @MainActor func testNoPurchaseAfterSignOutOrAccountSwitch() {
        var intent = ProPurchaseIntent()
        let id = UUID()
        intent.accountChanged(to: id)
        intent.receive("loam_pro_monthly") { _ in }
        intent.accountChanged(to: nil)
        let next = UUID()
        intent.accountChanged(to: next)
        XCTAssertNil(intent.take(for: next, alreadyPro: false))
        intent.accountChanged(to: id)
        intent.receive("loam_pro_yearly") { _ in }
        XCTAssertNil(intent.take(for: UUID(), alreadyPro: false))
    }

    @MainActor func testIgnoresUnknownProductsAndExistingSubscribers() {
        var intent = ProPurchaseIntent()
        let id = UUID()
        intent.accountChanged(to: id)
        intent.receive("other") { _ in }
        XCTAssertNil(intent.take(for: id, alreadyPro: false))
        intent.receive("loam_pro_yearly") { _ in }
        XCTAssertNil(intent.take(for: id, alreadyPro: true))
        XCTAssertNil(intent.take(for: id, alreadyPro: false))
    }
}
