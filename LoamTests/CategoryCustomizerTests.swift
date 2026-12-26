import XCTest
@testable import Loam

final class CategoryCustomizerTests: XCTestCase {
    func testPickingTheBuiltInColorKeepsFollowingTheDefault() {
        let style = CategoryStyleOverride(colorHex: ExpenseCategory.groceries.defaultColorHex)
        XCTAssertNil(style.normalized(for: .groceries).colorHex)
        XCTAssertTrue(style.normalized(for: .groceries).isEmpty)
        let lowercased = CategoryStyleOverride(colorHex: ExpenseCategory.groceries.defaultColorHex.lowercased())
        XCTAssertNil(lowercased.normalized(for: .groceries).colorHex)
    }

    func testAnotherCategorysColorIsKept() {
        let hex = ExpenseCategory.dining.defaultColorHex
        let style = CategoryStyleOverride(name: "Food", colorHex: hex)
        XCTAssertEqual(style.normalized(for: .groceries), style)
    }
}
