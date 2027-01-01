import Foundation
import Observation

/// The signed-in member's own categories and the built-in ones they removed.
/// Only applied while the account has Loam Pro: without it, the picker shows
/// every built-in category and no custom ones, though existing expenses keep theirs.
@MainActor
@Observable
final class CustomCategoryStore {
    static let shared = CustomCategoryStore()
    static let maxCount = 50

    private(set) var categories: [CustomCategory] = []
    private(set) var hidden: Set<ExpenseCategory> = []
    /// Keys of the member's chosen order (`SpendCategory.id`); categories not listed follow the listed ones.
    private(set) var order: [String] = []
    private var userId: UUID?
    /// Set once this account's categories are in memory (from the server, offline copy, or a local write).
    /// An empty list is a valid Pro state, so emptiness alone must not mean "not loaded".
    @ObservationIgnored private var categoriesLoaded = false
    @ObservationIgnored private var hiddenWrite: Task<Void, Error>?
    @ObservationIgnored private var orderWrite: Task<Void, Error>?

    private init() {}

    /// The picker's choices: built-in categories that aren't hidden, then custom ones, in the member's order.
    func pickerOptions(isPro: Bool) -> [SpendCategory] {
        let builtIns = ExpenseCategory.allCases.filter { !isPro || $0 == .other || !hidden.contains($0) }
        let options = builtIns.map(SpendCategory.builtIn) + (isPro ? categories.map(SpendCategory.custom) : [])
        return isPro ? Self.sorted(options, by: order) : options
    }

    /// Listed categories first, in list order; the rest keep their relative order after them.
    nonisolated static func sorted(_ options: [SpendCategory], by order: [String]) -> [SpendCategory] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return options.enumerated()
            .sorted { lhs, rhs in
                let l = position[lhs.element.id] ?? Int.max, r = position[rhs.element.id] ?? Int.max
                return l != r ? l < r : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    func load(userId: UUID?) async {
        if userId != self.userId {
            categories = []; hidden = []; order = []; categoriesLoaded = false
        }
        self.userId = userId
        guard let userId else { return }
        let keepsCopy = !ExpenseRepositoryFactory.usesLocalStorage
        let loaded: CustomCategoryData
        if let fetched = try? await repository.load(userId: userId) {
            loaded = fetched
            if keepsCopy { saveCopy(userId: userId, data: fetched) }
        } else if keepsCopy, let saved = OfflineCache.load(SavedCategories.self, key: "categories", userId: userId) {
            // Offline, the categories as last loaded, so new expenses can still use them.
            loaded = CustomCategoryData(categories: saved.categories, hidden: saved.hidden, order: saved.order ?? [])
        } else {
            return
        }
        guard self.userId == userId else { return }
        apply(loaded)
    }

    func loadIfNeeded(userId: UUID) async {
        guard self.userId != userId || !categoriesLoaded else { return }
        await load(userId: userId)
    }

    /// Fills in the copy saved at the last load, without reaching the server, when this account's
    /// categories aren't loaded yet. A Wallet payment can arrive before any screen has loaded them.
    func loadSavedCopyIfNeeded(userId: UUID) {
        guard self.userId != userId || !categoriesLoaded,
              !ExpenseRepositoryFactory.usesLocalStorage,
              let saved = OfflineCache.load(SavedCategories.self, key: "categories", userId: userId) else { return }
        self.userId = userId
        apply(CustomCategoryData(categories: saved.categories, hidden: saved.hidden, order: saved.order ?? []))
    }

    private func apply(_ loaded: CustomCategoryData) {
        categories = loaded.categories.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        hidden = loaded.hidden
        order = loaded.order
        categoriesLoaded = true
    }

    private func saveCopy(userId: UUID, data: CustomCategoryData? = nil) {
        let data = data ?? CustomCategoryData(categories: categories, hidden: hidden, order: order)
        OfflineCache.save(
            SavedCategories(categories: data.categories, hidden: data.hidden, order: data.order),
            key: "categories",
            userId: userId
        )
    }

    private struct SavedCategories: Codable {
        var categories: [CustomCategory]
        var hidden: Set<ExpenseCategory>
        var order: [String]?
    }

    /// Creates or updates one of the member's categories; the owner is always the signed-in member.
    func save(_ category: CustomCategory) async throws {
        guard let userId else { return }
        var category = category
        category.ownerId = userId
        try await repository.save(category, userId: userId)
        await load(userId: userId)
    }

    /// Nothing can be deleted from the demo.
    func delete(_ category: CustomCategory) async throws {
        guard let userId, userId != DemoAccount.userId else { return }
        try await repository.delete(category, userId: userId)
        await load(userId: userId)
    }

    /// Each call replaces the whole list on the server, so calls run one at a time and each
    /// starts from the list the previous one saved; otherwise two quick removals would undo one another.
    func setHidden(_ category: ExpenseCategory, _ isHidden: Bool) async throws {
        guard let userId, userId != DemoAccount.userId, category != .other else { return }
        while let running = hiddenWrite { _ = await running.result }
        guard self.userId == userId else { return }
        let write = Task { [self] in
            var updated = hidden
            if isHidden { updated.insert(category) } else { updated.remove(category) }
            try await repository.setHidden(updated, userId: userId)
            guard self.userId == userId else { return }
            hidden = updated
            categoriesLoaded = true
            if !ExpenseRepositoryFactory.usesLocalStorage { saveCopy(userId: userId) }
        }
        hiddenWrite = write
        defer { if hiddenWrite == write { hiddenWrite = nil } }
        try await write.value
    }

    /// Saves the picker order; `options` is the whole visible list in its new order.
    func setOrder(_ options: [SpendCategory]) async throws {
        guard let userId else { return }
        while let running = orderWrite { _ = await running.result }
        guard self.userId == userId else { return }
        let keys = options.map(\.id)
        let write = Task { [self] in
            try await repository.setOrder(keys, userId: userId)
            guard self.userId == userId else { return }
            order = keys
            categoriesLoaded = true
            if !ExpenseRepositoryFactory.usesLocalStorage { saveCopy(userId: userId) }
        }
        orderWrite = write
        defer { if orderWrite == write { orderWrite = nil } }
        try await write.value
    }

    private var repository: any CustomCategoryRepository {
        ExpenseRepositoryFactory.usesLocalStorage
            ? LocalCustomCategoryRepository()
            : SupabaseCustomCategoryRepository(client: SupabaseClientProvider.shared!)
    }
}
