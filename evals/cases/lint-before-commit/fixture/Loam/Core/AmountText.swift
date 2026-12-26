import Foundation

enum AmountText {
    static func grosze(_ amount: Decimal) -> Int {
        NSDecimalNumber(decimal: amount * 100).intValue
    }
}
