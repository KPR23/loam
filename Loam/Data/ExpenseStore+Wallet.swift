import Foundation

extension ExpenseStore {
    /// Applies what Apple Intelligence found for an Apple Pay expense, once, while nobody has edited it.
    /// Returns false when the correction couldn't be sent and is worth trying again later; true once
    /// the server answered, whether it applied the correction or refused it.
    @discardableResult
    func correctWallet(id: UUID, userId: UUID, correction: WalletCorrection) async -> Bool {
        // The name and the category of one payment can be ready at the same time; they go one after another.
        while let running = walletCorrectionTasks[id] { _ = try? await running.value }
        guard !stagedChanges.isBusy(id),
              !sync.pendingChanges(for: userId).contains(where: { $0.expenseId == id }) else { return false }
        let repository = repository
        let task = Task {
            // Cleared before the task ends, so whoever waits for it finds it gone.
            defer { walletCorrectionTasks[id] = nil }
            return try await repository.correctWallet(id: id, userId: userId, correction: correction)
        }
        walletCorrectionTasks[id] = task
        guard let isCorrected = try? await task.value else { return false }
        guard isCorrected else { return true }

        changedInBackground = true
        guard currentUserId == userId else { return true }
        // Apply exactly what the correction saved, so an edit made next starts from its version
        // even when the app is in the background or offline. A copy that has moved on is left alone.
        if stagedChanges[id] == nil { updateLoaded(id) { $0.apply(correction) } }
        listsDidChange(userId: userId)
        return true
    }

    /// Puts back what Apple Intelligence changed. Returns false when the field has been changed since.
    @discardableResult
    func revertWalletCorrection(id: UUID, userId: UUID, field: WalletCorrectionField) async -> Bool {
        await stagedChanges.settle(id)
        _ = try? await walletCorrectionTasks[id]?.value
        do {
            guard try await repository.revertWalletCorrection(id: id, userId: userId, field: field) else { return false }
        } catch {
            LoamErrorCapture.capture("expense.revert_ai_failed")
            lastError = UserFacingError.message(for: error)
            return false
        }
        if currentUserId == userId { historyRevision += 1 }
        await refreshUnlessSwitched(userId: userId)
        return true
    }
}
