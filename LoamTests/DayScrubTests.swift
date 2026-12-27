import XCTest
@testable import Loam

final class DayScrubTests: XCTestCase {
    func testOnlyTheIndicatorMovesTheListAlongWithTheFinger() {
        XCTAssertEqual(DayScrub.drag(fingerDelta: 10, offsetDelta: 60), .indicator)
        XCTAssertEqual(DayScrub.drag(fingerDelta: -10, offsetDelta: -60), .indicator)
        XCTAssertEqual(DayScrub.drag(fingerDelta: -30, offsetDelta: 30), .content)
        XCTAssertEqual(DayScrub.drag(fingerDelta: 30, offsetDelta: -30), .content)
        XCTAssertEqual(DayScrub.drag(fingerDelta: 2, offsetDelta: 60), .undecided)
    }

    func testContentPositionReachesBothEndsOfTheList() {
        func contentY(_ offset: CGFloat) -> CGFloat? {
            DayScrub.contentY(offset: offset, minOffset: -100, maxOffset: 1300, contentHeight: 2000)
        }
        XCTAssertEqual(contentY(-100), 0)
        XCTAssertEqual(contentY(600), 1000)
        XCTAssertEqual(contentY(1300), 1999)
        XCTAssertEqual(contentY(-150), 0, "Pulled past the top")
        XCTAssertNil(DayScrub.contentY(offset: 0, minOffset: 0, maxOffset: 0, contentHeight: 300), "Nothing to scroll")
    }

    func testDaysAreFoundBetweenTheSectionsAroundThem() {
        // Two cards above three days, one note below.
        let days = (0..<6).map { DayScrub.dayPosition(section: $0, sectionCount: 6, dayCount: 3, sectionsAfterDays: 1) }
        XCTAssertEqual(days, [-1, -1, 0, 1, 2, 3])
    }

    func testPricierDaysTapHarder() {
        let intensities = DayScrub.intensities(dayTotals: [0, 2500, 10_000, -500])
        XCTAssertEqual(intensities[0], 0.35, accuracy: 0.001)
        XCTAssertEqual(intensities[1], 0.675, accuracy: 0.001)
        XCTAssertEqual(intensities[2], 1, accuracy: 0.001)
        XCTAssertEqual(intensities[3], 0.35, accuracy: 0.001)
        XCTAssertEqual(DayScrub.intensities(dayTotals: [0, 0]), [0.35, 0.35])
    }

    func testAFastDragTapsWithTheStrongestDayPassed() {
        let intensities: [CGFloat] = [0.4, 1, 0.5]
        XCTAssertEqual(DayScrub.intensity(from: -1, to: 0, in: intensities), 0.4)
        XCTAssertEqual(DayScrub.intensity(from: 0, to: 2, in: intensities), 1)
        XCTAssertEqual(DayScrub.intensity(from: 2, to: 1, in: intensities), 1)
        XCTAssertEqual(DayScrub.intensity(from: 1, to: 0, in: intensities), 0.4)
        XCTAssertNil(DayScrub.intensity(from: 1, to: 1, in: intensities))
    }

    func testMovingInAndOutOfTheSectionsAroundTheDays() {
        let intensities: [CGFloat] = [0.4, 1, 0.5]
        XCTAssertEqual(DayScrub.intensity(from: 3, to: 2, in: intensities), 0.5, "Up from the notes below")
        XCTAssertNil(DayScrub.intensity(from: 2, to: 3, in: intensities), "Down into the notes")
        XCTAssertNil(DayScrub.intensity(from: 0, to: -1, in: intensities), "Up into the cards above")
        XCTAssertEqual(DayScrub.intensity(from: 0, to: 3, in: intensities), 1, "Past every day left")
    }
}
