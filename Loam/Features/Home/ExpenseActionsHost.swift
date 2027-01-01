import SwiftUI

/// An action on an expense started outside its detail screen (swipe actions,
/// context menus). Handled by `expenseActionsHost`.
enum ExpenseActionRequest: Equatable {
    case edit(ExpenseRecord)
    case split(ExpenseRecord)
    case proposeEdit(ExpenseRecord)
}

private enum ExpenseActionSheet: Identifiable {
    case edit(ExpenseRecord)
    case split(ExpenseRecord, myUserId: UUID)
    case proposeEdit(ExpenseRecord, myUserId: UUID)

    var id: String {
        switch self {
        case let .edit(expense): "edit-\(expense.id)"
        case let .split(expense, _): "split-\(expense.id)"
        case let .proposeEdit(expense, _): "propose-\(expense.id)"
        }
    }
}

/// The form for an `ExpenseActionSheet`. Closing it, saved or not, returns to
/// whatever presented it, so one opened over the detail screen goes back to
/// that screen, which shows the saved changes.
private struct ExpenseActionSheetContent: View {
    let sheet: ExpenseActionSheet

    var body: some View {
        switch sheet {
        case let .edit(expense):
            AddExpenseView(existingExpense: expense)
        case let .split(expense, myUserId):
            SplitExpenseSheet(expense: expense, myUserId: myUserId)
        case let .proposeEdit(expense, myUserId):
            ProposeEditSheet(expense: expense, myUserId: myUserId)
        }
    }
}

extension View {
    /// Presents the expense detail screen for `selectedExpense` with every
    /// action the signed-in person can take on it, and handles `request`s
    /// started elsewhere on the screen. Home and Activity share this so an
    /// expense offers the same actions wherever it is opened.
    func expenseActionsHost(
        selectedExpense: Binding<ExpenseRecord?>,
        request: Binding<ExpenseActionRequest?> = .constant(nil),
        isPresentingAction: Binding<Bool> = .constant(false)
    ) -> some View {
        modifier(ExpenseActionsHost(selectedExpense: selectedExpense, request: request, isPresentingAction: isPresentingAction))
    }
}

private struct ExpenseActionsHost: ViewModifier {
    @Binding var selectedExpense: ExpenseRecord?
    @Binding var request: ExpenseActionRequest?
    /// True while an action sheet started from `request` is showing, so the screen behind knows something
    /// is still open after the request itself was consumed.
    @Binding var isPresentingAction: Bool

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore

    /// An action sheet started outside the detail screen (swipe actions,
    /// context menus).
    @State private var sheet: ExpenseActionSheet?
    /// An action sheet stacked over the detail screen, which stays underneath.
    @State private var detailSheet: ExpenseActionSheet?

    init(
        selectedExpense: Binding<ExpenseRecord?>,
        request: Binding<ExpenseActionRequest?>,
        isPresentingAction: Binding<Bool>
    ) {
        _selectedExpense = selectedExpense
        _request = request
        _isPresentingAction = isPresentingAction
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $selectedExpense, onDismiss: { detailSheet = nil }) { expense in
                ExpenseDetailSheet(
                    expense: expense,
                    onEdit: isOwner(of: expense) ? { presentOverDetail(.edit(expense)) } : nil,
                    onSplit: isOwner(of: expense) ? { presentOverDetail(.split(expense)) } : nil,
                    onDelete: isOwner(of: expense) && !authSession.isTryingDemo ? { delete(expense, mode: $0) } : nil,
                    onProposeEdit: canPropose(expense) ? { presentOverDetail(.proposeEdit(expense)) } : nil,
                    onMarkRefunded: canMarkRefund(expense) ? { markRefundedFromDetail(expense) } : nil,
                    pendingActions: pendingActions(for: expense)
                )
                .sheet(item: $detailSheet) { ExpenseActionSheetContent(sheet: $0) }
            }
            .sheet(item: $sheet) { ExpenseActionSheetContent(sheet: $0) }
            .onChange(of: sheet != nil) { _, isOpen in
                isPresentingAction = isOpen
            }
            .onChange(of: request) { _, newValue in
                guard let newValue else { return }
                request = nil
                sheet = actionSheet(for: newValue)
            }
    }

    /// Stacks the action's sheet over the detail screen, so closing it, saved
    /// or not, lands back on the details.
    private func presentOverDetail(_ action: ExpenseActionRequest) {
        detailSheet = actionSheet(for: action)
    }

    private func delete(_ expense: ExpenseRecord, mode: RecurringDeletionMode?) {
        guard let userId = authSession.userId else { return }
        selectedExpense = nil
        Task { await expenseStore.deleteWithUndo(id: expense.id, userId: userId, recurringMode: mode) }
    }

    private func markRefundedFromDetail(_ expense: ExpenseRecord) {
        guard let userId = authSession.userId else { return }
        let latest = expenseStore.knownExpense(id: expense.id) ?? expense
        Task {
            await expenseStore.markRefunded(id: latest.id, refunded: !latest.isRefunded, userId: userId)
        }
    }

    private func actionSheet(for action: ExpenseActionRequest) -> ExpenseActionSheet? {
        guard let userId = authSession.userId else { return nil }
        // Forms start from the latest loaded version so saving doesn't conflict.
        let latest: (ExpenseRecord) -> ExpenseRecord = { expenseStore.knownExpense(id: $0.id) ?? $0 }
        switch action {
        case let .edit(expense): return .edit(latest(expense))
        case let .split(expense): return .split(latest(expense), myUserId: userId)
        case let .proposeEdit(expense): return .proposeEdit(latest(expense), myUserId: userId)
        }
    }

    private func isOwner(of expense: ExpenseRecord) -> Bool {
        guard let userId = authSession.userId else { return false }
        return expense.createdBy == userId
    }

    private func canMarkRefund(_ expense: ExpenseRecord) -> Bool {
        guard let userId = authSession.userId else { return false }
        return expense.canMarkRefund(by: userId)
    }

    /// Participants who already answered can still suggest changes; pending
    /// participants get the same option from the pending actions bar.
    private func canPropose(_ expense: ExpenseRecord) -> Bool {
        guard let userId = authSession.userId,
              expense.createdBy != userId,
              expense.shareRecord(for: userId) != nil else { return false }
        return !expense.isPendingAcceptance(for: userId)
    }

    private func pendingActions(for expense: ExpenseRecord) -> ExpenseDetailPendingActions? {
        guard let userId = authSession.userId, expense.isPendingAcceptance(for: userId) else {
            return nil
        }
        return ExpenseDetailPendingActions(
            creatorName: SplitPartnerOption.displayName(for: expense.createdBy),
            onAccept: {
                selectedExpense = nil
                Task { await expenseStore.respondToShare(expenseId: expense.id, userId: userId, action: .accept) }
            },
            onAcceptWithTrust: {
                selectedExpense = nil
                Task { await expenseStore.respondToShare(expenseId: expense.id, userId: userId, action: .acceptWithTrust) }
            },
            onReject: {
                selectedExpense = nil
                Task { await expenseStore.respondToShare(expenseId: expense.id, userId: userId, action: .reject) }
            },
            onProposeEdit: {
                presentOverDetail(.proposeEdit(expense))
            }
        )
    }
}

extension View {
    /// The confirmation before deleting `expense`. Attach it to the row or button that asked, so on
    /// iOS 26 it points there. `onEditSplit` is offered on a shared expense that doesn't recur.
    func expenseDeleteDialog(
        isPresented: Binding<Bool>,
        expense: ExpenseRecord,
        onEditSplit: (() -> Void)?,
        onDelete: @escaping (RecurringDeletionMode?) -> Void
    ) -> some View {
        modifier(ExpenseDeleteDialog(isPresented: isPresented, expense: expense, onEditSplit: onEditSplit, onDelete: onDelete))
    }
}

private struct ExpenseDeleteDialog: ViewModifier {
    @Binding var isPresented: Bool
    let expense: ExpenseRecord
    let onEditSplit: (() -> Void)?
    let onDelete: (RecurringDeletionMode?) -> Void

    @EnvironmentObject private var authSession: AuthSession

    func body(content: Content) -> some View {
        content.confirmationDialog(
            expense.isRecurring ? "Delete recurring expense?" : "Delete this expense?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            if expense.isRecurring {
                Button("Delete this occurrence only", role: .destructive) { onDelete(.occurrenceOnly) }
                Button("Delete and stop repeating", role: .destructive) { onDelete(.stopRecurring) }
            } else {
                if expense.isShared, let onEditSplit {
                    // No `.defaultAction` in a dialog: iOS 26 fills the button with the accent
                    // and keeps the label in the accent too, so it can't be read.
                    Button("Edit split", action: onEditSplit)
                }
                Button("Delete", role: .destructive) { onDelete(nil) }
            }
        } message: {
            // A dialog shows only `Text` here; a custom view would be dropped.
            Text(message)
        }
    }

    private var message: String {
        var message = "\(expense.displayTitle) · \(MoneyFormatter.string(from: expense.money))"
        if expense.isRecurring {
            message += "\n\n" + String(localized: "Choose whether to remove only this month's charge or stop the recurring expense entirely.")
        }
        if expense.isShared, let userId = authSession.userId {
            let partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: userId)
            let partnerNames = SplitPartnerOption.displayNames(for: partnerIds)
            message += "\n\n" + (expense.isRecurring
                ? String(localized: "Either option removes this occurrence for \(partnerNames).")
                : String(localized: "This will also remove the expense for \(partnerNames)."))
        }
        return message
    }
}
