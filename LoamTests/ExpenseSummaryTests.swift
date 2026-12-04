import XCTest
@testable import Loam

final class ExpenseSummaryTests: XCTestCase {
    let user = TestUser.alice
    let other = TestUser.bob
    let third = TestUser.carol

    func testPersonalExpenseCountsFully() {
        let expense = ExpenseRecord(
            amountMinor: 2500,
            category: .groceries,
            paidBy: user,
            createdBy: user,
            shares: [ExpenseShareRecord(userId: user, amountMinor: 2500)]
        )
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 2500)
        XCTAssertEqual(summary.sharedShare.amountMinor, 0)
        XCTAssertEqual(summary.categoryBreakdown.count, 1)
        XCTAssertEqual(summary.categoryBreakdown.first?.category, .builtIn(.groceries))
        XCTAssertEqual(summary.categoryBreakdown.first?.amountMinor, 2500)
    }

    func testDeclinedByEveryoneElseIsNotCountedAsShared() {
        let expense = ExpenseRecord(
            amountMinor: 1000,
            category: .dining,
            paidBy: user,
            createdBy: user,
            shares: [
                ExpenseShareRecord(userId: user, amountMinor: 500, status: .accepted),
                ExpenseShareRecord(userId: other, amountMinor: 500, status: .rejected),
            ]
        )
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 500)
        XCTAssertEqual(summary.sharedShare.amountMinor, 0)
    }

    func testPaidInFullBySomeoneElseCountsAsShared() {
        let expense = ExpenseRecord(
            amountMinor: 1000,
            category: .dining,
            paidBy: other,
            createdBy: other,
            shares: [
                ExpenseShareRecord(userId: other, amountMinor: 0, status: .accepted),
                ExpenseShareRecord(userId: user, amountMinor: 1000, status: .accepted),
            ]
        )
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 1000)
        XCTAssertEqual(summary.sharedShare.amountMinor, 1000)
        XCTAssertEqual(ExpenseStore.makeSummary(expenses: [expense], userId: other).totalMine.amountMinor, 0)
    }

    func testSharedShareSeparated() {
        let expense = ExpenseRecord(
            amountMinor: 1000,
            category: .dining,
            paidBy: user,
            createdBy: user,
            shares: [
                ExpenseShareRecord(userId: user, amountMinor: 500, status: .accepted),
                ExpenseShareRecord(userId: other, amountMinor: 500, status: .accepted),
            ]
        )
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 500)
        XCTAssertEqual(summary.sharedShare.amountMinor, 500)
    }

    func testPendingShareExcludedFromSummary() {
        let expense = ExpenseRecord(
            amountMinor: 2000,
            category: .groceries,
            paidBy: other,
            createdBy: other,
            shares: [
                ExpenseShareRecord(userId: other, amountMinor: 1000, status: .accepted),
                ExpenseShareRecord(userId: user, amountMinor: 1000, status: .pending),
            ]
        )
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 0)
        XCTAssertEqual(summary.sharedShare.amountMinor, 0)
    }

    func testSummaryDoesNotCombineCurrencies() {
        let pln = ExpenseRecord(
            amountMinor: 1_000,
            currency: "PLN",
            category: .groceries,
            paidBy: user,
            createdBy: user,
            shares: [ExpenseShareRecord(userId: user, amountMinor: 1_000)]
        )
        let eur = ExpenseRecord(
            amountMinor: 1_000,
            currency: "EUR",
            category: .groceries,
            paidBy: user,
            createdBy: user,
            shares: [ExpenseShareRecord(userId: user, amountMinor: 1_000)]
        )

        let summary = ExpenseStore.makeSummary(expenses: [pln, eur], userId: user, currency: "PLN")
        XCTAssertEqual(summary.totalMine.amountMinor, 1_000, "Without a rate, other currencies are left out")
        XCTAssertEqual(summary.unconvertedCount, 1)
        XCTAssertEqual(ExpenseStore.makeSummary(expenses: [pln, eur], userId: user, currency: "EUR").totalMine.amountMinor, 1_000)
    }

    func testSummaryConvertsOtherCurrenciesAtTheRateOfTheDayTheyWereSpent() {
        // Expenses store the start of their day in the app's calendar, so days are read in it too.
        let calendar = AppPreferences.calendar
        let rates = ExchangeRates(days: [
            "2026-10-01": ["PLN": 4.0, "USD": 1.25],
            "2026-10-05": ["PLN": 5.0, "USD": 1.0],
        ], fetchedAt: ["2026-10": Date()])
        func expense(_ amountMinor: Int, _ currency: String, on day: Int) -> ExpenseRecord {
            ExpenseRecord(
                amountMinor: amountMinor,
                currency: currency,
                category: .groceries,
                spentAt: calendar.date(from: DateComponents(year: 2026, month: 10, day: day))!,
                paidBy: user,
                createdBy: user,
                shares: [ExpenseShareRecord(userId: user, amountMinor: amountMinor)]
            )
        }
        // Saturday the 3rd has no rate of its own, so the 1st applies; the 6th uses the 5th.
        let expenses = [expense(1_000, "PLN", on: 2), expense(1_000, "EUR", on: 3), expense(1_000, "USD", on: 6)]

        let summary = ExpenseStore.makeSummary(expenses: expenses, userId: user, currency: "PLN", rates: rates, calendar: calendar)

        XCTAssertEqual(summary.totalMine.amountMinor, 1_000 + 4_000 + 5_000)
        XCTAssertEqual(summary.totalMine.currencyCode, "PLN")
        XCTAssertEqual(summary.convertedCount, 2)
        XCTAssertEqual(summary.unconvertedCount, 0)
        XCTAssertEqual(rates.convert(4_000, from: "PLN", to: "EUR", on: expenses[1].spentAt, calendar: calendar), 1_000)
        XCTAssertNil(rates.convert(100, from: "EUR", to: "PLN", on: calendar.date(from: DateComponents(year: 2026, month: 9, day: 30))!, calendar: calendar), "No rate before the first loaded day")

        // With only September loaded, October waits for its own rates instead of reusing September's last one.
        let september = ExchangeRates(days: ["2026-09-30": ["PLN": 4.0]], fetchedAt: ["2026-09": Date()])
        XCTAssertNotNil(september.convert(100, from: "EUR", to: "PLN", on: calendar.date(from: DateComponents(year: 2026, month: 9, day: 30))!, calendar: calendar))
        XCTAssertNil(september.convert(100, from: "EUR", to: "PLN", on: expenses[1].spentAt, calendar: calendar))

        // November's lead days reach back into October, but October itself was never loaded.
        let gap = ExchangeRates(days: ["2026-09-30": ["PLN": 4.0], "2026-10-26": ["PLN": 4.2]], fetchedAt: ["2026-09": Date(), "2026-11": Date()])
        XCTAssertNil(gap.convert(100, from: "EUR", to: "PLN", on: calendar.date(from: DateComponents(year: 2026, month: 10, day: 10))!, calendar: calendar))
    }

    func testPaidForOthersStaysOutOfTheTotal() {
        // Alice pays 90 zł for three; each of the others owes her 30 zł.
        let expense = sharedExpense(9000, createdBy: user, shares: [
            ExpenseShareRecord(userId: user, amountMinor: 3000),
            ExpenseShareRecord(userId: other, amountMinor: 3000),
            ExpenseShareRecord(userId: third, amountMinor: 3000),
        ])
        let payer = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(payer.totalMine.amountMinor, 3000)
        XCTAssertEqual(payer.frontedForOthers.amountMinor, 6000)

        let participant = ExpenseStore.makeSummary(expenses: [expense], userId: other)
        XCTAssertEqual(participant.totalMine.amountMinor, 3000, "A borrowed share is real spending")
        XCTAssertEqual(participant.frontedForOthers.amountMinor, 0)
    }

    func testPaidEntirelyForSomeoneElseCountsOnlyAsFronted() {
        let expense = sharedExpense(5000, createdBy: user, shares: [
            ExpenseShareRecord(userId: user, amountMinor: 0),
            ExpenseShareRecord(userId: other, amountMinor: 5000),
        ])
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 0)
        XCTAssertEqual(summary.frontedForOthers.amountMinor, 5000)
        XCTAssertTrue(summary.categoryBreakdown.isEmpty)
    }

    func testFrontedLeavesOutPendingAndDeclinedShares() {
        let expense = sharedExpense(9000, createdBy: user, shares: [
            ExpenseShareRecord(userId: user, amountMinor: 3000),
            ExpenseShareRecord(userId: other, amountMinor: 3000, status: .pending),
            ExpenseShareRecord(userId: third, amountMinor: 3000, status: .rejected),
        ])
        XCTAssertEqual(ExpenseStore.makeSummary(expenses: [expense], userId: user).frontedForOthers.amountMinor, 0)
    }

    func testFrontedWaitsForThePayerToAccept() {
        // Bob added it saying Alice paid; until Alice accepts, nobody owes her anything.
        let expense = sharedExpense(4000, createdBy: other, paidBy: user, shares: [
            ExpenseShareRecord(userId: other, amountMinor: 2000),
            ExpenseShareRecord(userId: user, amountMinor: 2000, status: .pending),
        ])
        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user)
        XCTAssertEqual(summary.totalMine.amountMinor, 0)
        XCTAssertEqual(summary.frontedForOthers.amountMinor, 0)
    }

    func testFrontedConvertsAtTheDaysRate() {
        let calendar = AppPreferences.calendar
        let day = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1))!
        let rates = ExchangeRates(days: ["2026-10-01": ["PLN": 4.0]], fetchedAt: ["2026-10": Date()])
        var expense = sharedExpense(2000, createdBy: user, shares: [
            ExpenseShareRecord(userId: user, amountMinor: 0),
            ExpenseShareRecord(userId: other, amountMinor: 2000),
        ], spentAt: day)
        expense.currency = "EUR"

        let summary = ExpenseStore.makeSummary(expenses: [expense], userId: user, currency: "PLN", rates: rates, calendar: calendar)
        XCTAssertEqual(summary.frontedForOthers.amountMinor, 8000)
        XCTAssertEqual(summary.convertedCount, 1)

        let missingRate = ExpenseStore.makeSummary(expenses: [expense], userId: user, currency: "PLN", calendar: calendar)
        XCTAssertEqual(missingRate.frontedForOthers.amountMinor, 0)
        XCTAssertEqual(missingRate.unconvertedCount, 1)
    }

    func testPendingAcceptanceIsPerUser() {
        let expense = ExpenseRecord(
            amountMinor: 3000,
            category: .shopping,
            paidBy: user,
            createdBy: user,
            shares: [
                ExpenseShareRecord(userId: user, amountMinor: 1000, status: .accepted),
                ExpenseShareRecord(userId: other, amountMinor: 1000, status: .accepted),
                ExpenseShareRecord(userId: third, amountMinor: 1000, status: .pending),
            ]
        )

        XCTAssertFalse(expense.isPendingAcceptance(for: user))
        XCTAssertFalse(expense.isPendingAcceptance(for: other))
        XCTAssertTrue(expense.isPendingAcceptance(for: third))
    }

    func testRejectedShareDoesNotCount() {
        let expense = sharedExpense(1000, createdBy: other, shares: [
            ExpenseShareRecord(userId: other, amountMinor: 500),
            ExpenseShareRecord(userId: user, amountMinor: 500, status: .rejected),
        ])
        XCTAssertEqual(ExpenseStore.makeSummary(expenses: [expense], userId: user).totalMine.amountMinor, 0)
    }

    func testCategoriesAreOrderedBySpendThenName() {
        let summary = ExpenseStore.makeSummary(expenses: [
            personalExpense(300, category: .transport),
            personalExpense(500, category: .groceries),
            personalExpense(300, category: .dining),
            personalExpense(200, category: .groceries),
        ], userId: user)

        XCTAssertEqual(summary.totalMine.amountMinor, 1300)
        XCTAssertEqual(summary.categoryBreakdown, [
            CategorySpendSlice(category: .groceries, amountMinor: 700),
            CategorySpendSlice(category: .dining, amountMinor: 300),
            CategorySpendSlice(category: .transport, amountMinor: 300),
        ])
    }

    func testCustomCategoriesGetTheirOwnSlice() {
        let pets = CustomCategory(id: UUID(), ownerId: user, name: "Pets", symbol: "pawprint.fill", colorHex: "9C7A55")
        var vet = personalExpense(400, category: .other)
        vet.spendCategory = .custom(pets)
        let summary = ExpenseStore.makeSummary(expenses: [vet, personalExpense(100, category: .other)], userId: user)

        XCTAssertEqual(vet.category, .other, "Custom categories are filed under Other")
        XCTAssertEqual(summary.categoryBreakdown, [
            CategorySpendSlice(category: .custom(pets), amountMinor: 400),
            CategorySpendSlice(category: .other, amountMinor: 100),
        ])
    }

    func testCreatorIsNeverPendingOnTheirOwnExpense() {
        let expense = sharedExpense(1000, createdBy: user, shares: [
            ExpenseShareRecord(userId: user, amountMinor: 500, status: .pending),
            ExpenseShareRecord(userId: other, amountMinor: 500, status: .pending),
        ])
        XCTAssertFalse(expense.isPendingAcceptance(for: user))
        XCTAssertTrue(expense.isPendingAcceptance(for: other))
        XCTAssertFalse(expense.isPendingAcceptance(for: third))
    }

    func testRecordHelpers() {
        var expense = personalExpense(1250)
        XCTAssertFalse(expense.isShared)
        XCTAssertEqual(expense.displayTitle, "Groceries")
        expense.title = "   "
        XCTAssertEqual(expense.displayTitle, "Groceries")
        XCTAssertFalse(expense.hasCustomTitle)
        expense.title = "Weekly shop"
        XCTAssertEqual(expense.displayTitle, "Weekly shop")
        XCTAssertEqual(expense.share(for: other).amountMinor, 0)
        XCTAssertEqual(expense.share(for: user).amountMinor, 1250)
    }
}

final class ExpenseShareAcceptanceTests: XCTestCase {
    let creator = TestUser.alice
    let partner = TestUser.bob
    let trustingPartner = TestUser.carol

    func testNewSharesAreAcceptedOnlyForTheCreatorAndTrustingPartners() {
        let draft = sharedExpense(900, createdBy: creator, shares: [])
        let shares = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: [
                .init(userId: creator, amountMinor: 300),
                .init(userId: partner, amountMinor: 300),
                .init(userId: trustingPartner, amountMinor: 300),
            ],
            expense: draft,
            usersTrustingCreator: [trustingPartner]
        )

        XCTAssertEqual(shares.map(\.status), [.accepted, .pending, .accepted])
        XCTAssertEqual(shares.map(\.acceptedViaTrust), [false, false, true])
        XCTAssertNil(shares[1].respondedAt)
    }

    func testParticipantOwingNothingIsNotAskedToAccept() {
        let draft = sharedExpense(900, createdBy: creator, shares: [])
        let shares = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: [.init(userId: creator, amountMinor: 900), .init(userId: partner, amountMinor: 0)],
            expense: draft
        )

        XCTAssertEqual(shares[1].status, .accepted)
        XCTAssertNotNil(shares[1].respondedAt)
        XCTAssertFalse(shares[1].acceptedViaTrust)
    }

    func testPayerWithZeroShareStillAnswers() {
        let draft = sharedExpense(900, createdBy: creator, paidBy: partner, shares: [])
        let shares = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: [.init(userId: creator, amountMinor: 900), .init(userId: partner, amountMinor: 0)],
            expense: draft
        )

        XCTAssertEqual(shares[1].status, .pending)
    }

    func testKeptPendingZeroShareIsAccepted() {
        let previous = sharedExpense(1000, createdBy: creator, shares: [
            ExpenseShareRecord(userId: creator, amountMinor: 1000),
            ExpenseShareRecord(userId: partner, amountMinor: 0, status: .pending),
        ])
        let rebuilt = [
            ExpenseShareRecord(userId: creator, amountMinor: 1000),
            ExpenseShareRecord(userId: partner, amountMinor: 0, status: .accepted),
        ]
        let kept = ExpenseShareAcceptance.preservingResponses(rebuilt, from: previous, paidBy: creator, currency: "PLN", forced: [creator])
        XCTAssertEqual(kept[1].status, .accepted)
    }

    func testZeroShareRaisedByAnEditAsksAgain() {
        let previous = sharedExpense(1000, createdBy: creator, shares: [
            ExpenseShareRecord(userId: creator, amountMinor: 1000),
            ExpenseShareRecord(userId: partner, amountMinor: 0, status: .accepted, respondedAt: Date()),
        ])
        let rebuilt = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: [.init(userId: creator, amountMinor: 500), .init(userId: partner, amountMinor: 500)],
            expense: previous
        )
        let kept = ExpenseShareAcceptance.preservingResponses(rebuilt, from: previous, paidBy: creator, currency: "PLN", forced: [creator])
        XCTAssertEqual(kept[1].status, .pending)
        XCTAssertNil(kept[1].respondedAt)
    }

    func testRecalculatedSharesKeepTheirIds() {
        let existing = ExpenseShareRecord(userId: partner, amountMinor: 500)
        let expense = sharedExpense(1000, createdBy: creator, shares: [ExpenseShareRecord(userId: creator, amountMinor: 500), existing])
        let shares = ExpenseShareAcceptance.sharesWithAcceptance(
            calculatedShares: [.init(userId: creator, amountMinor: 400), .init(userId: partner, amountMinor: 600)],
            expense: expense
        )
        XCTAssertEqual(shares[1].id, existing.id)
    }

    func testUnchangedAmountsKeepTheirAnswerIncludingRejections() {
        let previous = sharedExpense(1000, createdBy: creator, shares: [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .rejected),
        ])
        let rebuilt = [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .pending),
        ]
        let kept = ExpenseShareAcceptance.preservingResponses(rebuilt, from: previous, paidBy: creator, currency: "PLN", forced: [creator])
        XCTAssertEqual(kept[1].status, .rejected)
    }

    func testChangedAmountPayerOrCurrencyAsksAgain() {
        let previous = sharedExpense(1000, createdBy: creator, shares: [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .accepted),
        ])
        let pending = [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .pending),
        ]
        XCTAssertEqual(ExpenseShareAcceptance.preservingResponses(pending, from: previous, paidBy: partner, currency: "PLN", forced: [creator])[1].status, .pending)
        XCTAssertEqual(ExpenseShareAcceptance.preservingResponses(pending, from: previous, paidBy: creator, currency: "EUR", forced: [creator])[1].status, .pending)

        let changed = [
            ExpenseShareRecord(userId: creator, amountMinor: 400),
            ExpenseShareRecord(userId: partner, amountMinor: 600, status: .pending),
        ]
        XCTAssertEqual(ExpenseShareAcceptance.preservingResponses(changed, from: previous, paidBy: creator, currency: "PLN", forced: [creator])[1].status, .pending)
    }

    func testForcedUsersKeepTheStatusAlreadyAssigned() {
        let previous = sharedExpense(1000, createdBy: creator, shares: [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .rejected),
        ])
        let proposed = [
            ExpenseShareRecord(userId: creator, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500, status: .accepted),
        ]
        let kept = ExpenseShareAcceptance.preservingResponses(proposed, from: previous, paidBy: creator, currency: "PLN", forced: [creator, partner])
        XCTAssertEqual(kept[1].status, .accepted)
    }
}

final class DatePeriodHeaderTitleTests: XCTestCase {
    func testHeaderTitleDropsTheYearOnlyInTheCurrentYear() {
        let now = AppPreferences.calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))!
        let thisYear = DatePeriod.month(year: 2026, month: 9).headerTitle(now: now)
        XCTAssertFalse(thisYear.contains("2026"))
        XCTAssertFalse(thisYear.isEmpty)
        XCTAssertEqual(DatePeriod.month(year: 2025, month: 9).headerTitle(now: now), DatePeriod.month(year: 2025, month: 9).displayTitle)
    }
}
