import Foundation

enum AppPreferences {
    static let defaultCurrencyKey = "loam.defaultCurrency"
    static let timeZoneKey = "loam.timeZone"

    static let supportedCurrencies = ["PLN", "EUR", "USD"]

    static let fallbackCurrencyCode = "PLN"

    /// New expenses use it and Home totals convert into it. Existing expenses keep their own currency.
    static var defaultCurrencyCode: String {
        let saved = UserDefaults.standard.string(forKey: defaultCurrencyKey) ?? fallbackCurrencyCode
        return supportedCurrencies.contains(saved.uppercased()) ? saved.uppercased() : fallbackCurrencyCode
    }

    /// An empty identifier means follow the device's current time zone.
    static func timeZone(for identifier: String) -> TimeZone {
        guard !identifier.isEmpty, let zone = TimeZone(identifier: identifier) else {
            return .current
        }
        return zone
    }

    static var timeZone: TimeZone {
        timeZone(for: UserDefaults.standard.string(forKey: timeZoneKey) ?? "")
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static let smartApplePayKey = "loam.smartApplePaySuggestions"

    /// Whether Apple Pay payments learn categories from past choices, use Apple's on-device model
    /// and get tidied merchant names. On unless the member turned it off; off keeps Wallet's name
    /// and the keyword-based category. Read by the payment shortcut, so it's per device.
    static var smartApplePaySuggestions: Bool {
        get { UserDefaults.standard.object(forKey: smartApplePayKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: smartApplePayKey) }
    }

    /// Whether this account lets receipt photos be read by the server's model; nil until asked.
    static func receiptAIChoice(for userId: UUID, defaults: UserDefaults = .standard) -> Bool? {
        defaults.object(forKey: receiptAIKey(userId)) as? Bool
    }

    static func setReceiptAIChoice(_ allowed: Bool, for userId: UUID, defaults: UserDefaults = .standard) {
        defaults.set(allowed, forKey: receiptAIKey(userId))
    }

    private static func receiptAIKey(_ userId: UUID) -> String { "loam.receiptAI.\(userId.uuidString)" }

    static func currencyName(_ code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code) ?? code
    }

    static func timeZoneName(_ identifier: String) -> String {
        guard !identifier.isEmpty else { return String(localized: "Device time zone") }
        return TimeZone(identifier: identifier)?.localizedName(for: .standard, locale: .current) ?? identifier
    }
}
