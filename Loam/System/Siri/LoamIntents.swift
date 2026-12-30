import AppIntents
import Foundation

struct AddExpenseIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Expense"
    static var description = IntentDescription("Adds an expense to Loam, just for you or split equally with a friend.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Amount", requestValueDialog: "How much was it?")
    var amount: IntentCurrencyAmount

    @Parameter(title: "Category")
    var category: ExpenseCategory?

    @Parameter(title: "Title")
    var title: String?

    @Parameter(title: "Date")
    var date: Date?

    @Parameter(title: "Split With")
    var friend: LoamFriendEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$amount) for \(\.$category)") {
            \.$title
            \.$date
            \.$friend
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.unlockedUserId()
        // Shortcuts can hand over an empty amount in the region's currency; ask instead of failing.
        guard let money = try? SiriAmount.money(from: amount) else {
            throw $amount.needsValueError(SiriAmount.askAgain)
        }
        let category = category ?? .other
        let spentAt = date ?? Date()

        if let friend {
            guard await services.friends(userId: userId).contains(where: { $0.userId == friend.id }) else {
                throw services.friendsFailedToLoad ? LoamIntentError.loadFailed : LoamIntentError.noFriend
            }
            try await services.expenseStore.addSplit(
                amountMinor: money.amountMinor,
                currency: money.currencyCode,
                category: category,
                title: title,
                note: nil,
                spentAt: spentAt,
                userId: userId,
                paidBy: userId,
                partnerUserIds: [friend.id],
                source: .siri
            )
        } else {
            try await services.expenseStore.addPersonal(
                amountMinor: money.amountMinor,
                currency: money.currencyCode,
                category: category,
                title: title,
                note: nil,
                spentAt: spentAt,
                userId: userId,
                source: .siri
            )
        }
        let text = SiriText.expenseAdded(money, category: category, title: title, splitWith: friend?.name)
        return .result(dialog: "\(text)")
    }
}

struct GetMonthlySpendingIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Monthly Spending"
    static var description = IntentDescription("Tells you how much you've spent this month, in total or in one category.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Category")
    var category: ExpenseCategory?

    static var parameterSummary: some ParameterSummary {
        Summary("Get this month's spending on \(\.$category)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.unlockedUserId()
        let summary = try await services.currentMonthSummary(userId: userId)
        let text = SiriText.monthlySpending(summary, category: category)
        return .result(dialog: "\(text)")
    }
}

struct GetBalancesIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Balances"
    static var description = IntentDescription("Tells you who owes whom, overall or with one friend.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Friend")
    var friend: LoamFriendEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Get balances with \(\.$friend)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.unlockedUserId()
        let snapshot = try await services.balances(userId: userId)
        let text = SiriText.balances(snapshot, friend: friend)
        return .result(dialog: "\(text)")
    }
}

struct SettleUpIntent: AppIntent {
    static var title: LocalizedStringResource = "Settle Up"
    static var description = IntentDescription("Records a repayment with a friend. Without an amount, it settles what you owe each other.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Friend", requestValueDialog: "Who are you settling up with?")
    var friend: LoamFriendEntity

    @Parameter(title: "Amount")
    var amount: IntentCurrencyAmount?

    @Parameter(title: "Direction")
    var direction: RepaymentDirection?

    static var parameterSummary: some ParameterSummary {
        Summary("Settle up with \(\.$friend)") {
            \.$amount
            \.$direction
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.unlockedUserId()
        var requested: Money?
        if let amount, amount.amount > 0 {
            guard let money = try? SiriAmount.money(from: amount) else {
                throw $amount.needsValueError(SiriAmount.askAgain)
            }
            requested = money
        }
        let snapshot = try await services.balances(userId: userId)
        let balances = snapshot.balances.filter { $0.personId == friend.id }
        if PersonBalance.areMutual(balances) { await ExchangeRateStore.shared.ensureRates(for: .currentMonth) }
        let plan = RepaymentPlan.make(
            balances: balances,
            amount: requested,
            direction: direction,
            rates: ExchangeRateStore.shared.rates
        )
        switch plan {
        case .settledUp:
            return .result(dialog: "\(SiriText.balances(snapshot, friend: friend))")
        case .needsAmount:
            throw $amount.needsValueError("How much did you settle with \(friend.name)?")
        case .nothingToSettle:
            let balances = SiriText.balances(snapshot, friend: friend)
            let text = String(localized: "There's nothing to settle that way. \(balances)")
            return .result(dialog: "\(text)")
        case let .exceedsBalance(direction, balance):
            let text = SiriText.repaymentLimit(direction, balance: balance, friend: friend.name)
            throw $amount.needsValueError("\(text)")
        case let .record(direction, money):
            let text = try await confirmAndRecord(direction, money: money, settlement: nil, userId: userId)
            return .result(dialog: "\(text)")
        case let .settle(direction, money, settlement):
            let text = try await confirmAndRecord(direction, money: money, settlement: settlement, userId: userId)
            return .result(dialog: "\(text)")
        }
    }

    @MainActor
    private func confirmAndRecord(_ direction: RepaymentDirection, money: Money, settlement: Settlement?, userId: UUID) async throws -> String {
        let prompt = SiriText.repaymentPrompt(direction, money: money, friend: friend.name, countsTowardAll: settlement != nil)
        try await requestConfirmation(result: .result(dialog: "\(prompt)"), confirmationActionName: .log)
        if let settlement {
            try await AppServices.shared.balanceStore.settle(
                settlement, with: friend.id, isReceived: direction == .theyPaidMe, amountMinor: money.amountMinor,
                currencyCode: money.currencyCode, note: nil, paidAt: Date(), userId: userId
            )
        } else {
            try await Self.record(direction, money: money, with: friend.id, userId: userId)
        }
        return SiriText.repaymentRecorded(direction, money: money, friend: friend.name)
    }

    /// Records the repayment once confirmed, the same way the Balances screen does.
    @MainActor
    static func record(_ direction: RepaymentDirection, money: Money, with friendId: UUID, userId: UUID) async throws {
        let balanceStore = AppServices.shared.balanceStore
        switch direction {
        case .iPaidThem:
            try await balanceStore.repay(to: friendId, amountMinor: money.amountMinor, currencyCode: money.currencyCode, note: nil, paidAt: Date(), userId: userId)
        case .theyPaidMe:
            try await balanceStore.receive(from: friendId, amountMinor: money.amountMinor, currencyCode: money.currencyCode, note: nil, paidAt: Date(), userId: userId)
        }
    }
}

struct GetPendingExpensesIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Pending Expenses"
    static var description = IntentDescription("Tells you how many split expenses are waiting for your answer.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.unlockedUserId()
        // Loads friends' names for the answer.
        async let friends = services.friends(userId: userId)
        async let fetched = services.pendingExpenses(userId: userId)
        // Friends first, so a failed expense fetch can't cancel their load and leave an error behind.
        _ = await friends
        let pending = try await fetched
        return .result(dialog: "\(SiriText.pendingExpenses(pending))")
    }
}

struct OpenLoamScreenIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Screen"
    static var description = IntentDescription("Opens Loam on Expenses, a new expense, Balances, Activity or Profile.")
    static var openAppWhenRun = true

    @Parameter(title: "Screen", requestValueDialog: "Which screen?")
    var screen: LoamScreen

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$screen)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Signed out, the app opens on sign-in; don't jump to the screen after a later sign-in.
        guard (try? await AppServices.shared.signedInUserId()) != nil else { return .result() }
        AppServices.shared.navigator.pendingScreen = screen
        return .result()
    }
}

/// Siri also hears "Loam" in RC builds (named "Loam RC") through INAlternativeAppNames in Info.plist.
struct LoamShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddExpenseIntent(),
            phrases: [
                "Add an expense in \(.applicationName)",
                "Add expense in \(.applicationName)",
                "Log an expense in \(.applicationName)",
                "Add an expense to \(.applicationName)",
                "Add expense to \(.applicationName)",
                "Log an expense with \(.applicationName)",
                "New expense in \(.applicationName)",
                "\(.applicationName) add an expense",
                "\(.applicationName) add expense",
                "Add a \(\.$category) expense in \(.applicationName)",
                "Split an expense with \(\.$friend) in \(.applicationName)",
            ],
            shortTitle: "Add Expense",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: GetMonthlySpendingIntent(),
            phrases: [
                "How much have I spent in \(.applicationName)",
                "How much did I spend this month in \(.applicationName)",
                "Check my spending in \(.applicationName)",
                "Check my spending with \(.applicationName)",
                "\(.applicationName) spending",
                "How much did I spend on \(\.$category) in \(.applicationName)",
            ],
            shortTitle: "Monthly Spending",
            systemImageName: "chart.pie"
        )
        AppShortcut(
            intent: GetBalancesIntent(),
            phrases: [
                "Check my balances in \(.applicationName)",
                "Check my balances with \(.applicationName)",
                "\(.applicationName) balances",
                "Who owes me in \(.applicationName)",
                "Who do I owe in \(.applicationName)",
                "What's my balance with \(\.$friend) in \(.applicationName)",
            ],
            shortTitle: "Balances",
            systemImageName: "person.2"
        )
        AppShortcut(
            intent: SettleUpIntent(),
            phrases: [
                "Settle up in \(.applicationName)",
                "Record a repayment in \(.applicationName)",
                "Settle up with \(.applicationName)",
                "\(.applicationName) settle up",
                "Settle up with \(\.$friend) in \(.applicationName)",
            ],
            shortTitle: "Settle Up",
            systemImageName: "arrow.left.arrow.right"
        )
        AppShortcut(
            intent: GetPendingExpensesIntent(),
            phrases: [
                "Do I have pending expenses in \(.applicationName)",
                "Check pending expenses in \(.applicationName)",
                "\(.applicationName) pending expenses",
            ],
            shortTitle: "Pending Expenses",
            systemImageName: "clock"
        )
        AppShortcut(
            intent: OpenLoamScreenIntent(),
            phrases: [
                "Open \(\.$screen) in \(.applicationName)",
                "Show \(\.$screen) in \(.applicationName)",
                "Open \(.applicationName) \(\.$screen)",
            ],
            shortTitle: "Open Screen",
            systemImageName: "rectangle.portrait.and.arrow.right"
        )
    }
}
