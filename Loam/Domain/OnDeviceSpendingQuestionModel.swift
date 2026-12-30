#if ASK_LOAM
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What the on-device model made of a question: which kind it is, and the words it has for the rest.
struct SpendingQuestionDraft: Equatable, Sendable {
    /// One of `topics`.
    var topic: String
    var period = ""
    var comparedPeriod = ""
    var subject = ""

    /// Each kind the model can pick, with the plain question that asks for it.
    static let topics: [(name: String, question: String)] = [
        ("total spent", "how much"),
        ("spending summary", "summary"),
        ("top categories", "by category"),
        ("top shops", "where"),
        ("biggest purchases", "biggest expenses"),
        ("average per day", "average per day"),
        ("average per month", "average per month"),
        ("number of purchases", "how many times"),
        ("spending month by month", "month by month"),
        ("spending by day of the week", "day of the week"),
        ("what changed or why spending rose", "what changed"),
        ("forecast for this month", "forecast"),
        ("last time something was bought", "last time"),
        ("debts between friends", "who owes"),
    ]

    /// The question in plain words, read again by `SpendingQuestionParser`: the model chooses words, never dates
    /// or amounts. Nil when it names a date or a thing the question doesn't, or leaves out one it does.
    func query(for question: String, categories: [SpendCategory], now: Date = Date(), calendar: Calendar) -> SpendingQuery? {
        guard let plain = Self.topics.first(where: { $0.name == topic })?.question else { return nil }
        let asked = SpendingWords.split(question)
        let periodWords = SpendingWords.split(period + " " + comparedPeriod)
        // "last month" may be the model's own wording for "zeszły miech", but a year, a month or a weekday has to be the person's.
        let namesADate = { (word: String) in
            word.contains(where: \.isNumber) || SpendingPeriodReader.isMonthName(word) || SpendingPeriodReader.isWeekdayName(word)
        }
        guard periodWords.filter(namesADate).allSatisfy(asked.contains),
              SpendingWords.split(subject).allSatisfy(asked.contains)
        else { return nil }
        let drafted = Set(periodWords + SpendingWords.split(subject))
        let named = drafted.union(SpendingWords.split(plain))
        guard asked.filter(namesADate).allSatisfy(drafted.contains), asked.filter(Self.relativeWords.contains).allSatisfy(named.contains),
              !leavesOutAThing(question, drafted: drafted, categories: categories)
        else { return nil }

        var text = "\(plain) \(period)"
        if !SpendingWords.split(comparedPeriod).isEmpty { text += " vs \(comparedPeriod)" }
        if !SpendingWords.split(subject).isEmpty { text += " on \(subject)" }
        return SpendingQuestionParser.parse(text, categories: categories, now: now, calendar: calendar)
    }
}

private extension SpendingQuestionDraft {
    /// English only: the model puts Polish ones in English, so they can't be looked for in its draft.
    static let relativeWords: Set<String> = ["today", "yesterday", "week", "weekend", "month", "quarter", "year"]

    /// Whether `question` is limited to something the draft doesn't mention, so its answer would cover too much.
    func leavesOutAThing(_ question: String, drafted: Set<String>, categories: [SpendCategory]) -> Bool {
        let words = SpendingQuestionWords(question)
        // The model has no field for what is left out.
        if words.contains(SpendingQuestionParser.exclusionPhrases) { return true }
        let categoryPhrases = SpendingQuestionParser.categoryWords.map(\.0)
        let categoryNames = Set(categories.flatMap { SpendingWords.split($0.displayName) })
        return words.words.indices.contains { index in
            let word = words.words[index]
            guard !drafted.contains(word.normalized), !SpendingQuestionParser.plainWords.contains(word.normalized) else { return false }
            let isAName = index > 0 && word.original.first?.isUppercase == true
            let isIntroduced = index > 0 && ["na", "on", "at", "from", "for", "about", "my", "our", "moj", "moja", "moje", "moich", "mojej", "mojego"].contains(words.words[index - 1].normalized)
            return isAName || isIntroduced || categoryNames.contains(word.normalized) || words.matches(categoryPhrases, at: index)
        }
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct GeneratedSpendingQuestion {
    @Guide(description: "What the question asks for", .anyOf(SpendingQuestionDraft.topics.map(\.name)))
    var topic: String
    @Guide(description: "Only the words for the time it asks about, such as last month or March 2025. Empty if it names none.")
    var period: String
    @Guide(description: "Only the words for a second time to compare with. Empty if it compares nothing.")
    var comparedPeriod: String
    @Guide(description: "The shop, thing, category or person it is limited to, copied from the question. Empty if none.")
    var subject: String
}
#endif

/// Asks Apple's on-device language model to read a question that `SpendingQuestionParser` couldn't. Nothing leaves
/// the iPhone. Only iOS 26 iPhones with Apple Intelligence have it, and it doesn't support Polish yet; everywhere
/// else, and on any error, this answers nil.
enum OnDeviceSpendingQuestionModel {
    static let timeout: Duration = .seconds(15)

    @MainActor
    static func query(
        for question: String, categories: [SpendCategory], now: Date = Date(), calendar: Calendar = SpendingPeriodTitle.calendar
    ) async -> SpendingQuery? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), !LaunchEnvironment.isAutomatedTest {
            let draft = await OnDeviceCategoryModel.firstAnswer(within: timeout) { await read(question) }
            return draft?.query(for: question, categories: categories, now: now, calendar: calendar)
        }
        #endif
        return nil
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func read(_ question: String) async -> SpendingQuestionDraft? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }
        let instructions = """
            You sort questions people ask about their own spending, in English or Polish. Pick what the question asks \
            for and copy its words for the time and for the shop, thing or category. Never answer the question, never \
            calculate and never add a date or a name that isn't in it.
            """
        do {
            let session = LanguageModelSession(model: model, instructions: instructions)
            let response = try await session.respond(
                to: question,
                generating: GeneratedSpendingQuestion.self,
                options: GenerationOptions(sampling: .greedy)
            )
            let content = response.content
            return SpendingQuestionDraft(
                topic: content.topic, period: content.period, comparedPeriod: content.comparedPeriod, subject: content.subject
            )
        } catch {
            return nil
        }
    }
    #endif
}
#endif
