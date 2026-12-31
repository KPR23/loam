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

    func testDatesUseTheGivenTimeZoneAndNotThePhones() {
        let time = Date(timeIntervalSince1970: 1_798_754_400) // 2026-12-31 22:00 UTC
        let style = Date.FormatStyle(locale: Locale(identifier: "en_US")).day()
        XCTAssertEqual(time.formattedInAppTimeZone(style, timeZone: TimeZone(identifier: "America/New_York")!), "31")
        XCTAssertEqual(time.formattedInAppTimeZone(style, timeZone: TimeZone(identifier: "Europe/Warsaw")!), "31")
        XCTAssertEqual(time.formattedInAppTimeZone(style, timeZone: TimeZone(identifier: "Asia/Tokyo")!), "1")
    }
}
