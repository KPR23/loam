#if ASK_LOAM
import Foundation
import Observation

struct AskLoamMessage: Identifiable {
    enum Content {
        case question(String)
        case answer(SpendingAnswer)
        case balances([PersonBalance])
        case notice(String)
    }

    let id = UUID()
    let content: Content
}

/// One conversation with Loam AI. `SpendingQuestionParser` reads a question, with the on-device model's help when
/// it can't; either way the numbers come from `SpendingQueryEngine`, never from the model, and all of it runs on the iPhone.
@MainActor
@Observable
final class AskLoamModel {
    private(set) var messages: [AskLoamMessage] = []
    private(set) var isWorking = false
    private(set) var suggestions: [SpendingSuggestion] = []
    /// The question answered last, which "and in November?" goes on from.
    private var lastQuery: SpendingQuery?

    func ask(_ text: String, userId: UUID?) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        await answer(question, userId: userId) { [lastQuery] userId in
            let categories = ExpenseCategory.allCases.map(SpendCategory.builtIn)
                + CustomCategoryStore.shared.categories.map(SpendCategory.custom)
            switch SpendingQuestionParser.read(question, categories: categories, previous: lastQuery, calendar: SpendingPeriodTitle.calendar) {
            case .unsupported:
                return .notice(String(localized: "I can't answer that one yet. I can add up, compare, rank and average your expenses for any period, category or shop."))
            case .unclear:
                guard let query = await OnDeviceSpendingQuestionModel.query(for: question, categories: categories) else {
                    return .notice(String(localized: "I didn't get that. Try “Where do I spend the most?” or “Groceries in November”."))
                }
                return try await self.content(for: query, userId: userId)
            case let .query(query):
                // A name that matches nothing stays in the answer as "no expenses match". Another reading could only
                // find something by leaving the name out without saying so.
                return try await self.content(for: query, userId: userId)
            }
        }
    }

    func ask(_ suggestion: SpendingSuggestion, userId: UUID?) async {
        await answer(suggestion.title, userId: userId) { userId in
            try await self.content(for: suggestion.query, userId: userId)
        }
    }

    /// Shows `question`, then what `work` finds.
    private func answer(
        _ question: String, userId: UUID?, work: (UUID) async throws -> AskLoamMessage.Content
    ) async {
        guard !isWorking else { return }
        messages.append(AskLoamMessage(content: .question(question)))
        suggestions = []
        guard let userId else {
            messages.append(AskLoamMessage(content: .notice(String(localized: "Sign in to ask about your spending."))))
            return
        }
        isWorking = true
        defer { isWorking = false }
        // Most answers take a moment at most; showing the loading state this long keeps it from flashing.
        let shortestWait = ContinuousClock.now.advanced(by: .milliseconds(600))
        let content: AskLoamMessage.Content
        do {
            content = try await work(userId)
        } catch {
            content = .notice(UserFacingError.message(for: error) ?? UserFacingError.fallback)
        }
        try? await Task.sleep(until: shortestWait, clock: .continuous)
        messages.append(AskLoamMessage(content: content))
        if case let .answer(answer) = content {
            lastQuery = answer.query
            suggestions = answer.isEmpty ? SpendingSuggestion.widening(answer.query) : SpendingSuggestion.following(answer.query)
        }
    }

    private func content(for query: SpendingQuery, userId: UUID) async throws -> AskLoamMessage.Content {
        guard query.kind != .balances else {
            let content = try await balances(with: query.filter, userId: userId)
            lastQuery = query
            return content
        }
        guard !query.isTooLong else {
            return .notice(String(localized: "I can look at up to three years at a time."))
        }
        let repository = ExpenseRepositoryFactory.make()
        let expenses = try await SpendingQueryEngine.load(query.months) { month in
            try await repository.fetchExpenses(for: userId, in: month)
        }
        await withTaskGroup(of: Void.self) { group in
            for month in SpendingQueryEngine.monthsNeedingRates(expenses) {
                group.addTask { await ExchangeRateStore.shared.ensureRates(for: month) }
            }
        }
        let (known, unknownWords) = query.leavingOutUnknownWords(in: expenses)
        var answer = SpendingQueryEngine.answer(
            known, expenses: expenses, userId: userId, rates: ExchangeRateStore.shared.rates, calendar: SpendingPeriodTitle.calendar
        )
        answer.unknownWords = unknownWords
        return .answer(answer)
    }

    private func balances(with filter: SpendingFilter, userId: UUID) async throws -> AskLoamMessage.Content {
        func isNamed(_ names: [String], _ balance: PersonBalance) -> Bool {
            names.contains { SpendingWords.all(of: $0, appearIn: SpendingWords.split(balance.displayName)) }
        }
        let names = filter.names
        let all = try await BalanceRepositoryFactory.make().fetchBalances(for: userId).balances
            .filter { $0.amountMinor != 0 && !isNamed(filter.excludedNames, $0) }
        guard !names.isEmpty else {
            guard !all.isEmpty else {
                return .notice(filter.excludedNames.isEmpty
                    ? String(localized: "You're settled up with everyone.") : String(localized: "You're settled up with everyone else."))
            }
            return .balances(all.sorted { $0.amountMinor > $1.amountMinor })
        }
        let found = all.filter { isNamed(names, $0) }
        guard !found.isEmpty else { return .notice(String(localized: "I found nothing to settle with “\(names.joined(separator: ", "))”.")) }
        return .balances(found)
    }
}
#endif
