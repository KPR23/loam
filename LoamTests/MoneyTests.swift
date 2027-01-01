import SwiftUI
import XCTest
@testable import Loam

final class MoneyTests: XCTestCase {
    func testParsesDotAndCommaDecimals() {
        XCTAssertEqual(Money(majorString: "12.34")?.amountMinor, 1234)
        XCTAssertEqual(Money(majorString: "12,5")?.amountMinor, 1250)
        XCTAssertEqual(Money(majorString: " 7 ")?.amountMinor, 700)
        XCTAssertEqual(Money(majorString: "12,")?.amountMinor, 1200, "A trailing separator means whole units")
    }

    func testRejectsMalformedInput() {
        XCTAssertNil(Money(majorString: ""))
        XCTAssertNil(Money(majorString: "1.234"))
        XCTAssertNil(Money(majorString: ",5"))
        XCTAssertNil(Money(majorString: "12a"))
        XCTAssertNil(Money(majorString: "12 zł"))
        XCTAssertNil(Money(majorString: "-12"))
        XCTAssertNil(Money(majorString: "12;34"))
        XCTAssertNil(Money(majorString: "1,234.50"))
    }

    func testRejectsAmountsTooLargeToStoreInsteadOfCrashing() {
        // 19 digits fit in Int, but not once converted to minor units.
        XCTAssertNil(Money(majorString: "9223372036854775807"))
        XCTAssertNil(Money(majorString: "92233720368547758,08"))
    }

    func testCurrencyCodeIsNormalized() {
        XCTAssertEqual(Money(amountMinor: 1, currencyCode: "eur").currencyCode, "EUR")
        XCTAssertEqual(Money(majorString: "1", currencyCode: "usd")?.currencyCode, "USD")
    }

    func testArithmeticAndOrdering() {
        let a = Money(amountMinor: 100, currencyCode: "PLN")
        let b = Money(amountMinor: 50, currencyCode: "PLN")
        XCTAssertEqual((a + b).amountMinor, 150)
        XCTAssertEqual((b - a).amountMinor, -50)
        XCTAssertLessThan(b, a)
    }

    func testSanitizeTypingInputKeepsOneCommaAndTwoFractionDigits() {
        XCTAssertEqual(Money.sanitizeTypingInput("12a.3b4c5"), "12,34")
        XCTAssertEqual(Money.sanitizeTypingInput("..,,5"), "0,5")
        XCTAssertEqual(Money.sanitizeTypingInput("1,2,3"), "1,23")
        XCTAssertEqual(Money.sanitizeTypingInput(""), "")
    }

    func testTypingStopsAtTheLargestAmount() {
        XCTAssertEqual(Money.typedAmount("9999999.99", replacing: "9999999,9"), "9999999,99")
        XCTAssertEqual(Money.typedAmount("12345678", replacing: "1234567"), "1234567")
        XCTAssertEqual(Money.typedAmount("123456789012,99", replacing: "42"), "42", "A pasted amount was cut to another one")
        XCTAssertEqual(Money.typedAmount("99999999999999999999", replacing: ""), "", "More digits than fit in Int")
        XCTAssertEqual(Money.typedAmount("", replacing: "42"), "")
    }

    func testAStoredAmountOverTheLimitCanBeShortened() {
        XCTAssertEqual(Money.typedAmount("12000000,5", replacing: "12000000,50"), "12000000,5")
        XCTAssertEqual(Money.typedAmount("120000000", replacing: "12000000"), "12000000")
    }
}

final class MoneyFormatterTests: XCTestCase {
    private let english = Locale(identifier: "en_US_POSIX")

    func testHeroAmountDropsFractionOnlyForWholeUnits() {
        XCTAssertEqual(MoneyFormatter.heroAmount(from: Money(amountMinor: 250_00), locale: english), "250")
        XCTAssertEqual(MoneyFormatter.heroAmount(from: Money(amountMinor: 250_40), locale: english), "250.40")
    }

    func testHeroAmountStylesTheFractionAndSeparatorLikeTheCurrency() {
        func parts(_ amountMinor: Int, _ locale: String, isConverted: Bool = false) -> [String] {
            let hero = HeroAmount(
                Money(amountMinor: amountMinor), detailSize: 22, isConverted: isConverted, locale: Locale(identifier: locale)
            )
            let text = hero.amount
            XCTAssertEqual(hero.currency.swiftUI.font, Font.system(size: 22, weight: .semibold, design: .rounded))
            XCTAssertEqual(hero.currency.swiftUI.foregroundColor, HomeTheme.secondary.opacity(0.94))
            return text.runs.map { run in
                let color = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                if color != nil { XCTAssertEqual(run.attributes, hero.currency.runs.first?.attributes) }
                return (color == nil ? "" : "gray ") + String(text[run.range].characters)
            }
        }
        XCTAssertEqual(parts(166_68, "pl_PL", isConverted: true), ["≈166", "gray ,68"])
        XCTAssertEqual(parts(1_234_50, "en_US"), ["1,234", "gray .50"])
        XCTAssertEqual(parts(250_00, "en_US"), ["250"])
        XCTAssertEqual(parts(1_234_00, "en_US"), ["1,234"])
    }

    func testCurrencyStringUsesTheMoneyCurrency() {
        let text = MoneyFormatter.string(from: Money(amountMinor: 12_50, currencyCode: "EUR"), locale: Locale(identifier: "en_US"))
        XCTAssertEqual(text, "12.50 €")
    }

    func testCurrencyStringPlacesTheSymbolByCurrencyNotLocale() {
        let poland = Locale(identifier: "en_PL")
        XCTAssertEqual(MoneyFormatter.string(from: Money(amountMinor: 12_50, currencyCode: "USD"), locale: poland), "$12,50")
        XCTAssertEqual(MoneyFormatter.string(from: Money(amountMinor: 12_00, currencyCode: "EUR"), locale: poland), "12 €")
        XCTAssertEqual(MoneyFormatter.string(from: Money(amountMinor: -12_50, currencyCode: "PLN"), locale: poland), "-12,50 zł")
    }

    func testEditableAmountShowsBothFractionDigitsOrNone() {
        XCTAssertEqual(MoneyFormatter.editableAmount(from: Money(amountMinor: 0)), "0")
        XCTAssertEqual(MoneyFormatter.editableAmount(from: Money(amountMinor: 12_00)), "12")
        XCTAssertEqual(MoneyFormatter.editableAmount(from: Money(amountMinor: 12_50)), "12,50")
        XCTAssertEqual(MoneyFormatter.editableAmount(from: Money(amountMinor: 12_05)), "12,05")
        XCTAssertEqual(MoneyFormatter.editableAmount(from: Money(amountMinor: 1_234_567_89)), "1234567,89")
    }

    /// Edit forms seed their text fields from stored amounts, and the field
    /// sanitizes and parses that text again on save. Grouped text broke this:
    /// "1,234.5" (en) was sanitized to "1,23", and "1 234,5" (pl) did not parse.
    func testEditableAmountRoundTripsThroughTypingAndParsing() {
        for amountMinor in [0, 5, 99_99, 1_000_00, 1_234_50, 12_345_67] {
            let money = Money(amountMinor: amountMinor)
            let text = Money.sanitizeTypingInput(MoneyFormatter.editableAmount(from: money))
            XCTAssertEqual(Money(majorString: text)?.amountMinor, amountMinor, "\(amountMinor) became \(text)")
        }
    }
}
