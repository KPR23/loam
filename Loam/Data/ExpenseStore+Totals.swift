import Foundation

extension ExpenseStore {
    /// Totals are in `currency`. Expenses in another currency convert at the rate of the day
    /// they were spent; those without a loaded rate are left out and counted instead.
    nonisolated static func makeSummary(
        expenses: [ExpenseRecord],
        userId: UUID,
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        calendar: Calendar = AppPreferences.calendar
    ) -> MonthSpendSummary {
        var total = 0
        var shared = 0
        var fronted = 0
        var converted = 0
        var unconverted = 0
        var byCategory: [SpendCategory: Int] = [:]
        for expense in expenses {
            let original = expense.acceptedShareMinor(for: userId)
            let frontedOriginal = expense.frontedForOthersMinor(by: userId)
            guard original != 0 || frontedOriginal != 0 else { continue }
            func convert(_ amount: Int) -> Int? {
                amount == 0 ? 0 : rates.convert(amount, from: expense.currency, to: currency, on: expense.spentAt, calendar: calendar)
            }
            guard let mine = convert(original), let frontedHere = convert(frontedOriginal) else {
                unconverted += 1
                continue
            }
            if expense.currency.uppercased() != currency.uppercased() { converted += 1 }
            fronted += frontedHere
            total += mine
            if mine > 0 {
                byCategory[expense.spendCategory(for: userId), default: 0] += mine
            }
            if expense.isSharedWithOthers(for: userId) {
                shared += mine
            }
        }
        let categoryBreakdown = byCategory
            .map { CategorySpendSlice(category: $0.key, amountMinor: $0.value) }
            .sorted { lhs, rhs in
                if lhs.amountMinor != rhs.amountMinor {
                    return lhs.amountMinor > rhs.amountMinor
                }
                return lhs.category.displayName < rhs.category.displayName
            }
        return MonthSpendSummary(
            totalMine: Money(amountMinor: total, currencyCode: currency),
            sharedShare: Money(amountMinor: shared, currencyCode: currency),
            frontedForOthers: Money(amountMinor: fronted, currencyCode: currency),
            categoryBreakdown: categoryBreakdown,
            convertedCount: converted,
            unconvertedCount: unconverted
        )
    }

    /// Nil when nothing was spent in the whole month before (a new account, say): "more than nothing" says little.
    nonisolated static func makeSpendComparison(
        current: [ExpenseRecord],
        previous: [ExpenseRecord],
        window: SpendComparisonWindow,
        userId: UUID,
        currency: String = AppPreferences.defaultCurrencyCode,
        rates: ExchangeRates = .empty,
        calendar: Calendar = AppPreferences.calendar
    ) -> SpendComparison? {
        func total(_ expenses: [ExpenseRecord], in range: Range<Date>) -> Money {
            makeSummary(
                expenses: expenses.filter { range.contains($0.spentAt) },
                userId: userId,
                currency: currency,
                rates: rates,
                calendar: calendar
            ).totalMine
        }
        let previousMonthStart = window.previous.lowerBound
        let previousMonthEnd = window.current.lowerBound
        guard total(previous, in: previousMonthStart..<previousMonthEnd).amountMinor > 0 else { return nil }
        return SpendComparison(current: total(current, in: window.current), previous: total(previous, in: window.previous))
    }
}
