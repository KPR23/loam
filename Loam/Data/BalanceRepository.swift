import Foundation

protocol BalanceRepository: Sendable {
    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot
    func fetchHistory(for userId: UUID, personId: UUID) async throws -> [BalanceHistoryEntry]
    func createRepayment(from userId: UUID, to personId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws
    /// The person owed records that `personId` paid them.
    func createReceivedRepayment(from personId: UUID, to userId: UUID, amountMinor: Int, currencyCode: String, note: String?, paidAt: Date, operationId: UUID) async throws
    /// Records a payment that counts toward every open balance with a person. Paying part of the total
    /// lowers each by the same share; paying more leaves the rest owed the other way, in the currency paid.
    func settle(_ repayment: PendingRepayment, settlement: Settlement, userId: UUID) async throws
}

enum BalanceRepositoryError: LocalizedError {
    case invalidAmount
    case exceedsDebt
    case balanceChanged
    case earlierRepaymentWaiting
    /// Rounds to nothing in the currency of the debt.
    case paymentTooSmall

    var errorDescription: String? {
        switch self {
        case .invalidAmount: return String(localized: "Enter a positive amount.")
        case .exceedsDebt: return String(localized: "That payment is larger than the confirmed debt.")
        case .balanceChanged: return String(localized: "The balance changed in the meantime. Check it and try again.")
        case .earlierRepaymentWaiting: return String(localized: "An earlier repayment with this person hasn't synced yet. Try again once you're online.")
        case .paymentTooSmall: return String(localized: "That’s too little to record")
        }
    }
}

enum BalanceRepositoryFactory {
    static func make() -> any BalanceRepository {
        if ExpenseRepositoryFactory.usesLocalStorage { return LocalBalanceRepository() }
        return SupabaseBalanceRepository(client: SupabaseClientProvider.shared!)
    }
}
