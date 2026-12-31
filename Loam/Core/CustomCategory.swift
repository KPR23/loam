import Foundation
import SwiftUI

/// A category a Pro member made. Expenses in it are filed under `.other`, so
/// anything that only knows built-in categories still works; everyone on the
/// expense sees the custom name, icon and color.
struct CustomCategory: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var ownerId: UUID
    var name: String
    var symbol: String
    var colorHex: String

    var color: Color { Color(categoryHex: colorHex) ?? ExpenseCategory.other.defaultColor }

    enum CodingKeys: String, CodingKey {
        case id
        case ownerId = "owner_id"
        case name
        case symbol
        case colorHex = "color_hex"
    }
}

/// What an expense is filed under: a built-in category or a custom one.
enum SpendCategory: Hashable, Identifiable, Sendable {
    case builtIn(ExpenseCategory)
    case custom(CustomCategory)

    var id: String {
        switch self {
        case let .builtIn(category): category.rawValue
        case let .custom(category): category.id.uuidString
        }
    }

    /// The category stored in the expense's `category` column.
    var builtInCategory: ExpenseCategory {
        switch self {
        case let .builtIn(category): category
        case .custom: .other
        }
    }

    var customCategory: CustomCategory? {
        if case let .custom(category) = self { return category }
        return nil
    }

    var displayName: String {
        switch self {
        case let .builtIn(category): category.displayName
        case let .custom(category): category.name
        }
    }

    var systemImage: String {
        switch self {
        case let .builtIn(category): category.systemImage
        case let .custom(category): category.symbol
        }
    }

    var color: Color {
        switch self {
        case let .builtIn(category): category.color
        case let .custom(category): category.color
        }
    }
}
