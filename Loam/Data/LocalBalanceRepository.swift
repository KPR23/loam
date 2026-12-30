import Foundation

actor LocalBalanceRepository: BalanceRepository {
    private let repaymentsKey = "loam.local.repayments"

    private struct BalanceKey: Hashable {
        let personId: UUID
        let currencyCode: String
    }

    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot {
        let expenses = try loadExpenses()
        var net: [BalanceKey: Int] = [:]
        var awaiting: [BalanceKey: (amountMinor: Int, count: Int)] = [:]
        for expense in expenses where !expense.isRefunded {
            let payerAccepted = expense.shareRecord(for: expense.paidBy)?.status == .accepted
            if expense.paidBy == userId, payerAccepted {
                for share in expense.shares where share.userId != userId && share.status == .pending && share.amountMinor > 0 {
                    let key = BalanceKey(personId: share.userId, currencyCode: expense.currency.uppercased())
                    awaiting[key, default: (0, 0)].amountMinor += share.amountMinor
                    awaiting[key, default: (0, 0)].count += 1
                }
            }
            for share in expense.shares where share.userId != expense.paidBy && payerAccepted && share.status == .accepted {
                // A participant owes the payer their accepted share.
                let payerKey = BalanceKey(personId: share.userId, currencyCode: expense.currency.uppercased())
                let debtorKey = BalanceKey(personId: expense.paidBy, currencyCode: expense.currency.uppercased())
                if expense.paidBy == userId { net[payerKey, default: 0] += share.amountMinor }
                if share.userId == userId { net[debtorKey, default: 0] -= share.amountMinor }
            }
        }
        for payment in try loadRepayments() where !payment.isReversed {
            if payment.toUserId == userId {
                net[BalanceKey(personId: payment.fromUserId, currencyCode: payment.currencyCode.uppercased()), default: 0] -= payment.amountMinor
            }
            if payment.fromUserId == userId {
                net[BalanceKey(personId: payment.toUserId, currencyCode: payment.currencyCode.uppercased()), default: 0] += payment.amountMinor
            }
        }
        return BalanceSnapshot(
            balances: net.filter { $0.value != 0 }.map {
                PersonBalance(personId: $0.key.personId, displayName: SplitPartnerOption.displayName(for: $0.key.personId), amountMinor: $0.value, currencyCode: $0.key.currencyCode)
            }.sorted {
                $0.displayName == $1.displayName
                    ? $0.currencyCode < $1.currencyCode
                    : $0.displayName < $1.displayName
            },
            awaiting: awaiting.map {
                AwaitingBalance(personId: $0.key.personId, amountMinor: $0.value.amountMinor, currencyCode: $0.key.currencyCode, expenseCount: $0.value.count)
            }
        )
    }

    /// Mirrors the `balance_history` RPC: every share and repayment between the two people, newest first.
    func fetchHistory(for userId: UUID, personId: UUID) async throws -> [BalanceHistoryEntry] {
        var entries: [BalanceHistoryEntry] = []
        for expense in try loadExpenses() {
            for share in expense.shares where (expense.paidBy == userId && share.userId == personId) || (expense.paidBy == personId && share.userId == userId) {
                entries.append(BalanceHistoryEntry(
                    id: expense.id,
                    kind: .purchase,
                    title: ExpenseName.trimmed(expense.title) ?? ExpenseName.trimmed(expense.merchant) ?? expense.category.rawValue,
                    amountMinor: expense.paidBy == userId ? share.amountMinor : -share.amountMinor,
                    occurredAt: expense.spentAt,
                    status: share.status,
                    payerStatus: expense.shareRecord(for: expense.paidBy)?.status,
                    currencyCode: expense.currency.uppercased(),
                    categoryName: expense.category.rawValue,
                    isRefunded: expense.isRefunded
                ))
            }
        }
        for payment in try loadRepayments() where (payment.fromUserId == userId && payment.toUserId == personId) || (payment.toUserId == userId && payment.fromUserId == personId) {
            // A settlement shows once, as what was paid.
            guard payment.settlementId == nil || payment.settlementPaid != nil else { continue }
            let paid = payment.settlementPaid ?? Money(amountMinor: payment.amountMinor, currencyCode: payment.currencyCode)
            entries.append(BalanceHistoryEntry(
                id: payment.id,
                kind: payment.isReversed ? .reversal : .repayment,
                title: payment.note ?? String(localized: "Repayment"),
                amountMinor: payment.toUserId == userId ? -paid.amountMinor : paid.amountMinor,
                occurredAt: payment.paidAt,
                status: nil,
                payerStatus: nil,
                currencyCode: paid.currencyCode,
                categoryName: nil
            ))
        }
        return entries.sorted { $0.occurredAt > $1.occurredAt }
    }

    func createRepayment(from userId: UUID, to personId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws {
        guard amountMinor > 0 else { throw BalanceRepositoryError.invalidAmount }
        let debt = try await fetchBalances(for: userId).balances.first(where: {
            $0.personId == personId && $0.currencyCode.caseInsensitiveCompare(currencyCode) == .orderedSame
        })?.amountMinor ?? 0
        guard debt < 0, amountMinor <= -debt else { throw BalanceRepositoryError.exceedsDebt }
        var records = try loadRepayments()
        guard !records.contains(where: { $0.id == operationId }) else { return }
        records.append(RepaymentRecord(id: operationId, fromUserId: userId, toUserId: personId, amountMinor: amountMinor, currencyCode: currencyCode.uppercased(), note: note, paidAt: paidAt, createdAt: Date(), reversedAt: nil))
        try save(records)
    }

    func createReceivedRepayment(from personId: UUID, to userId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws {
        guard amountMinor > 0 else { throw BalanceRepositoryError.invalidAmount }
        let owed = try await fetchBalances(for: userId).balances.first(where: {
            $0.personId == personId && $0.currencyCode.caseInsensitiveCompare(currencyCode) == .orderedSame
        })?.amountMinor ?? 0
        guard owed > 0, amountMinor <= owed else { throw BalanceRepositoryError.exceedsDebt }
        var records = try loadRepayments()
        guard !records.contains(where: { $0.id == operationId }) else { return }
        records.append(RepaymentRecord(id: operationId, fromUserId: personId, toUserId: userId, amountMinor: amountMinor, currencyCode: currencyCode.uppercased(), note: note, paidAt: paidAt, createdAt: Date(), reversedAt: nil))
        try save(records)
    }

    /// Mirrors the `settle_balance` RPC: one row per currency, the first of which stands for the payment.
    func settle(_ repayment: PendingRepayment, settlement: Settlement, userId: UUID) async throws {
        guard repayment.amountMinor > 0 else { throw BalanceRepositoryError.invalidAmount }
        var records = try loadRepayments()
        guard !records.contains(where: { $0.id == repayment.operationId }) else { return }
        let open = try await fetchBalances(for: userId).balances.filter { $0.personId == repayment.personId }
            .map { Money(amountMinor: $0.amountMinor, currencyCode: $0.currencyCode) }
        guard !open.isEmpty, settlement.netMinor != 0, Set(open) == Set(settlement.balances) else { throw BalanceRepositoryError.balanceChanged }

        let paid = Money(amountMinor: repayment.amountMinor, currencyCode: repayment.currencyCode)
        let changes = settlement.changes(paying: paid, isReceived: repayment.isReceived)
        guard let lead = changes.first else { throw BalanceRepositoryError.paymentTooSmall }
        for change in changes {
            let isLead = change == lead
            let isPaid = change.amountMinor > 0
            records.append(RepaymentRecord(
                id: isLead ? repayment.operationId : UUID(),
                fromUserId: isPaid ? userId : repayment.personId,
                toUserId: isPaid ? repayment.personId : userId,
                amountMinor: abs(change.amountMinor),
                currencyCode: change.currencyCode,
                note: isLead ? repayment.note : nil,
                paidAt: repayment.paidAt,
                createdAt: Date(),
                reversedAt: nil,
                settlementId: repayment.operationId,
                settlementPaid: isLead ? paid : nil
            ))
        }
        try save(records)
    }

    private func loadExpenses() throws -> [ExpenseRecord] {
        guard let data = UserDefaults.standard.data(forKey: "loam.local.expenses") else { return [] }
        return try JSONDecoder().decode([ExpenseRecord].self, from: data)
    }
    private func loadRepayments() throws -> [RepaymentRecord] {
        guard let data = UserDefaults.standard.data(forKey: repaymentsKey) else { return [] }
        return try JSONDecoder().decode([RepaymentRecord].self, from: data)
    }
    private func save(_ records: [RepaymentRecord]) throws { UserDefaults.standard.set(try JSONEncoder().encode(records), forKey: repaymentsKey) }
}
