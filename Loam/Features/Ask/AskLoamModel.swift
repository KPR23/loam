#if ASK_LOAM
import Foundation
import Observation

struct AskLoamMessage: Identifiable {
    enum Content {
        case question(String)
        case answer(SpendingAnswer)
        case notice(String)
    }

    let id = UUID()
    let content: Content
}

/// One conversation with Ask Loam. A question is read by the parser, then (if it can't) by the on-device
/// model; either way the totals come from `SpendingQueryEngine`, never from the model.
@MainActor
@Observable
final class AskLoamModel {
    private(set) var messages: [AskLoamMessage] = []
    private(set) var isWorking = false

    func ask(_ text: String, userId: UUID?) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isWorking else { return }
        messages.append(AskLoamMessage(content: .question(question)))
        guard let userId else {
            messages.append(AskLoamMessage(content: .notice(String(localized: "Sign in to ask about your spending."))))
            return
        }
        // A single day can't be answered, and the model would drop the day just as the parser does.
        guard !SpendingQuestionParser.asksForExactDay(question) else {
            messages.append(AskLoamMessage(content: .notice(
                String(localized: "I can only answer for whole months or years, not for a single day.")
            )))
            return
        }
        isWorking = true
        defer { isWorking = false }
        // Most answers take a moment at most; showing the loading state this long keeps it from flashing.
        let shortestWait = ContinuousClock.now.advanced(by: .milliseconds(600))

        let categories = ExpenseCategory.allCases.map(SpendCategory.builtIn)
            + CustomCategoryStore.shared.categories.map(SpendCategory.custom)
        var query = SpendingQuestionParser.parse(question, categories: categories)
        if query == nil {
            query = await OnDeviceSpendingQuestionModel.query(for: question)
        }
        guard let query else {
            messages.append(AskLoamMessage(content: .notice(
                String(localized: "I couldn't tell which month or year you mean. Try “December 2025 vs December 2024”.")
            )))
            return
        }
        do {
            await withTaskGroup(of: Void.self) { group in
                for month in query.months {
                    group.addTask { await ExchangeRateStore.shared.ensureRates(for: month) }
                }
            }
            let answer = try await SpendingQueryEngine.run(
                query,
                userId: userId,
                repository: ExpenseRepositoryFactory.make(),
                categories: categories,
                rates: ExchangeRateStore.shared.rates
            )
            try? await Task.sleep(until: shortestWait, clock: .continuous)
            messages.append(AskLoamMessage(content: .answer(answer)))
        } catch SpendingQueryError.unknownCategory(let name) {
            messages.append(AskLoamMessage(content: .notice(String(localized: "I can't find a category called “\(name)”."))))
        } catch SpendingQueryError.ambiguousCategory(let name) {
            messages.append(AskLoamMessage(content: .notice(String(localized: "More than one category is called “\(name)”."))))
        } catch {
            let message = UserFacingError.message(for: error) ?? UserFacingError.fallback
            messages.append(AskLoamMessage(content: .notice(message)))
        }
    }
}

/// How a period is named in an answer: "December 2025" or "2025".
enum SpendingPeriodTitle {
    static func string(for period: SpendingPeriod) -> String {
        switch period {
        case let .month(year, month): DatePeriod.monthTitle(for: DatePeriod.month(year: year, month: month).anchorDate)
        case let .year(year): String(year)
        }
    }
}
#endif
