import XCTest

final class MonthKeyTests: XCTestCase {
    func testEqualMonthsMatch() {
        XCTAssertEqual(MonthKey(year: 2026, month: 1), MonthKey(year: 2026, month: 1))
    }
}
