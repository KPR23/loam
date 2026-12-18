import Foundation

enum SplitExpenseMode: String, CaseIterable, Identifiable, Sendable {
    case equal
    case percentage
    case exactAmount
    /// The whole expense on one chosen person (the others owe nothing). Counted as exact amounts once
    /// saved, so only the split form knows about it.
    case allOnOne

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .equal: String(localized: "Split equally")
        case .percentage: String(localized: "By percentage")
        case .exactAmount: String(localized: "By exact amount")
        case .allOnOne: String(localized: "All on…")
        }
    }

    var systemImage: String {
        switch self {
        case .equal: "equal.circle"
        case .percentage: "percent"
        case .exactAmount: "number"
        case .allOnOne: "person.crop.circle.badge.checkmark"
        }
    }
}
