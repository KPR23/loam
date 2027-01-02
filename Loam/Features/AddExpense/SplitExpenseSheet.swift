import SwiftUI

struct SplitExpenseSheet: View {
    let expense: ExpenseRecord
    let myUserId: UUID

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ItemSplitDraft
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var splitPartners: [SplitPartnerOption] {
        SplitPartnerOption.selectable(for: myUserId, connections: connectionStore.connections, authSession: authSession)
    }

    init(expense: ExpenseRecord, myUserId: UUID) {
        self.expense = expense
        self.myUserId = myUserId
        _draft = State(initialValue: ItemSplitDraft(expense: expense, myUserId: myUserId))
    }

    var body: some View {
        NavigationStack {
            ExpensePeoplePage(
                userId: myUserId,
                partners: splitPartners,
                keptPartnerIds: Set(expense.shares.map(\.userId)).subtracting([myUserId]),
                requiresPartner: true,
                totalMinor: expense.amountMinor,
                currencyCode: expense.currency,
                draft: $draft
            )
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle(expense.isShared ? "Edit split" : "Split expense")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { LoamFeedback.tap(); dismiss() }
                        .tint(HomeTheme.text)
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        SavingActionLabel(title: "Save", isSaving: isSaving)
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || validationError != nil)
                }
            }
            .errorToast($errorMessage)
        }
        .adaptiveSheetSizing(.form)
    }

    private func save() async {
        guard !isSaving else { return }
        if let validationError {
            errorMessage = validationError
            return
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let split = draft.expenseSplit(totalMinor: expense.amountMinor, myUserId: myUserId)
            try await expenseStore.update(expense.id, .split(split, items: draft.savedItems(myUserId: myUserId)), userId: myUserId, undoable: true)
            LoamFeedback.success()
            dismiss()
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }

    private var validationError: String? {
        draft.validationError(totalMinor: expense.amountMinor, requiresPartner: true, myUserId: myUserId)
    }
}

#Preview {
    let userId = UUID()
    SplitExpenseSheet(
        expense: ExpenseRecord(
            amountMinor: 4200,
            category: .groceries,
            note: "Weekly shop",
            paidBy: userId,
            createdBy: userId,
            shares: [ExpenseShareRecord(userId: userId, amountMinor: 4200)]
        ),
        myUserId: userId
    )
    .environmentObject(AuthSession())
    .environmentObject(ExpenseStore())
}
