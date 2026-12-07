import Foundation

extension ItemSplitDraft {
    /// Adds what a receipt scan found as items, after the ones already there. Rows that were added
    /// and never filled in make way for them, and the split goes back to items, where they live.
    /// Returns how many didn't fit.
    @discardableResult
    mutating func addScannedItems(_ receipt: ParsedReceipt) -> Int {
        items.removeAll { $0.amountMinor == 0 && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let room = max(0, Self.maxItems - items.count)
        items += receipt.items.prefix(room).map {
            ExpenseItemRecord(name: $0.name, amountMinor: $0.amountMinor, quantity: $0.quantity, source: .scan)
        }
        mode = .items
        clearsItemsOnSave = false
        return max(0, receipt.items.count - room)
    }
}

extension ParsedReceipt {
    /// When the expense was made, or nil for no date or a day that hasn't come. Receipts are dated
    /// at noon, so one from this morning is moved back to now.
    func spendDate(now: Date = Date(), calendar: Calendar) -> Date? {
        guard let date, calendar.compare(date, to: now, toGranularity: .day) != .orderedDescending else { return nil }
        return min(date, now)
    }
}
