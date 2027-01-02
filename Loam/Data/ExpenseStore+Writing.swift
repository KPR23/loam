import Foundation
import UIKit

extension ExpenseStore {
    /// What an edit changes. The rest stays as last known, not as it was when the screen opened.
    enum Edit {
        case details(ExpenseDraft)
        case split(ExpenseDraft.Split, items: [ExpenseItemRecord])

        fileprivate func apply(to expense: inout ExpenseRecord) {
            switch self {
            case let .details(draft): expense.apply(draft)
            case let .split(split, items): expense.apply(split, items: items)
            }
        }

        fileprivate var failureEvent: String {
            switch self {
            case .details: "expense.update_failed"
            case .split: "expense.split_setup_failed"
            }
        }

        fileprivate func message(for original: ExpenseRecord) -> String {
            switch self {
            case .details: String(localized: "Expense updated")
            case .split where original.isShared: String(localized: "Split updated")
            case .split: String(localized: "Expense split")
            }
        }

        fileprivate func failureMessage(for expense: ExpenseRecord) -> String {
            switch self {
            case .details: String(localized: "Couldn't save your changes to \u{201C}\(expense.displayTitle)\u{201D}.")
            case .split: String(localized: "Couldn't save the split for \u{201C}\(expense.displayTitle)\u{201D}.")
            }
        }
    }

    /// Returns the new expense's id, so a notification can offer to undo it. `reloads: false`
    /// skips reloading the list, for background work that has only a few seconds to run.
    @discardableResult
    func add(
        _ draft: ExpenseDraft, userId: UUID, recurring: RecurringRuleRecord? = nil, reloads: Bool = true, source: ExpenseSource = .app
    ) async throws -> UUID {
        var expense = ExpenseRecord(draft, createdBy: userId)
        let rule = recurring?.repeating(expense)
        expense.recurringId = rule?.id
        let change = PendingChange.saveExpense(expense, isNew: true, rule: rule)
        let failureEvent = expense.isShared ? "expense.shared_create_failed" : "expense.personal_create_failed"
        let isSent = try await submit(change, userId: userId, failureEvent: failureEvent, timeout: createTimeout)

        Telemetry.capture(.expenseCreated(shared: expense.isShared, recurring: rule != nil, participantCount: expense.shares.count, source: source))
        Telemetry.captureExpenseCreated(shared: expense.isShared, source: source)
        if userId == DemoAccount.userId { DemoReport.shared.addedExpense() } else { ReviewPrompt.standard.record(.expenseSaved) }
        if expense.isShared {
            RecentSplitPartners.record(expense.participants(besides: userId), for: userId)
        } else if source != .applePay {
            // A Wallet payment's category is a guess; only what the member chose teaches the next one.
            MerchantCategoryMemory.standard.remember(expense.spendCategory, for: expense.merchant, userId: userId)
        }
        if !reloads { changedInBackground = true }
        guard isSent else { return expense.id }

        if expense.isShared { await recordActivity(.shared, expense: expense, userId: userId, recipients: expense.participants(besides: userId)) }
        if reloads {
            await showSaved(change, userId: userId)
        } else {
            if currentUserId == userId, UIApplication.shared.applicationState == .active { show(change, userId: userId) }
            if rule != nil { try await materializeDueRecurring(userId: userId) }
        }
        return expense.id
    }

    func update(_ id: UUID, _ edit: Edit, userId: UUID, undoable: Bool = false) async throws {
        await stagedChanges.settle(id)
        _ = try? await walletCorrectionTasks[id]?.value
        guard let original = knownExpense(id: id), original.createdBy == userId else { throw ExpenseRepositoryError.notFound }
        guard !original.isRefunded else { throw ExpenseRepositoryError.isRefunded }
        var edited = original
        edit.apply(to: &edited)
        edited.updatedAt = Date()
        // Before Undo is offered, so the screen stays open when the amount changed under the split.
        try edited.validate()
        let updated = edited
        let target = DatePeriod(from: updated.spentAt)
        let movedMonth = DatePeriod(from: original.spentAt) != target
        if case .split = edit { RecentSplitPartners.record(updated.participants(besides: userId), for: userId) }

        let persist: @MainActor () async throws -> Void = { [self] in
            let isSent = try await submit(.saveExpense(updated, isNew: false, rule: nil), userId: userId, failureEvent: edit.failureEvent)
            // The next Apple Pay payment at this merchant goes to the category chosen here, unless
            // this is still Apple Intelligence's pick, which isn't the member's choice. Only once the
            // edit is kept: an undone or failed one leaves what the merchant had learned.
            if case .details = edit, updated.categoryCorrectedByAI != true {
                MerchantCategoryMemory.standard.remember(
                    updated.spendCategory, for: updated.merchant, userId: userId,
                    correction: updated.spendCategory != original.spendCategory
                )
            }
            guard isSent else { return }
            // An edit that moved months must also leave the old month's saved copy, or it shows twice.
            if movedMonth, sync.isEnabled() { OfflineSnapshot.apply(.deleteExpense(original, recurringMode: nil), userId: userId) }
            let participants = updated.participants(besides: userId)
            await recordActivity(.edited, expense: updated, userId: userId, recipients: participants)
            for removed in Set(original.participants(besides: userId)).subtracting(participants) {
                await recordActivity(.participantRemoved, expense: original, userId: userId, recipients: [removed])
            }
        }

        // Only a real date-month change needs an immediate persist + reveal. Editing a detached
        // expense (or one outside the loaded month) without changing its month still uses Undo.
        if undoable, !movedMonth {
            let change = StagedExpenseChanges.Change(kind: .save(updated), original: original, failureMessage: edit.failureMessage(for: updated), persist: persist)
            return stagedChanges.stage(change, message: edit.message(for: original), userId: userId)
        }
        let periodAtStart = period
        try await persist()
        // Don't yank Home if the user already changed month while this save ran.
        if movedMonth, period == periodAtStart, isOpen(for: userId) { applyPeriod(target) }
        await refreshUnlessSwitched(userId: userId)
    }

    /// Marks or clears a merchant refund. Creator or payer. Balances drop the obligation; repayments stay.
    func markRefunded(id: UUID, refunded: Bool, userId: UUID) async {
        await stagedChanges.settle(id)
        guard var expense = knownExpense(id: id), expense.canMarkRefund(by: userId) else {
            lastError = UserFacingError.message(for: ExpenseRepositoryError.notFound)
            return
        }
        if expense.isRefunded == refunded { return }
        expense.refundedAt = refunded ? Date() : nil
        do {
            let sent = try await submit(.markRefunded(expense, refunded: refunded), userId: userId, failureEvent: "expense.refund_failed")
            if sent {
                await recordActivity(
                    refunded ? .refunded : .refundUndone, expense: expense, userId: userId, recipients: expense.participants(besides: userId)
                )
            }
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        await refreshUnlessSwitched(userId: userId)
        LoamFeedback.success()
    }

    // MARK: Deleting

    func delete(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        guard userId != DemoAccount.userId else { return }
        await stagedChanges.settle(id)
        do {
            var expense = knownExpense(id: id)
            if expense == nil { expense = await fetchExpense(id: id, userId: userId) }
            guard let expense else { throw ExpenseRepositoryError.notFound }
            try await performDelete(expense, userId: userId, recurringMode: recurringMode)
            await refreshUnlessSwitched(userId: userId)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    /// Deletes an expense this screen may never have loaded, such as one a Wallet automation saved
    /// in the background. One still waiting on the device is dropped from the queue, so it never
    /// reaches the server. Skips the reload, which a background notification action has no time
    /// for; the caller refreshes when the app is on screen. Returns false when it couldn't be deleted.
    @discardableResult
    func deleteSaved(id: UUID, userId: UUID) async -> Bool {
        await stagedChanges.settle(id)
        let waiting = sync.isEnabled() ? sync.pendingChanges(for: userId) : []
        for case let .saveExpense(expense, _, _) in waiting.reversed() where expense.id == id {
            sync.enqueue(.deleteExpense(expense, recurringMode: nil), userId: userId, announce: false)
            forget(expense, userId: userId)
            return true
        }
        guard let expense = await fetchExpense(id: id, userId: userId) else { return false }
        do {
            try await performDelete(expense, userId: userId, recurringMode: nil)
            forget(expense, userId: userId)
            return true
        } catch {
            lastError = UserFacingError.message(for: error)
            return false
        }
    }

    /// Drops a deleted expense from the loaded lists and from the saved copy of its month, which
    /// may not be the month loaded. Otherwise an offline refresh would show it again.
    private func forget(_ expense: ExpenseRecord, userId: UUID) {
        changedInBackground = true
        ExpenseSpotlight.remove(expenseId: expense.id)
        let change = PendingChange.deleteExpense(expense, recurringMode: nil)
        if currentUserId == userId { show(change, userId: userId) }
        if sync.isEnabled() { OfflineSnapshot.apply(change, userId: userId) }
    }

    /// Hides the expense at once and deletes it when its Undo toast goes away. Nothing can be deleted from the demo.
    func deleteWithUndo(id: UUID, userId: UUID, recurringMode: RecurringDeletionMode? = nil) async {
        guard userId != DemoAccount.userId else { return }
        await stagedChanges.settle(id)
        guard let expense = knownExpense(id: id) else {
            return await delete(id: id, userId: userId, recurringMode: recurringMode)
        }
        stagedChanges.stage(
            StagedExpenseChanges.Change(
                kind: .delete(index: expenses.firstIndex { $0.id == id }, period: period),
                original: expense,
                failureMessage: String(localized: "Couldn't delete \u{201C}\(expense.displayTitle)\u{201D}."),
                persist: { [self] in try await performDelete(expense, userId: userId, recurringMode: recurringMode) }
            ),
            message: recurringMode == .stopRecurring ? String(localized: "Expense deleted and stopped repeating") : String(localized: "Expense deleted"),
            userId: userId
        )
    }

    private func performDelete(_ expense: ExpenseRecord, userId: UUID, recurringMode: RecurringDeletionMode?) async throws {
        let isSent = try await submit(
            .deleteExpense(expense, recurringMode: recurringMode), userId: userId, failureEvent: "expense.delete_failed"
        )
        // Sent or saved to send: the expense may sit in a month that isn't loaded, so no reload would drop it.
        ExpenseSpotlight.remove(expenseId: expense.id)
        guard isSent else { return }
        await recordActivity(.deleted, expense: expense, userId: userId, recipients: expense.participants(besides: userId))
        if expense.isRecurring, recurringMode != nil { await rescheduleRecurringReminders(userId: userId) }
    }

    #if DEBUG
    /// Deletes expenses (and recurring rules) this user created. Shared rows created by others remain.
    func clearAllExpenses(userId: UUID) async {
        do {
            try await repository.deleteAllCreatedBy(userId)
            await refreshUnlessSwitched(userId: userId)
            if !expenses.isEmpty {
                lastError = String(localized: "Cleared expenses you created. \(expenses.count) shared expenses from others remain.")
            }
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }
    #endif
}
