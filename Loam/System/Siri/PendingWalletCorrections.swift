import Foundation

/// Wallet payments whose category the on-device model still needs to choose. Kept on the device so
/// a lock-screen automation that runs out of background time can finish once Loam is open again.
enum PendingWalletCategoryCorrection {
    private static let payments = PendingWalletPayments(keyPrefix: "loam.pendingWalletCategory")

    static func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID) {
        guard payment.modelPending == true else { return }
        payments.remember(payment, expenseId: expenseId, userId: userId)
    }

    static func forget(expenseId: UUID, userId: UUID) {
        payments.forget(expenseId: expenseId, userId: userId)
    }

    /// Runs every remembered pick for this account. Call when Loam becomes active.
    @MainActor
    static func resumePending(userId: UUID) async {
        for entry in payments.all(userId: userId) {
            await LogWalletPaymentIntent.correctCategory(
                for: entry.payment, expenseId: entry.expenseId, userId: userId
            )
        }
    }
}

/// Wallet payments whose merchant name hasn't been tidied yet. The model often needs longer than a
/// lock-screen automation gets, so what is left gets one more, unhurried try once Loam is open.
enum PendingWalletMerchantCorrection {
    private static let payments = PendingWalletPayments(keyPrefix: "loam.pendingWalletMerchant")

    /// `found` is a correction that still has to reach the server, so a retry doesn't ask the model again.
    static func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID, found: WalletTitleCorrection? = nil) {
        guard payment.merchant != nil else { return }
        payments.remember(payment, expenseId: expenseId, userId: userId, foundName: found)
    }

    static func forget(expenseId: UUID, userId: UUID) {
        payments.forget(expenseId: expenseId, userId: userId)
    }

    /// Forgets a payment no name was found for. One an overlapping try did find still has to be sent.
    static func giveUp(expenseId: UUID, userId: UUID) {
        let isFound = payments.all(userId: userId).contains { $0.expenseId == expenseId && $0.foundName != nil }
        if !isFound { forget(expenseId: expenseId, userId: userId) }
    }

    /// Retries every remembered name for this account. Call when Loam becomes active.
    @MainActor
    static func resumePending(
        userId: UUID,
        using normalize: ((WalletPayment) async -> WalletTitleCorrection?)? = nil
    ) async {
        for entry in payments.all(userId: userId) {
            var answer = normalize
            if let found = entry.foundName { answer = { _ in found } }
            await LogWalletPaymentIntent.correctMerchant(
                for: entry.payment, expenseId: entry.expenseId, userId: userId, isLastTry: true, using: answer
            )
        }
    }
}

/// Saved Wallet payments that still wait for a correction, per account, in this device's defaults.
private struct PendingWalletPayments {
    struct Entry: Codable {
        var expenseId: UUID
        var payment: WalletPayment
        var foundName: WalletTitleCorrection?
    }

    let keyPrefix: String

    func remember(_ payment: WalletPayment, expenseId: UUID, userId: UUID, foundName: WalletTitleCorrection? = nil) {
        var entries = load(userId: userId)
        entries[expenseId.uuidString.lowercased()] = Entry(expenseId: expenseId, payment: payment, foundName: foundName)
        save(entries, userId: userId)
    }

    func forget(expenseId: UUID, userId: UUID) {
        var entries = load(userId: userId)
        guard entries.removeValue(forKey: expenseId.uuidString.lowercased()) != nil else { return }
        save(entries, userId: userId)
    }

    func all(userId: UUID) -> [Entry] {
        Array(load(userId: userId).values)
    }

    private func defaultsKey(_ userId: UUID) -> String {
        "\(keyPrefix).\(userId.uuidString.lowercased())"
    }

    private func load(userId: UUID) -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey(userId)),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }

    private func save(_ entries: [String: Entry], userId: UUID) {
        let key = defaultsKey(userId)
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
