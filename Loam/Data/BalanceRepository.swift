import Foundation

protocol BalanceRepository: Sendable {
    func fetchBalances(for userId: UUID) async throws -> BalanceSnapshot
    func fetchHistory(for userId: UUID, personId: UUID) async throws -> [BalanceHistoryEntry]
    /// Records a payment one way or the other. One with a settlement counts toward every open balance with
    /// the person: paying part of the total lowers each by the same share, and paying more leaves the rest
    /// owed the other way, in the currency paid.
    func record(_ repayment: PendingRepayment, userId: UUID) async throws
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
