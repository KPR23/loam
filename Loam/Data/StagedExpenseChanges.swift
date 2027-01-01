import Foundation
import UIKit

/// Changes shown with Undo. Nothing reaches the backend until their toast goes away,
/// so an undone change never notifies anyone.
@MainActor
final class StagedExpenseChanges {
    struct Change {
        enum Kind {
            /// `index` is where it sat in `expenses` of `period`, to put it back on Undo; nil for one from outside it.
            case delete(index: Int?, period: DatePeriod)
            case save(ExpenseRecord)
        }

        let kind: Kind
        let original: ExpenseRecord
        let failureMessage: String
        /// Writes the change; the refresh after it is the store's.
        let persist: @MainActor () async throws -> Void
        fileprivate(set) var isCommitting = false
    }

    private weak var store: ExpenseStore?
    /// Keyed by expense.
    private var changes: [UUID: Change] = [:] {
        didSet { store?.stagedChangesDidChange() }
    }
    /// Saves in flight, so the next change to the same expense waits for its version.
    private var saves: [UUID: Task<Void, Never>] = [:]

    init(store: ExpenseStore) {
        self.store = store
    }

    subscript(id: UUID) -> Change? { changes[id] }
    var ids: Set<UUID> { Set(changes.keys) }
    var isEmpty: Bool { changes.isEmpty && saves.isEmpty }

    /// Whether a change to this expense waits on Undo or is still saving.
    func isBusy(_ id: UUID) -> Bool { changes[id] != nil || saves[id] != nil }

    func removeAll() { changes = [:] }

    /// Rows as they look with the changes made.
    func apply(to rows: [ExpenseRecord]) -> [ExpenseRecord] {
        rows.compactMap { expense in
            switch changes[expense.id]?.kind {
            case .delete: nil
            case let .save(updated): updated
            case nil: expense
            }
        }
    }

    func stage(_ change: Change, message: String, userId: UUID) {
        let id = change.original.id
        show(change)
        ToastCenter.shared.show(.undoable(
            message,
            undo: { [weak self] in self?.undo(id, userId: userId) },
            commit: { [weak self] in self?.commit(id, userId: userId) }
        ))
    }

    /// Saves a change still waiting on Undo, and any save in flight, before the
    /// expense changes again, so the next save starts from the saved version.
    func settle(_ id: UUID) async {
        if let change = changes[id], !change.isCommitting {
            // Only the toast on screen can hold a change, so ending it commits this one.
            ToastCenter.shared.expireCurrent()
            if let userId = store?.currentUserId { commit(id, userId: userId) }
        }
        await saves[id]?.value
    }

    /// Saves every change still waiting on Undo and waits for every save in flight.
    func settleAll() async {
        for id in Array(changes.keys) { await settle(id) }
        for save in Array(saves.values) { await save.value }
    }

    private func show(_ change: Change) {
        changes[change.original.id] = change
        store?.showStagedChanges()
    }

    private func undo(_ id: UUID, userId: UUID) {
        guard let change = changes[id], !change.isCommitting else { return }
        changes[id] = nil
        store?.putBack(change, userId: userId)
        LoamFeedback.tap()
    }

    /// Saves the change. It stays on screen while saving, then the refresh shows the saved copy.
    private func commit(_ id: UUID, userId: UUID) {
        guard let change = changes[id], !change.isCommitting else { return }
        changes[id]?.isCommitting = true
        let previous = saves[id]
        let save = Task { [weak self] in
            await previous?.value
            // Finishes the save if the app moves to the background meanwhile.
            let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save expense change")
            defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
            var failure: Error?
            do { try await change.persist() } catch { failure = error }
            guard let self, let store else { return }
            changes[id] = nil
            // Shows the expense as saved, or as it was when the save failed. A store
            // that has moved on to another account keeps that account's expenses.
            if store.currentUserId == userId { await store.refresh(userId: userId) }
            if let failure { offerRetry(change, after: failure, userId: userId) }
        }
        saves[id] = save
        Task { [weak self] in
            await save.value
            if self?.saves[id] == save { self?.saves[id] = nil }
        }
    }

    /// The sheet is closed by now, so Retry keeps the change instead of losing it.
    private func offerRetry(_ change: Change, after failure: Error, userId: UUID) {
        let id = change.original.id
        let reason = UserFacingError.message(for: failure) ?? UserFacingError.fallback
        ToastCenter.shared.showError("\(change.failureMessage) \(reason)", action: Toast.Action(title: String(localized: "Retry")) { [weak self] in
            guard let self, store?.currentUserId == userId, changes[id] == nil else { return }
            show(change)
            commit(id, userId: userId)
        })
    }
}
