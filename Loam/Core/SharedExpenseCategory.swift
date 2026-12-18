import Foundation

/// A category is personal: each person files their own share of a shared expense under their own
/// category. These pick it for someone who just accepted an expense, from what the sender filed it under.

extension SpendCategory {
    /// How the category reads to someone else: a built-in's stock name (the member's own renaming
    /// of it means nothing to another person) or a custom category's own name.
    var sharedLabel: String {
        switch self {
        case let .builtIn(category): category.defaultDisplayName
        case let .custom(category): category.name
        }
    }
}

/// The category the member last chose for each category a sender used, kept on this device per account.
/// It learns only from the member's own choices, never from guesses, so one correction teaches every
/// later expense filed the same way, however the sender (or a translation) names it.
struct ShareCategoryMemory {
    static let standard = ShareCategoryMemory(defaults: .standard)
    static let limit = 200

    let defaults: UserDefaults

    private struct Entry: Codable {
        var categoryId: String
        var chosenAt: Date
    }

    func remember(_ category: SpendCategory, forSender sender: SpendCategory, userId: UUID, at date: Date = Date()) {
        var entries = load(userId: userId)
        entries[Self.key(for: sender)] = Entry(categoryId: category.id, chosenAt: date)
        if entries.count > Self.limit {
            let kept = entries.sorted { $0.value.chosenAt > $1.value.chosenAt }.prefix(Self.limit)
            entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.defaultsKey(userId))
    }

    /// `SpendCategory.id` of the category chosen for this sender category.
    func categoryId(forSender sender: SpendCategory, userId: UUID) -> String? {
        load(userId: userId)[Self.key(for: sender)]?.categoryId
    }

    /// A built-in category by its key; a custom one by its name, since ids differ per person.
    static func key(for sender: SpendCategory) -> String {
        switch sender {
        case let .builtIn(category): "builtin:\(category.rawValue)"
        case let .custom(category): "custom:\(normalized(category.name))"
        }
    }

    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func defaultsKey(_ userId: UUID) -> String {
        "loam.shareCategories.\(userId.uuidString.lowercased())"
    }

    private func load(userId: UUID) -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey(userId)),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }
}

/// Picks the member's own category for an expense someone shared with them, in this order:
/// 1. the category they chose last time for what the sender filed it under,
/// 2. the same built-in category, or one of their own with the sender's name,
/// 3. Apple's on-device model, given the title, merchant and the sender's category as hidden context,
/// 4. Other.
/// Every answer is one of the categories the member's picker offers, so a hidden or deleted
/// category is never used.
@MainActor
struct ShareCategoryResolver {
    /// The picker's categories for this account.
    var options: (UUID) -> [SpendCategory]
    /// `SpendCategory.id` the member chose for this sender category.
    var remembered: (SpendCategory, UUID) -> String?
    /// What the model picked, or nil when it isn't available, takes too long or has no answer.
    var model: (_ name: String, Money, _ options: [SpendCategory], _ senderCategory: String) async -> SpendCategory?

    /// Tests replace it so they never depend on the machine's model.
    static var current = ShareCategoryResolver.live

    static let live = ShareCategoryResolver(
        options: { userId in
            CustomCategoryStore.shared.loadSavedCopyIfNeeded(userId: userId)
            return CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
        },
        remembered: { sender, userId in ShareCategoryMemory.standard.categoryId(forSender: sender, userId: userId) },
        model: { name, money, options, sender in
            // Each person decides on their own device whether Apple Intelligence files their expenses.
            guard !LaunchEnvironment.isAutomatedTest, AppPreferences.smartApplePaySuggestions else { return nil }
            return await OnDeviceCategoryModel.category(
                for: name, money: money, options: options, senderCategory: sender, timeout: .seconds(15)
            )
        }
    )

    func resolve(_ expense: ExpenseRecord, for userId: UUID) async -> SpendCategory {
        let options = options(userId)
        func offered(_ id: String) -> SpendCategory? { options.first { $0.id == id } }

        let sender = expense.spendCategory
        if let id = remembered(sender, userId), let category = offered(id) { return category }
        switch sender {
        case let .builtIn(category):
            if category != .other, let same = offered(category.rawValue) { return same }
        case let .custom(category):
            let senderName = ShareCategoryMemory.normalized(category.name)
            if let same = options.first(where: { $0.customCategory.map { ShareCategoryMemory.normalized($0.name) == senderName } ?? false }) {
                return same
            }
        }
        let name = [expense.title, expense.merchant]
            .compactMap(ExpenseName.trimmed)
            .joined(separator: ", ")
        guard !name.isEmpty || sender != .builtIn(.other) else { return .builtIn(.other) }
        let answer = await model(name.isEmpty ? sender.sharedLabel : name, expense.share(for: userId), options, sender.sharedLabel)
        // The member may have hidden or removed a category while the model ran, so check the current list.
        let current = self.options(userId)
        if let answer, let category = current.first(where: { $0.id == answer.id }), category != .builtIn(.other) { return category }
        return .builtIn(.other)
    }
}
