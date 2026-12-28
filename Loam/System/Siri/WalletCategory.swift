import Foundation
import FoundationModels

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

/// The category the member chose for each merchant (an expense's title), kept on this device per
/// account. It learns from expenses the member saves or edits, never from guesses.
///
/// - Each save is a vote, and the majority of the last `historyLength` votes for a merchant wins,
///   the newest one breaking a tie. One gift from the drugstore doesn't move the merchant for good.
/// - Changing an expense's category is a correction: it clears the older votes, so the very next
///   payment there already goes to the category chosen.
struct MerchantCategoryMemory {
    static let standard = MerchantCategoryMemory(defaults: .standard)
    /// Enough for anyone's regular places; the least recently chosen go first.
    static let limit = 500
    /// How many of a merchant's latest choices are counted.
    static let historyLength = 5

    let defaults: UserDefaults

    private struct Entry: Codable {
        /// The winning category, `SpendCategory.id`.
        var categoryId: String
        var chosenAt: Date
        /// The latest choices, oldest first. Missing in entries saved before votes existed.
        var recent: [String]?
    }

    func remember(
        _ category: SpendCategory, for merchant: String?, userId: UUID, correction: Bool = false, at date: Date = Date()
    ) {
        guard let key = merchant.flatMap(Self.key(for:)) else { return }
        var entries = load(userId: userId)
        var votes = correction ? [] : entries[key].map { $0.recent ?? [$0.categoryId] } ?? []
        votes.append(category.id)
        votes = Array(votes.suffix(Self.historyLength))
        entries[key] = Entry(categoryId: Self.winner(of: votes), chosenAt: date, recent: votes)
        if entries.count > Self.limit {
            let kept = entries.sorted { $0.value.chosenAt > $1.value.chosenAt }.prefix(Self.limit)
            entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.defaultsKey(userId))
    }

    func categoryId(for merchant: String, userId: UUID) -> String? {
        guard let key = Self.key(for: merchant) else { return nil }
        return load(userId: userId)[key]?.categoryId
    }

    /// The most common vote; of equal ones, the one chosen most recently. `votes` is oldest first.
    private static func winner(of votes: [String]) -> String {
        var counts: [String: Int] = [:]
        for vote in votes { counts[vote, default: 0] += 1 }
        let top = counts.values.max() ?? 0
        return votes.last { counts[$0] == top } ?? ""
    }

    /// The merchant's words without store numbers, so "ORLEN STACJA 123" and "Orlen Stacja 456"
    /// are one place. A name made only of numbers keeps them.
    static func key(for merchant: String) -> String? {
        let words = MerchantCategory.words(merchant)
        let named = words.filter { !$0.contains(where: \.isNumber) }
        let key = (named.isEmpty ? words : named).joined(separator: " ")
        return key.isEmpty ? nil : key
    }

    private static func defaultsKey(_ userId: UUID) -> String {
        "loam.merchantCategories.\(userId.uuidString.lowercased())"
    }

    private func load(userId: UUID) -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey(userId)),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }
}

/// Wallet payments whose category the on-device model still needs to choose. Kept on the device so
/// a lock-screen automation that runs out of background time can finish once Loam is open again.
enum PendingWalletCategoryCorrection {
    private static let payments = PendingWalletPayments(keyPrefix: "loam.pendingWalletCategory")

    static func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID) {
        guard payment.modelPending == true else { return }
        payments.remember(payment, expenseId: expenseId, userId: userId)
    }

    static func forget(expenseId: UUID, userId: UUID) {
        payments.forget(expenseId: expenseId, userId: userId)
    }

    /// Runs every remembered pick for this account. Call when Loam becomes active.
    @MainActor
    static func resumePending(userId: UUID) async {
        for entry in payments.all(userId: userId) {
            await LogWalletPaymentIntent.correctCategory(
                for: entry.payment, expenseId: entry.expenseId, userId: userId
            )
        }
    }
}

/// Wallet payments whose merchant name hasn't been tidied yet. The model often needs longer than a
/// lock-screen automation gets, so what is left gets one more, unhurried try once Loam is open.
enum PendingWalletMerchantCorrection {
    private static let payments = PendingWalletPayments(keyPrefix: "loam.pendingWalletMerchant")

    /// `found` is a correction that still has to reach the server, so a retry doesn't ask the model again.
    static func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID, found: WalletTitleCorrection? = nil) {
        guard payment.merchant != nil else { return }
        payments.remember(payment, expenseId: expenseId, userId: userId, foundName: found)
    }

    static func forget(expenseId: UUID, userId: UUID) {
        payments.forget(expenseId: expenseId, userId: userId)
    }

    /// Forgets a payment no name was found for. One an overlapping try did find still has to be sent.
    static func giveUp(expenseId: UUID, userId: UUID) {
        let isFound = payments.all(userId: userId).contains { $0.expenseId == expenseId && $0.foundName != nil }
        if !isFound { forget(expenseId: expenseId, userId: userId) }
    }

    /// Retries every remembered name for this account. Call when Loam becomes active.
    @MainActor
    static func resumePending(
        userId: UUID,
        using normalize: ((WalletPayment) async -> WalletTitleCorrection?)? = nil
    ) async {
        for entry in payments.all(userId: userId) {
            var answer = normalize
            if let found = entry.foundName { answer = { _ in found } }
            await LogWalletPaymentIntent.correctMerchant(
                for: entry.payment, expenseId: entry.expenseId, userId: userId, isLastTry: true, using: answer
            )
        }
    }
}

/// Saved Wallet payments that still wait for a correction, per account, in this device's defaults.
private struct PendingWalletPayments {
    struct Entry: Codable {
        var expenseId: UUID
        var payment: WalletPayment
        var foundName: WalletTitleCorrection?
    }

    let keyPrefix: String

    func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID, foundName: WalletTitleCorrection? = nil) {
        var entries = load(userId: userId)
        entries[expenseId.uuidString.lowercased()] = Entry(expenseId: expenseId, payment: payment, foundName: foundName)
        save(entries, userId: userId)
    }

    func forget(expenseId: UUID, userId: UUID) {
        var entries = load(userId: userId)
        guard entries.removeValue(forKey: expenseId.uuidString.lowercased()) != nil else { return }
        save(entries, userId: userId)
    }

    func all(userId: UUID) -> [Entry] {
        Array(load(userId: userId).values)
    }

    private func defaultsKey(_ userId: UUID) -> String {
        "\(keyPrefix).\(userId.uuidString.lowercased())"
    }

    private func load(userId: UUID) -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey(userId)),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }

    private func save(_ entries: [String: Entry], userId: UUID) {
        let key = defaultsKey(userId)
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// Asks Apple's on-device language model to file a payment. Only iOS 26 iPhones with Apple
/// Intelligence turned on have it; everywhere else, and on any error, this answers nil.
enum OnDeviceCategoryModel {
    /// The model runs after the payment is saved, so it can take its time. This only stops a hung
    /// session from holding the automation's background time.
    static let timeout: Duration = .seconds(60)

    @MainActor
    static func category(
        for merchant: String,
        money: Money,
        options: [SpendCategory],
        senderCategory: String? = nil,
        timeout: Duration = OnDeviceCategoryModel.timeout
    ) async -> SpendCategory? {
        if #available(iOS 26.0, *) {
            // Each choice is a name the model can answer with; the first of two equal names wins.
            var byLabel: [String: SpendCategory] = [:]
            var labels: [String] = []
            for option in options {
                let label = option.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, byLabel[label] == nil else { continue }
                byLabel[label] = option
                labels.append(label)
            }
            guard labels.count > 1 else { return nil }
            let amount = MoneyFormatter.string(from: money)
            // A built-in category comes with a description, since its name alone is easy to misread.
            let choices = labels.map { label in
                FoundationModelCategorizer.Choice(label: label, hint: byLabel[label]?.modelHint)
            }
            let label = await firstAnswer(within: timeout) {
                await FoundationModelCategorizer.label(
                    merchant: merchant, amount: amount, senderCategory: senderCategory, choices: choices
                )
            }
            return label.flatMap { byLabel[$0] }
        }
        return nil
    }

    /// The work's answer, or nil when it doesn't finish in time. The work is cancelled then,
    /// but nothing waits for it to stop.
    static func firstAnswer<Value: Sendable>(
        within timeout: Duration,
        _ work: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        let gate = AnswerGate<Value>()
        return await withCheckedContinuation { continuation in
            gate.start(continuation)
            let worker = Task {
                let value = await work()
                gate.finish(value)
            }
            Task {
                try? await Task.sleep(for: timeout)
                worker.cancel()
                gate.finish(nil)
            }
        }
    }

    /// Resumes the continuation once, with whichever answer arrives first.
    private final class AnswerGate<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value?, Never>?

        func start(_ continuation: CheckedContinuation<Value?, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func finish(_ value: Value?) {
            let pending = lock.withLock { () -> CheckedContinuation<Value?, Never>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(returning: value)
        }
    }
}

@available(iOS 26.0, *)
private enum FoundationModelCategorizer {
    static let instructions = """
        You file card payments into a personal budget. Given the merchant name from a card \
        payment and its amount, answer with the one category the payment most likely belongs to.

        Decide by what the merchant sells, not by who might use it: a toy shop is Shopping, \
        not Education; a clothes shop is Shopping, not Transport. Merchant names are often \
        shortened, in capitals, or include a store number or city. Use the descriptions of the \
        categories you are given. Categories without a description were named by the person, \
        so use their name as the meaning. Answer Other only when no category fits at all. \
        You may also be told the category someone else filed it under; treat it as a hint about \
        what it was, since their category names are not among your answers.

        Examples (answer with the matching category from the list you are given, by the name it has there):
        "LEGO Store" -> Shopping
        "UNIQLO Złote Tarasy" -> Shopping
        "Żabka Nkd0342" -> Groceries
        "Orlen Stacja 123" -> Transport
        "Starbucks" -> Dining
        "Apteka Gemini" -> Health
        "Booking.com" -> Travel
        """

    struct Choice: Sendable {
        let label: String
        let hint: String?
    }

    /// The sender's category is only a hint: the person who shared the expense filed it that way, in
    /// words that may not match any of the choices.
    static func prompt(merchant: String, amount: String, senderCategory: String?, choices: [Choice] = []) -> String {
        var prompt = "Merchant: \(merchant)\nAmount: \(amount)"
        if let senderCategory {
            prompt += "\nThe person who shared this expense filed it under: \(senderCategory)"
        }
        let described = choices.compactMap { choice in choice.hint.map { "- \(choice.label): \($0)" } }
        if !described.isEmpty {
            prompt += "\nCategories:\n" + choices.map { choice in
                choice.hint.map { "- \(choice.label): \($0)" } ?? "- \(choice.label)"
            }.joined(separator: "\n")
        }
        return prompt
    }

    /// One of the choices' labels, or nil when the model can't run here or fails.
    static func label(merchant: String, amount: String, senderCategory: String?, choices: [Choice]) async -> String? {
        let labels = choices.map(\.label)
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }
        do {
            let choice = DynamicGenerationSchema(name: "Category", anyOf: labels)
            let schema = try GenerationSchema(root: choice, dependencies: [])
            let session = LanguageModelSession(model: model, instructions: instructions)
            let response = try await session.respond(
                to: prompt(merchant: merchant, amount: amount, senderCategory: senderCategory, choices: choices),
                schema: schema,
                options: GenerationOptions(sampling: .greedy)
            )
            let label = try response.content.value(String.self)
            return labels.contains(label) ? label : nil
        } catch {
            return nil
        }
    }
}

/// Expenses the Apple Pay automation added that the member hasn't seen on Home yet. Kept on this
/// device and per account: "seen" means seen here, and a payment made twice with Loam closed
/// is still waiting the next time Home appears.
enum UnseenApplePayExpenses {
    static func remember(_ expenseId: UUID, userId: UUID) {
        let id = expenseId.uuidString.lowercased()
        var ids = load(userId: userId)
        guard !ids.contains(id) else { return }
        ids.append(id)
        save(ids, userId: userId)
    }

    /// The ones still unseen from `expenseIds`, whichever are loaded on Home right now.
    static func unseen(among expenseIds: [UUID], userId: UUID) -> Set<UUID> {
        let ids = Set(load(userId: userId))
        guard !ids.isEmpty else { return [] }
        return Set(expenseIds.filter { ids.contains($0.uuidString.lowercased()) })
    }

    static func markSeen(_ expenseIds: Set<UUID>, userId: UUID) {
        var ids = load(userId: userId)
        let before = ids.count
        let seen = Set(expenseIds.map { $0.uuidString.lowercased() })
        ids.removeAll { seen.contains($0) }
        if ids.count != before { save(ids, userId: userId) }
    }

    private static func defaultsKey(_ userId: UUID) -> String {
        "loam.unseenApplePay.\(userId.uuidString.lowercased())"
    }

    /// Oldest first.
    private static func load(userId: UUID) -> [String] {
        UserDefaults.standard.stringArray(forKey: defaultsKey(userId)) ?? []
    }

    private static func save(_ ids: [String], userId: UUID) {
        // A payment never reviewed shouldn't pile up forever; the oldest go first.
        UserDefaults.standard.set(Array(ids.suffix(200)), forKey: defaultsKey(userId))
    }
}

extension SpendCategory {
    /// What the on-device model is told a built-in category covers. English whatever the app's language,
    /// since the model reads it, nobody else; a custom category has none and goes by its name.
    var modelHint: String? {
        guard case let .builtIn(category) = self else { return nil }
        switch category {
        case .groceries: return "supermarkets, grocery and convenience stores, food and household basics"
        case .dining: return "restaurants, cafes, bars, fast food, takeaway and food delivery"
        case .transport: return "fuel, public transport, taxis, ride sharing, parking, tolls, car costs"
        case .housing: return "rent, mortgage, home repairs and maintenance"
        case .utilities: return "electricity, gas, water, internet, phone plans, subscriptions to services"
        case .health: return "pharmacies, doctors, dentists, drugstores, gym and sports medicine"
        case .entertainment: return "cinema, concerts, games, streaming, hobbies, events"
        case .shopping: return "clothes, shoes, toys, electronics, books, furniture and home goods, online shops, department stores"
        case .travel: return "hotels, flights, holiday rentals, tours, trips"
        case .other: return "only when nothing else fits"
        }
    }
}
