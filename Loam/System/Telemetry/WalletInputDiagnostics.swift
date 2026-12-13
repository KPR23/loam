import Foundation
import UIKit

/// What the Apple Pay automation actually handed Loam, reduced to its shape so it explains a
/// "Wallet didn't send the amount" without carrying the amount, merchant or card.
struct WalletInputDiagnostics {
    let amountProblem: String
    /// The raw currency code if it's one Loam supports, otherwise "other" or "none".
    let currency: String
    let hasMerchant: Bool
    let locale: String
    let deviceLocked: Bool

    @MainActor
    init(amount: Double?, currencyCode: String?, merchant: String?) {
        amountProblem = WalletPayment.amountProblem(amount)
        let code = currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        currency = code.isEmpty ? "none" : (AppPreferences.supportedCurrencies.contains(code) ? code : "other")
        hasMerchant = merchant?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        locale = Locale.current.identifier
        deviceLocked = !UIApplication.shared.isProtectedDataAvailable
    }

    var properties: [String: Any] {
        ["amount_problem": amountProblem, "currency": currency, "has_merchant": hasMerchant,
         "locale": locale, "device_locked": deviceLocked]
    }
}
