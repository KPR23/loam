import AppIntents
import Foundation

extension ExpenseCategory: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
    static var caseDisplayRepresentations: [ExpenseCategory: DisplayRepresentation] = [
        .groceries: "Groceries",
        .dining: "Dining",
        .transport: "Transport",
        .housing: "Housing",
        .utilities: "Utilities",
        .health: "Health",
        .entertainment: "Entertainment",
        .shopping: "Shopping",
        .travel: "Travel",
        .other: "Other",
    ]
}

/// Screens Siri can open.
enum LoamScreen: String, AppEnum {
    case expenses
    case newExpense
    case balances
    case activity
    case profile

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Screen"
    static var caseDisplayRepresentations: [LoamScreen: DisplayRepresentation] = [
        .expenses: "Expenses",
        .newExpense: "New Expense",
        .balances: "Balances",
        .activity: "Activity",
        .profile: "Profile",
    ]
}

/// Who paid whom when settling up.
enum RepaymentDirection: String, AppEnum {
    case iPaidThem
    case theyPaidMe

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Direction"
    static var caseDisplayRepresentations: [RepaymentDirection: DisplayRepresentation] = [
        .iPaidThem: "I paid them",
        .theyPaidMe: "They paid me",
    ]
}

/// Someone the account can split with.
struct LoamFriendEntity: AppEntity, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Friend"
    static var defaultQuery = LoamFriendQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    init(_ option: SplitPartnerOption) {
        self.init(id: option.userId, name: option.displayName)
    }
}

struct LoamFriendQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [LoamFriendEntity] {
        let wanted = Set(identifiers)
        return await Self.friends().filter { wanted.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [LoamFriendEntity] {
        LoamFriendMatcher.matches(for: string, in: await Self.friends())
    }

    func suggestedEntities() async throws -> [LoamFriendEntity] {
        await Self.friends()
    }

    /// Signed out or locked, there is nobody to suggest.
    @MainActor
    private static func friends() async -> [LoamFriendEntity] {
        let services = AppServices.shared
        guard let userId = try? await services.unlockedUserId() else { return [] }
        return await services.friends(userId: userId)
            .map(LoamFriendEntity.init)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

enum LoamFriendMatcher {
    /// A full name, or any word of it, so "Julia" finds "Julia Nowak". Ignores case and accents.
    static func matches(for query: String, in friends: [LoamFriendEntity]) -> [LoamFriendEntity] {
        let needle = normalized(query)
        guard !needle.isEmpty else { return friends }
        let exact = friends.filter { normalized($0.name) == needle }
        if !exact.isEmpty { return exact }
        let byWord = friends.filter { friend in
            normalized(friend.name).split(separator: " ").contains { $0 == needle }
        }
        if !byWord.isEmpty { return byWord }
        return friends.filter { normalized($0.name).contains(needle) }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum LoamIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case signedOut
    case locked
    case unsupportedCurrency(String)
    case invalidAmount
    case noFriend
    case loadFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .signedOut:
            "Open Loam and sign in first."
        case .locked:
            "Loam is locked. Open Loam and unlock it first."
        case let .unsupportedCurrency(code):
            "Loam doesn't support \(code). Use złoty, euros or dollars."
        case .invalidAmount:
            "The amount has to be more than zero."
        case .noFriend:
            "That person isn't one of your friends in Loam."
        case .loadFailed:
            "Loam couldn't load your expenses. Try again in a moment."
        }
    }
}

/// Turns a spoken amount into stored minor units without going through `Double`.
enum SiriAmount {
    /// One billion in major units; anything above is a misheard number.
    static let maximumMinor = 100_000_000_000

    /// Asked when the amount is missing, zero, or in a currency Loam doesn't use.
    static var askAgain: IntentDialog { "How much was it, in złoty, euros or dollars?" }

    static func money(from amount: IntentCurrencyAmount) throws -> Money {
        try money(amount: amount.amount, currencyCode: amount.currencyCode)
    }

    static func money(amount: Decimal, currencyCode: String) throws -> Money {
        let code = currencyCode.uppercased()
        guard AppPreferences.supportedCurrencies.contains(code) else {
            throw LoamIntentError.unsupportedCurrency(code)
        }
        var scaled = amount * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded > 0, rounded <= Decimal(maximumMinor) else { throw LoamIntentError.invalidAmount }
        return Money(amountMinor: NSDecimalNumber(decimal: rounded).intValue, currencyCode: code)
    }
}

/// What settling up with someone should record, from what was said and the current balance.
/// A repayment always goes the way the balance does and never exceeds it, like on the Balances screen.
enum RepaymentPlan: Equatable {
    case record(RepaymentDirection, Money)
    /// Debts in both directions, settled with one payment like on the Balances screen.
    case settle(RepaymentDirection, Money, Settlement)
    case settledUp
    /// Balances in several currencies; an amount picks one.
    case needsAmount
    /// Nothing is owed in that currency, or it is owed the other way.
    case nothingToSettle
    /// More than the balance; carries the most that can be recorded.
    case exceedsBalance(RepaymentDirection, Money)

    /// `balances` are the ones with this friend. Positive means they owe the viewer.
    static func make(
        balances: [PersonBalance],
        amount: Money?,
        direction: RepaymentDirection?,
        defaultCurrency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty
    ) -> RepaymentPlan {
        let open = balances.filter { $0.amountMinor != 0 }
        // An amount that is exactly one of the debts means that debt alone.
        let isOneDebt = open.contains {
            $0.money == amount && (direction == nil || direction == ($0.amountMinor > 0 ? .theyPaidMe : .iPaidThem))
        }
        if !isOneDebt, PersonBalance.areMutual(open),
           let net = PersonBalance.total(of: open, in: amount?.currencyCode ?? defaultCurrency, rates: rates) {
            let option = RepaymentOption(owed: net, parts: open, settlesEverything: true)
            let owed: RepaymentDirection = option.isReceiving ? .theyPaidMe : .iPaidThem
            if let direction, direction != owed { return .nothingToSettle }
            let money = amount ?? net.money
            guard money.amountMinor <= net.money.amountMinor else { return .exceedsBalance(owed, net.money) }
            return option.settlement(paying: money.amountMinor).map { .settle(owed, money, $0) } ?? .record(owed, money)
        }
        let balance: PersonBalance
        if let amount {
            guard let match = open.first(where: { $0.currencyCode.uppercased() == amount.currencyCode }) else {
                return .nothingToSettle
            }
            balance = match
        } else {
            guard !open.isEmpty else { return .settledUp }
            guard open.count == 1, let only = open.first else { return .needsAmount }
            balance = only
        }
        let owed: RepaymentDirection = balance.amountMinor > 0 ? .theyPaidMe : .iPaidThem
        if let direction, direction != owed { return .nothingToSettle }
        let full = Money(amountMinor: abs(balance.amountMinor), currencyCode: balance.currencyCode.uppercased())
        guard let amount else { return .record(owed, full) }
        guard amount.amountMinor <= full.amountMinor else { return .exceedsBalance(owed, full) }
        return .record(owed, amount)
    }
}

/// What Siri says back. Kept apart from the actions so it can be tested.
enum SiriText {
    static func expenseAdded(_ money: Money, category: ExpenseCategory, title: String?, splitWith friend: String?) -> String {
        let what = ExpenseName.trimmed(title) ?? category.displayName
        let amount = MoneyFormatter.string(from: money)
        if let friend {
            return String(localized: "Added \(amount) for \(what), split equally with \(friend). They'll be asked to accept it.")
        }
        return String(localized: "Added \(amount) for \(what).")
    }

    static func monthlySpending(_ summary: MonthSpendSummary, category: ExpenseCategory?) -> String {
        var text: String
        if let category {
            let amount = summary.categoryBreakdown.first { $0.category == .builtIn(category) }?.amountMinor ?? 0
            let money = MoneyFormatter.string(from: Money(amountMinor: amount, currencyCode: summary.totalMine.currencyCode))
            let name = category.displayName
            text = String(localized: "You've spent \(money) on \(name) this month.")
        } else {
            let total = MoneyFormatter.string(from: summary.totalMine)
            if summary.sharedShare.amountMinor > 0 {
                let share = MoneyFormatter.string(from: summary.sharedShare)
                text = String(localized: "You've spent \(total) this month, including \(share) as your share of split expenses.")
            } else {
                text = String(localized: "You've spent \(total) this month.")
            }
        }
        if summary.unconvertedCount > 0 {
            let count = summary.unconvertedCount
            text += " " + String(localized: "\(count) expenses in another currency aren't counted yet.")
        }
        return text
    }

    static func balances(_ snapshot: BalanceSnapshot, friend: LoamFriendEntity?) -> String {
        if let friend {
            let name = friend.name
            let lines = snapshot.balances
                .filter { $0.personId == friend.id && $0.amountMinor != 0 }
                .map { balanceLine($0, name: name) }
            var text = lines.isEmpty ? String(localized: "You and \(name) are settled up.") : lines.joined(separator: " ")
            let awaiting = snapshot.awaiting(from: friend.id)
            if !awaiting.isEmpty {
                let amounts = join(awaiting.map(\.money))
                text += " " + String(localized: "Another \(amounts) is waiting for \(name) to accept.")
            }
            return text
        }

        let open = snapshot.balances.filter { $0.amountMinor != 0 }
        // Split expenses friends haven't accepted yet aren't in the balance, but they are still owed.
        let awaiting = snapshot.awaitingTotals.isEmpty ? nil : join(snapshot.awaitingTotals)
        guard !open.isEmpty else {
            return awaiting.map { String(localized: "You're settled up, but another \($0) is waiting for friends to accept.") }
                ?? String(localized: "You're all settled up.")
        }
        let summary: String
        let owed = join(snapshot.owedToYou)
        let owe = join(snapshot.youOwe)
        switch (snapshot.owedToYou.isEmpty, snapshot.youOwe.isEmpty) {
        case (false, false): summary = String(localized: "You're owed \(owed) and you owe \(owe).")
        case (false, true): summary = String(localized: "You're owed \(owed).")
        default: summary = String(localized: "You owe \(owe).")
        }
        let people = open
            .sorted { abs($0.amountMinor) > abs($1.amountMinor) }
            .prefix(5)
            .map { balanceLine($0, name: $0.displayName) }
        let pending = awaiting.map { [String(localized: "Another \($0) is waiting for friends to accept.")] } ?? []
        return ([summary] + people + pending).joined(separator: " ")
    }

    /// `countsTowardAll` for a payment that settles debts in both directions together.
    static func repaymentPrompt(_ direction: RepaymentDirection, money: Money, friend: String, countsTowardAll: Bool = false) -> String {
        if countsTowardAll {
            return repaymentPrompt(direction, money: money, friend: friend) + " " + String(localized: "It counts toward everything you owe each other.")
        }
        let amount = MoneyFormatter.string(from: money)
        switch direction {
        case .iPaidThem: return String(localized: "Record that you paid \(friend) \(amount)?")
        case .theyPaidMe: return String(localized: "Record that \(friend) paid you \(amount)?")
        }
    }

    static func repaymentLimit(_ direction: RepaymentDirection, balance: Money, friend: String) -> String {
        let amount = MoneyFormatter.string(from: balance)
        switch direction {
        case .iPaidThem: return String(localized: "You only owe \(friend) \(amount). How much did you pay?")
        case .theyPaidMe: return String(localized: "\(friend) only owes you \(amount). How much did they pay?")
        }
    }

    static func repaymentRecorded(_ direction: RepaymentDirection, money: Money, friend: String) -> String {
        let amount = MoneyFormatter.string(from: money)
        switch direction {
        case .iPaidThem: return String(localized: "Recorded that you paid \(friend) \(amount).")
        case .theyPaidMe: return String(localized: "Recorded that \(friend) paid you \(amount).")
        }
    }

    static func pendingExpenses(_ expenses: [ExpenseRecord]) -> String {
        guard !expenses.isEmpty else { return String(localized: "Nothing is waiting for your answer.") }
        var creators: [UUID] = []
        for expense in expenses where !creators.contains(expense.createdBy) {
            creators.append(expense.createdBy)
        }
        let names = SplitPartnerOption.displayNames(for: creators, fallback: String(localized: "a friend"))
        let count = expenses.count
        return String(localized: "\(count) expenses are waiting for your answer, from \(names). Open Activity in Loam to review them.")
    }

    private static func balanceLine(_ balance: PersonBalance, name: String) -> String {
        let amount = MoneyFormatter.string(from: balance.money)
        return balance.amountMinor > 0
            ? String(localized: "\(name) owes you \(amount).")
            : String(localized: "You owe \(name) \(amount).")
    }

    /// "15 zł and 3 €", in the app's language.
    private static func join(_ amounts: [Money]) -> String {
        amounts.map { MoneyFormatter.string(from: $0) }.formatted(.list(type: .and))
    }
}
