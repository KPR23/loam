import Foundation
import RevenueCat

extension Package {
    var paywallTitle: String {
        switch packageType {
        case .monthly: String(localized: "plan-monthly", defaultValue: "Monthly", comment: "A plan's name on the paywall's plan switch")
        case .annual: String(localized: "plan-yearly", defaultValue: "Yearly", comment: "A plan's name on the paywall's plan switch")
        default: storeProduct.localizedTitle
        }
    }

    /// The length each renewal is billed for, as in "99,99 zł/year" or "29,99 zł/3 months".
    /// Read from the product, since the offering can gain packages without an app update.
    var billingPeriod: String? {
        guard let period = storeProduct.subscriptionPeriod else { return nil }
        let count = period.value
        switch period.unit {
        case .day: return String(localized: "billing-period-day \(count)", comment: "How often a plan is billed, after a price and a slash: day, 3 days")
        case .week: return String(localized: "billing-period-week \(count)", comment: "How often a plan is billed, after a price and a slash: week, 3 weeks")
        case .month: return String(localized: "billing-period-month \(count)", comment: "How often a plan is billed, after a price and a slash: month, 3 months")
        case .year: return String(localized: "billing-period-year \(count)", comment: "How often a plan is billed, after a price and a slash: year, 2 years")
        @unknown default: return nil
        }
    }
}

extension StoreProductDiscount {
    /// "2 weeks", "1 year": the offer's whole length, to go inside a sentence.
    var durationText: String {
        var count = subscriptionPeriod.value * numberOfPeriods
        var unit = subscriptionPeriod.unit
        if unit == .day, count % 7 == 0 {
            count /= 7
            unit = .week
        }
        switch unit {
        case .week: return String(localized: "trial-length-week \(count)", comment: "A free trial's length inside a sentence: 1 week, 2 weeks")
        case .month: return String(localized: "trial-length-month \(count)", comment: "A free trial's length inside a sentence: 1 month, 3 months")
        case .year: return String(localized: "trial-length-year \(count)", comment: "A free trial's length inside a sentence: 1 year, 2 years")
        default: return String(localized: "trial-length-day \(count)", comment: "A free trial's length inside a sentence: 1 day, 3 days")
        }
    }
}

extension PackageType {
    /// Cheapest commitment first, like the plan order on the App Store.
    var paywallOrder: Int {
        switch self {
        case .monthly: 0
        case .annual: 1
        default: 2
        }
    }
}
