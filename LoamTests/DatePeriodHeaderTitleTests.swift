import XCTest
@testable import Loam

final class DatePeriodHeaderTitleTests: XCTestCase {
    func testHeaderTitleDropsTheYearOnlyInTheCurrentYear() {
        let now = AppPreferences.calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))!
        let thisYear = DatePeriod.month(year: 2026, month: 9).headerTitle(now: now)
        XCTAssertFalse(thisYear.contains("2026"))
        XCTAssertFalse(thisYear.isEmpty)
        XCTAssertEqual(DatePeriod.month(year: 2025, month: 9).headerTitle(now: now), DatePeriod.month(year: 2025, month: 9).displayTitle)
    }
}
