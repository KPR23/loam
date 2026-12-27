#if ASK_LOAM
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Turns the fields the on-device model filled in into a `SpendingQuery`, checking every one of them:
/// the model only reads the question and never supplies a number that ends up in an answer.
enum SpendingQueryFactory {
    nonisolated static func make(
        year: Int?,
        month: Int?,
        compareYear: Int?,
        compareMonth: Int?,
        category: String?,
        now: Date = Date(),
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendingQuery? {
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let nowYear = components.year, let nowMonth = components.month else { return nil }

        // A value the model made up out of range means it misread the question: refuse, don't clamp.
        let allYears = [year, compareYear].compactMap { $0 }
        let allMonths = [month, compareMonth].compactMap { $0 }
        guard allYears.allSatisfy({ (1990...2100).contains($0) }), allMonths.allSatisfy({ (1...12).contains($0) }) else {
            return nil
        }
        var resolvedYear = year
        if resolvedYear == nil, let month {
            // A month with no year is the latest one that has begun.
            resolvedYear = month > nowMonth ? nowYear - 1 : nowYear
        }
        guard let periodYear = resolvedYear else { return nil }
        let period: SpendingPeriod = month.map { .month(year: periodYear, month: $0) } ?? .year(periodYear)

        var comparison: SpendingPeriod?
        let otherMonth = compareMonth
        let otherYear = compareYear
        if otherMonth != nil || otherYear != nil {
            switch period {
            case let .month(baseYear, baseMonth):
                comparison = .month(year: otherYear ?? baseYear, month: otherMonth ?? baseMonth)
            case let .year(baseYear):
                if otherMonth != nil { return nil }
                comparison = .year(otherYear ?? baseYear)
            }
        }
        let name = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpendingQuery(period: period, comparison: comparison, categoryName: name?.isEmpty == false ? name : nil)
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct GeneratedSpendingQuestion {
    @Guide(description: "Year of the period asked about, such as 2025. Nothing if the question gives none.")
    var year: Int?
    @Guide(description: "Month number 1 to 12 when the question is about one month. Nothing for a whole year.")
    var month: Int?
    @Guide(description: "Year of the period to compare with, only when the question compares two periods.")
    var compareYear: Int?
    @Guide(description: "Month number 1 to 12 of the period to compare with, only when it compares two months.")
    var compareMonth: Int?
    @Guide(description: "Spending category the question is limited to, copied from the question. Nothing if none.")
    var category: String?
}
#endif

/// Asks Apple's on-device language model to read a spending question that `SpendingQuestionParser` couldn't.
/// Only iOS 26 iPhones with Apple Intelligence have it; everywhere else, and on any error, this answers nil.
enum OnDeviceSpendingQuestionModel {
    static let timeout: Duration = .seconds(30)

    @MainActor
    static func query(for question: String, now: Date = Date()) async -> SpendingQuery? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await OnDeviceCategoryModel.firstAnswer(within: timeout) {
                await read(question, now: now)
            }
        }
        #endif
        return nil
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func read(_ question: String, now: Date) async -> SpendingQuery? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }
        let instructions = """
            You read questions about personal spending, in Polish or English, and fill in which period \
            and category they ask about. Never answer the question and never calculate. Copy years and \
            months only when the question writes them out. Leave them empty for words like "last month" or "this year".
            """
        do {
            let session = LanguageModelSession(model: model, instructions: instructions)
            let response = try await session.respond(
                to: question,
                generating: GeneratedSpendingQuestion.self,
                options: GenerationOptions(sampling: .greedy)
            )
            let result = response.content
            return SpendingQueryFactory.make(
                year: result.year, month: result.month,
                compareYear: result.compareYear, compareMonth: result.compareMonth,
                category: result.category, now: now
            )
        } catch {
            return nil
        }
    }
    #endif
}
#endif
