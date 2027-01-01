import Foundation

/// The made-up account behind "Try without an account": a month of sample expenses and two friends,
/// kept on the device and removed as soon as the demo ends.
enum DemoAccount {
    static let userId = UUID(uuidString: "DE300000-0000-4000-8000-000000000001")! // swiftlint:disable:this force_unwrapping - A constant.
    static let juliaId = UUID(uuidString: "DE300000-0000-4000-8000-000000000002")! // swiftlint:disable:this force_unwrapping - A constant.
    static let philipId = UUID(uuidString: "DE300000-0000-4000-8000-000000000003")! // swiftlint:disable:this force_unwrapping - A constant.

    /// Set while sample data is on the device, so a launch after the app was closed mid-demo clears it.
    private static let installedKey = "loam.demo.sampleInstalled"

    static var friends: [SplitPartnerOption] {
        [
            SplitPartnerOption(userId: juliaId, displayName: "Julia"),
            SplitPartnerOption(userId: philipId, displayName: String(localized: "Philip")),
        ]
    }

    static func install(now: Date = Date()) async {
        removeData()
        UserDefaults.standard.set(true, forKey: installedKey)
        let repository = ExpenseRepositoryFactory.localRepository
        for friend in friends { await acceptEverything(as: friend) }
        let expenses = DemoExpenses.all(now: now)
        for expense in expenses { try? await repository.create(expense) }
        for event in DemoExpenses.activity(about: expenses) {
            try? await LocalActivityRepository().record(event, audience: [userId, event.actorId])
        }
    }

    /// Made-up friends can't answer, so they accept everything at once and balances move right away.
    static func acceptEverything(as friend: SplitPartnerOption) async {
        try? await ExpenseRepositoryFactory.localRepository.addTrust(for: friend.userId, trustedUserId: userId)
    }

    /// Clears a demo that ended with the app being closed.
    static func removeLeftovers() {
        if UserDefaults.standard.bool(forKey: installedKey) { removeData() }
    }

    static func removeData() {
        LocalStorage.removeAll()
        LocalCustomCategoryRepository.removeData(for: userId)
        let defaults = UserDefaults.standard
        // What screens remember per account, such as recent split partners.
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("loam.") && key.localizedCaseInsensitiveContains(userId.uuidString) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: installedKey)
    }
}

/// The lists the on-device repositories keep.
enum LocalStorage {
    static func removeAll() {
        for key in [
            "loam.local.expenses", "loam.local.recurring", "loam.local.proposals",
            "loam.local.trust", "loam.local.trust.v2", "loam.local.households", "loam.local.household",
            "loam.local.repayments", "loam.local.activity.v1",
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// The demo's sample month, dated around today so it always looks current.
enum DemoExpenses {
    private struct Sample {
        var daysAgo: Int
        var amountMinor: Int
        var category: ExpenseCategory
        var title: String?
        var friend: UUID?
        /// The friend paid and added it, so it is the demo person who owes their half.
        var isFromFriend = false
        var isPending = false
    }

    private static var thisMonth: [Sample] {
        [
            Sample(daysAgo: 0, amountMinor: 180_00, category: .entertainment, title: String(localized: "Concert tickets"),
                   friend: DemoAccount.philipId, isFromFriend: true, isPending: true),
            Sample(daysAgo: 0, amountMinor: 86_40, category: .groceries),
            Sample(daysAgo: 1, amountMinor: 240_00, category: .dining, title: String(localized: "Dinner out"), friend: DemoAccount.juliaId),
            Sample(daysAgo: 2, amountMinor: 16_00, category: .dining, title: String(localized: "Coffee")),
            Sample(daysAgo: 3, amountMinor: 124_30, category: .groceries),
            Sample(daysAgo: 4, amountMinor: 96_00, category: .transport, title: String(localized: "Train tickets"),
                   friend: DemoAccount.philipId, isFromFriend: true),
            Sample(daysAgo: 5, amountMinor: 45_00, category: .entertainment, title: String(localized: "Cinema")),
            Sample(daysAgo: 6, amountMinor: 159_00, category: .shopping, title: String(localized: "Shoes")),
            Sample(daysAgo: 8, amountMinor: 38_50, category: .health),
            Sample(daysAgo: 11, amountMinor: 60_00, category: .utilities, title: String(localized: "Phone bill")),
            // Further back than any month is long: always lands on the 1st.
            Sample(daysAgo: 31, amountMinor: 1_200_00, category: .housing, title: String(localized: "Rent")),
        ]
    }

    static func all(now: Date) -> [ExpenseRecord] {
        let samples = thisMonth
        let current = samples.enumerated().map { record($1, order: $0, now: now) }
        // Last month had the same expenses, a little higher, so the comparison reads well on any day.
        let previous = current.filter { !$0.isPendingAcceptance(for: DemoAccount.userId) }.compactMap(lastMonthsVersion)
        return current + previous
    }

    private static func record(_ sample: Sample, order: Int, now: Date) -> ExpenseRecord {
        let calendar = AppPreferences.calendar
        let today = calendar.startOfDay(for: now)
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? today
        let day = calendar.date(byAdding: .day, value: -sample.daysAgo, to: today) ?? today
        let payer = sample.isFromFriend ? sample.friend ?? DemoAccount.userId : DemoAccount.userId
        let half = sample.friend == nil ? 0 : sample.amountMinor / 2
        var shares = [ExpenseShareRecord(
            userId: DemoAccount.userId, amountMinor: sample.amountMinor - half, status: sample.isPending ? .pending : .accepted
        )]
        if let friend = sample.friend { shares.append(ExpenseShareRecord(userId: friend, amountMinor: half)) }
        // The list shows a day's newest first.
        let addedAt = now.addingTimeInterval(-60 * Double(order + 1))
        return ExpenseRecord(
            amountMinor: sample.amountMinor, currency: AppPreferences.defaultCurrencyCode, category: sample.category,
            title: sample.title, spentAt: max(day, monthStart), paidBy: payer, createdBy: payer, shares: shares,
            createdAt: addedAt, updatedAt: addedAt
        )
    }

    private static func lastMonthsVersion(of expense: ExpenseRecord) -> ExpenseRecord? {
        guard let day = AppPreferences.calendar.date(byAdding: .month, value: -1, to: expense.spentAt) else { return nil }
        // Settled long ago, so it counts only as the person's own spending.
        let myShare = expense.shareRecord(for: DemoAccount.userId)?.amountMinor ?? expense.amountMinor
        let amount = expense.category == .housing ? myShare : myShare * 13 / 10
        return ExpenseRecord(
            amountMinor: amount, currency: expense.currency, category: expense.category, title: expense.title,
            spentAt: day, paidBy: DemoAccount.userId, createdBy: DemoAccount.userId,
            shares: [ExpenseShareRecord(userId: DemoAccount.userId, amountMinor: amount)], createdAt: day, updatedAt: day
        )
    }

    /// Unread in Activity: Julia accepted the dinner, and Philip's tickets wait for an answer.
    static func activity(about expenses: [ExpenseRecord]) -> [ActivityEvent] {
        let me = DemoAccount.userId
        return expenses.compactMap { expense in
            let isRequest = expense.isPendingAcceptance(for: me)
            guard isRequest || (expense.createdBy == me && expense.isShared),
                  let friend = DemoAccount.friends.first(where: { expense.shareRecord(for: $0.userId) != nil }) else { return nil }
            return ActivityEvent(
                occurredAt: expense.createdAt, kind: isRequest ? .shared : .accepted,
                actorId: friend.userId, actorName: friend.displayName, recipientId: me, recipientIds: [me],
                expenseId: expense.id, expenseTitle: expense.displayTitle, category: expense.category,
                affectedShareMinor: expense.shareRecord(for: isRequest ? me : friend.userId)?.amountMinor ?? 0,
                expenseTotalMinor: expense.amountMinor, currency: expense.currency
            )
        }
    }
}
