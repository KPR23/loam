import SwiftUI

/// An action on an expense started outside its detail screen (swipe actions,
/// context menus). Handled by `expenseActionsHost`.
enum ExpenseActionRequest: Equatable {
    case edit(ExpenseRecord)
    case split(ExpenseRecord)
    case proposeEdit(ExpenseRecord)
    case delete(ExpenseRecord)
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
    /// True while an action sheet or the delete confirmation started from `request` is showing, so the
    /// screen behind knows something is still open after the request itself was consumed.
    @Binding var isPresentingAction: Bool

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore

    /// An action sheet started outside the detail screen (swipe actions,
    /// context menus).
    @State private var sheet: ExpenseActionSheet?
    /// An action sheet stacked over the detail screen, which stays underneath.
    @State private var detailSheet: ExpenseActionSheet?
    @State private var expensePendingDelete: ExpenseRecord?

    init(
        selectedExpense: Binding<ExpenseRecord?>,
        request: Binding<ExpenseActionRequest?>,
        isPresentingAction: Binding<Bool>
    ) {
        _selectedExpense = selectedExpense
        _request = request
        _isPresentingAction = isPresentingAction
    }

    func body(content: Content) -> some View { // swiftlint:disable:this function_body_length - Older than the limit.
        content
            .sheet(item: $selectedExpense, onDismiss: { detailSheet = nil }) { expense in
                ExpenseDetailSheet(
                    expense: expense,
                    onEdit: isOwner(of: expense) ? { presentOverDetail(.edit(expense)) } : nil,
                    onSplit: isOwner(of: expense) ? { presentOverDetail(.split(expense)) } : nil,
                    onDelete: isOwner(of: expense) ? { deleteFromDetail(expense) } : nil,
                    onProposeEdit: canPropose(expense) ? { presentOverDetail(.proposeEdit(expense)) } : nil,
                    onMarkRefunded: canMarkRefund(expense) ? { markRefundedFromDetail(expense) } : nil,
                    pendingActions: pendingActions(for: expense)
                )
                .sheet(item: $detailSheet) { ExpenseActionSheetContent(sheet: $0) }
            }
            .sheet(item: $sheet) { ExpenseActionSheetContent(sheet: $0) }
            .onChange(of: sheet != nil || expensePendingDelete != nil) { _, isOpen in
                isPresentingAction = isOpen
            }
            .onChange(of: request) { _, newValue in
                guard let newValue else { return }
                request = nil
                handle(newValue)
            }
            .alert(
                "Delete this expense?",
                isPresented: Binding(
                    get: { expensePendingDelete?.isRecurring == false },
                    set: { if !$0 { expensePendingDelete = nil } }
                )
            ) {
                if let expense = expensePendingDelete, expense.isShared, isOwner(of: expense) {
                    Button("Edit split") {
                        expensePendingDelete = nil
                        handle(.split(expense))
                    }
                    // Fills the button with the accent, so it doesn't look like Cancel. A tint on it is ignored.
                    .keyboardShortcut(.defaultAction)
                }
                Button("Delete", role: .destructive) {
                    guard let expense = expensePendingDelete, let userId = authSession.userId else { return }
                    Task { await expenseStore.deleteWithUndo(id: expense.id, userId: userId) }
                    expensePendingDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    expensePendingDelete = nil
                }
            } message: {
                if let expense = expensePendingDelete {
                    Text(deleteConfirmationMessage(for: expense))
                }
            }
            .alert(
                "Delete recurring expense?",
                isPresented: Binding(
                    get: { expensePendingDelete?.isRecurring == true },
                    set: { if !$0 { expensePendingDelete = nil } }
                )
            ) {
                Button("Delete this occurrence only", role: .destructive) {
                    deletePendingRecurringExpense(mode: .occurrenceOnly)
                }
                Button("Delete and stop repeating", role: .destructive) {
                    deletePendingRecurringExpense(mode: .stopRecurring)
                }
                Button("Cancel", role: .cancel) {
                    expensePendingDelete = nil
                }
            } message: {
                if let expense = expensePendingDelete {
                    Text(recurringDeleteConfirmationMessage(for: expense))
                }
            }
    }

    /// Stacks the action's sheet over the detail screen, so closing it, saved
    /// or not, lands back on the details.
    private func presentOverDetail(_ action: ExpenseActionRequest) {
        detailSheet = actionSheet(for: action)
    }

    /// Deleting closes the detail screen first; the confirmation then asks
    /// from the list.
    private func deleteFromDetail(_ expense: ExpenseRecord) {
        selectedExpense = nil
        // The details stay open across edits, so confirm against the latest version.
        handle(.delete(expenseStore.knownExpense(id: expense.id) ?? expense))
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
        case .delete: return nil
        }
    }

    private func handle(_ action: ExpenseActionRequest) {
        switch action {
        case .edit, .split, .proposeEdit:
            sheet = actionSheet(for: action)
        case let .delete(expense):
            // Defer until swipe actions and sheets finish dismissing so the row
            // stays put until confirmed.
            Task { @MainActor in
                expensePendingDelete = expense
            }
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

    private func deleteConfirmationMessage(for expense: ExpenseRecord) -> String {
        var message = "\(expense.displayTitle) · \(MoneyFormatter.string(from: expense.money))"
        if expense.isShared, let userId = authSession.userId {
            let partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: userId)
            let partnerNames = SplitPartnerOption.displayNames(for: partnerIds)
            message += "\n\n" + String(localized: "This will also remove the expense for \(partnerNames).")
        }
        return message
    }

    private func recurringDeleteConfirmationMessage(for expense: ExpenseRecord) -> String {
        var message = "\(expense.displayTitle) · \(MoneyFormatter.string(from: expense.money))"
        message += "\n\n" + String(localized: "Choose whether to remove only this month's charge or stop the recurring expense entirely.")
        if expense.isShared, let userId = authSession.userId {
            let partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: userId)
            let partnerNames = SplitPartnerOption.displayNames(for: partnerIds)
            message += "\n\n" + String(localized: "Either option removes this occurrence for \(partnerNames).")
        }
        return message
    }

    private func deletePendingRecurringExpense(mode: RecurringDeletionMode) {
        guard let expense = expensePendingDelete, let userId = authSession.userId else { return }
        Task {
            await expenseStore.deleteWithUndo(id: expense.id, userId: userId, recurringMode: mode)
        }
        expensePendingDelete = nil
    }
}
