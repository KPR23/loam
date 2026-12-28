import SwiftUI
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

    func testNoTwoPaletteColorsShareAShade() {
        let shades = CategoryStyleOptions.colors.compactMap { Color(categoryHex: $0.hex) }
        XCTAssertEqual(Set(shades).count, CategoryStyleOptions.colors.count)
    }

    func testAColorOutsideThePaletteKeepsItsShade() {
        XCTAssertEqual(Color(categoryHex: "8B5A2B"), Color(hex: "8B5A2B"))
        XCTAssertNil(Color(categoryHex: "not a color"))
    }
}
