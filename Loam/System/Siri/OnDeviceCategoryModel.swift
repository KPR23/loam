import Foundation
import FoundationModels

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
