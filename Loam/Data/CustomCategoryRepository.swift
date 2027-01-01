import Foundation
import Supabase

struct CustomCategoryData: Sendable {
    var categories: [CustomCategory]
    var hidden: Set<ExpenseCategory>
    var order: [String] = []
}

protocol CustomCategoryRepository: Sendable {
    func load(userId: UUID) async throws -> CustomCategoryData
    func save(_ category: CustomCategory, userId: UUID) async throws
    func delete(_ category: CustomCategory, userId: UUID) async throws
    func setHidden(_ hidden: Set<ExpenseCategory>, userId: UUID) async throws
    func setOrder(_ keys: [String], userId: UUID) async throws
}

actor SupabaseCustomCategoryRepository: CustomCategoryRepository {
    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    func load(userId: UUID) async throws -> CustomCategoryData {
        struct HiddenRow: Decodable { let category: String }
        struct OrderRow: Decodable { let keys: [String] }
        async let categories: [CustomCategory] = client.from("custom_category")
            .select("id, owner_id, name, symbol, color_hex")
            .eq("owner_id", value: userId)
            .execute().value
        async let hiddenRows: [HiddenRow] = client.from("hidden_category")
            .select("category")
            .execute().value
        async let orderRows: [OrderRow] = client.from("category_order")
            .select("keys")
            .execute().value
        return try await CustomCategoryData(
            categories: categories,
            hidden: Set(hiddenRows.compactMap { ExpenseCategory(rawValue: $0.category) }),
            order: orderRows.first?.keys ?? []
        )
    }

    func save(_ category: CustomCategory, userId: UUID) async throws {
        _ = userId
        struct Params: Encodable {
            let pId: UUID; let pName: String; let pSymbol: String; let pColorHex: String
            enum CodingKeys: String, CodingKey { case pId = "p_id", pName = "p_name", pSymbol = "p_symbol", pColorHex = "p_color_hex" }
        }
        let _: UUID = try await client.rpc("save_custom_category", params: Params(
            pId: category.id, pName: category.name, pSymbol: category.symbol, pColorHex: category.colorHex
        )).execute().value
    }

    func delete(_ category: CustomCategory, userId: UUID) async throws {
        _ = userId
        struct Params: Encodable { let pId: UUID; enum CodingKeys: String, CodingKey { case pId = "p_id" } }
        try await client.rpc("delete_custom_category", params: Params(pId: category.id)).execute()
    }

    func setHidden(_ hidden: Set<ExpenseCategory>, userId: UUID) async throws {
        _ = userId
        struct Params: Encodable { let pCategories: [String]; enum CodingKeys: String, CodingKey { case pCategories = "p_categories" } }
        try await client.rpc("set_hidden_categories", params: Params(pCategories: hidden.map(\.rawValue).sorted())).execute()
    }

    func setOrder(_ keys: [String], userId: UUID) async throws {
        _ = userId
        struct Params: Encodable { let pKeys: [String]; enum CodingKeys: String, CodingKey { case pKeys = "p_keys" } }
        try await client.rpc("set_category_order", params: Params(pKeys: keys)).execute()
    }
}

/// Demo accounts keep their categories on the device. Deleting one files its
/// expenses under Other, like the server does.
struct LocalCustomCategoryRepository: CustomCategoryRepository {
    private static let categoriesKey = "loam.local.customCategories"

    private static func hiddenKey(_ userId: UUID) -> String { "loam.local.hiddenCategories.\(userId.uuidString)" }
    private static func orderKey(_ userId: UUID) -> String { "loam.local.categoryOrder.\(userId.uuidString)" }

    func load(userId: UUID) async throws -> CustomCategoryData {
        let hidden = (UserDefaults.standard.stringArray(forKey: Self.hiddenKey(userId)) ?? []).compactMap(ExpenseCategory.init(rawValue:))
        return CustomCategoryData(
            categories: Self.stored().filter { $0.ownerId == userId },
            hidden: Set(hidden),
            order: UserDefaults.standard.stringArray(forKey: Self.orderKey(userId)) ?? []
        )
    }

    func save(_ category: CustomCategory, userId: UUID) async throws {
        var all = Self.stored()
        if let index = all.firstIndex(where: { $0.id == category.id }) {
            all[index] = category
        } else {
            all.append(category)
        }
        Self.store(all)
        try await ExpenseRepositoryFactory.localRepository.replaceCustomCategory(id: category.id, with: category)
    }

    func delete(_ category: CustomCategory, userId: UUID) async throws {
        Self.store(Self.stored().filter { $0.id != category.id })
        try await ExpenseRepositoryFactory.localRepository.replaceCustomCategory(id: category.id, with: nil)
    }

    func setHidden(_ hidden: Set<ExpenseCategory>, userId: UUID) async throws {
        UserDefaults.standard.set(hidden.map(\.rawValue).sorted(), forKey: Self.hiddenKey(userId))
    }

    func setOrder(_ keys: [String], userId: UUID) async throws {
        UserDefaults.standard.set(keys, forKey: Self.orderKey(userId))
    }

    /// Forgets a deleted demo account's categories, hidden categories and picker order.
    static func removeData(for userId: UUID) {
        let kept = stored().filter { $0.ownerId != userId }
        if kept.isEmpty { UserDefaults.standard.removeObject(forKey: categoriesKey) } else { store(kept) }
        UserDefaults.standard.removeObject(forKey: hiddenKey(userId))
        UserDefaults.standard.removeObject(forKey: orderKey(userId))
    }

    private static func stored() -> [CustomCategory] {
        guard let data = UserDefaults.standard.data(forKey: categoriesKey) else { return [] }
        return (try? JSONDecoder().decode([CustomCategory].self, from: data)) ?? []
    }

    private static func store(_ categories: [CustomCategory]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(categories), forKey: categoriesKey)
    }
}
