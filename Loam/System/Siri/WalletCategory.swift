import Foundation

/// Picks the category for a Wallet payment that came without one, in two stages.
/// The payment is saved right away with the quick answer:
/// 1. the category the member last chose for this merchant,
/// 2. the merchant keyword list,
/// 3. Other.
/// Only when neither of the first two knew the merchant does Apple's on-device model, where the
/// iPhone has Apple Intelligence, get its turn afterwards, in the background (`modelPick`). It takes
/// as long as it needs, then updates the expense and records the change in its history.
/// Every answer is one of the categories the member's picker offers, so a hidden or deleted
/// category is never used.
@MainActor
struct WalletCategoryChain {
    /// The picker's categories for this account.
    var options: (UUID) -> [SpendCategory]
    /// `SpendCategory.id` of the category last chosen for this merchant.
    var remembered: (String, UUID) -> String?
    /// Nil when the model isn't available, takes too long or has no answer.
    var model: (String, Money, [SpendCategory]) async -> SpendCategory?

    /// Tests replace it so they never depend on the machine's model.
    static var current = WalletCategoryChain.live

    static let live = WalletCategoryChain(
        options: { userId in
            CustomCategoryStore.shared.loadSavedCopyIfNeeded(userId: userId)
            return CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
        },
        remembered: { merchant, userId in MerchantCategoryMemory.standard.categoryId(for: merchant, userId: userId) },
        model: { merchant, money, options in
            guard !LaunchEnvironment.isAutomatedTest else { return nil }
            return await OnDeviceCategoryModel.category(for: merchant, money: money, options: options)
        }
    )

    /// The category to save with, and whether the model should still look at it afterwards.
    func quickPick(merchant: String, userId: UUID) -> (category: SpendCategory, needsModel: Bool) {
        let options = options(userId)
        func offered(_ id: String) -> SpendCategory? { options.first { $0.id == id } }

        if let id = remembered(merchant, userId), let category = offered(id) {
            return (category, false)
        }
        let guess = MerchantCategory.guess(for: merchant)
        if guess != .other, let category = offered(guess.rawValue) {
            return (category, false)
        }
        return (.builtIn(.other), true)
    }

    /// The model's category for a payment the quick pick couldn't place; nil when it has none
    /// (no Apple Intelligence, no answer, or Other).
    func modelPick(merchant: String, money: Money, userId: UUID) async -> SpendCategory? {
        let options = options(userId)
        guard let answer = await model(merchant, money, options),
              let category = options.first(where: { $0.id == answer.id }),
              category != .builtIn(.other) else { return nil }
        return category
    }
}
