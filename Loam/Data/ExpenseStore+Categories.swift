import Foundation

extension ExpenseStore {
    /// The pass that files accepted shares under a category.
    enum ShareFiling {
        case idle, running
        /// A refresh asked for filing during a pass, so one more follows it.
        case runningThenAgain
    }

    /// Files accepted shares that have no category of their own yet, in the background: the
    /// on-device model can take a while, and the expense already shows under the sender's category meanwhile.
    func scheduleShareFiling(userId: UUID) {
        guard filesShareCategories else { return }
        guard shareFiling == .idle else {
            shareFiling = .runningThenAgain
            return
        }
        // Set before the task starts, so a second call doesn't start another.
        shareFiling = .running
        Task {
            repeat {
                shareFiling = .running
                await fileUnfiledShares(userId: userId)
            } while shareFiling == .runningThenAgain && currentUserId == userId
            shareFiling = .idle
        }
    }

    private static func isUnfiled(_ expense: ExpenseRecord, for userId: UUID) -> Bool {
        guard expense.createdBy != userId, let share = expense.shareRecord(for: userId) else { return false }
        return share.status == .accepted && share.ownCategory == nil
    }

    private func fileUnfiledShares(userId: UUID) async {
        var seen = Set<UUID>()
        let unfiled = (expenses + detachedExpenses).filter { Self.isUnfiled($0, for: userId) && seen.insert($0.id).inserted }
        // Custom categories must be loaded first, or a Pro member's own would never be offered.
        if CategoryCustomizer.shared.isActive { await CustomCategoryStore.shared.loadIfNeeded(userId: userId) }
        // A few per pass, so the model never keeps working for long; the rest follow on the next refresh.
        for expense in unfiled.prefix(20) {
            guard currentUserId == userId, isUsableOnline else { return }
            let category = await ShareCategoryResolver.current.resolve(expense, for: userId)
            // The member may have filed it themselves while the model was thinking.
            guard currentUserId == userId, let latest = knownExpense(id: expense.id), Self.isUnfiled(latest, for: userId) else { continue }
            do {
                let isFiled = try await repository.setShareCategory(
                    expenseId: latest.id, userId: userId, category: category, onlyIfUnfiled: true
                )
                // Skipped when the member (or another device) filed it meanwhile; the next refresh shows theirs.
                if isFiled { showShareCategory(category, expenseId: latest.id, userId: userId) }
            } catch where Connectivity.isOfflineError(error) {
                return
            } catch {
                LoamErrorCapture.capture("expense.share_category_failed")
            }
        }
    }

    /// The member's own choice for their share of someone else's expense. It also teaches
    /// the next expense filed under the same category by that sender.
    func fileOwnCategory(of expense: ExpenseRecord, as category: SpendCategory, userId: UUID) async {
        guard expense.createdBy != userId, expense.shareRecord(for: userId)?.status == .accepted else { return }
        guard isUsableOnline else {
            lastError = OfflineError.requiresConnection.localizedDescription
            return
        }
        let repository = repository
        do {
            try await LoamErrorCapture.withCapture("expense.share_category_failed") {
                try await repository.setShareCategory(expenseId: expense.id, userId: userId, category: category, onlyIfUnfiled: false)
            }
            ShareCategoryMemory.standard.remember(category, forSender: expense.spendCategory, userId: userId)
            showShareCategory(category, expenseId: expense.id, userId: userId)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Pro: adds the category the sender filed the expense under to the member's own and files their share there.
    func addSenderCategory(for expense: ExpenseRecord, userId: UUID) async {
        guard let sender = expense.customCategory, sender.ownerId != userId else { return }
        let copy = CustomCategory(id: UUID(), ownerId: userId, name: sender.name, symbol: sender.symbol, colorHex: sender.colorHex)
        do {
            try await CustomCategoryStore.shared.save(copy)
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        await fileOwnCategory(of: expense, as: .custom(copy), userId: userId)
    }

    private func showShareCategory(_ category: SpendCategory, expenseId: UUID, userId: UUID) {
        // A write that finishes after the account changed must not touch the new account's state.
        guard currentUserId == userId else { return }
        updateLoaded(expenseId) { expense in
            guard let index = expense.shares.firstIndex(where: { $0.userId == userId }) else { return }
            expense.shares[index].category = category.builtInCategory
            expense.shares[index].customCategory = category.customCategory
        }
        listsDidChange(userId: userId)
    }
}
