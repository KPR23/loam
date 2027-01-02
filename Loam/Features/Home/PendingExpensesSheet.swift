import SwiftUI

private enum PendingBulkDeclineTarget: Identifiable, Equatable {
    case all
    /// `fromHeader` tells the sender's "For all" menu from the toolbar menu.
    case creator(id: UUID, name: String, fromHeader: Bool)

    var id: String {
        switch self {
        case .all:
            return "all"
        case .creator(let id, _, _):
            return id.uuidString
        }
    }

    var title: String {
        switch self {
        case .all: String(localized: "Decline all pending expenses?")
        case .creator(_, let name, _): String(localized: "Decline all from \(name)?")
        }
    }

    var message: String {
        switch self {
        case .all: String(localized: "This declines every expense waiting for your approval.")
        case .creator(_, let name, _): String(localized: "This declines every pending expense added by \(name).")
        }
    }
}

struct PendingExpensesSheet: View {
    let myUserId: UUID

    @EnvironmentObject private var expenseStore: ExpenseStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedExpense: ExpenseRecord?
    @State private var expensePendingProposeEdit: ExpenseRecord?
    /// A proposal stacked over the detail screen, which stays underneath.
    @State private var detailProposeEdit: ExpenseRecord?
    @State private var requestedDecline: PendingBulkDeclineTarget?
    @State private var bulkDeclineTarget: PendingBulkDeclineTarget?
    @State private var isProcessingBulk = false

    private var expenses: [ExpenseRecord] {
        expenseStore.pendingAcceptanceExpenses
    }

    private var creatorGroups: [(id: UUID, name: String, expenses: [ExpenseRecord])] {
        var order: [UUID] = []
        var grouped: [UUID: [ExpenseRecord]] = [:]
        for expense in expenses {
            if grouped[expense.createdBy] == nil {
                order.append(expense.createdBy)
                grouped[expense.createdBy] = []
            }
            grouped[expense.createdBy]?.append(expense)
        }
        return order.map { creatorId in
            (
                id: creatorId,
                name: SplitPartnerOption.displayName(for: creatorId),
                expenses: grouped[creatorId] ?? []
            )
        }
    }

    private var hasMultipleCreators: Bool {
        creatorGroups.count > 1
    }

    var body: some View {
        NavigationStack {
            List {
                if hasMultipleCreators {
                    ForEach(creatorGroups, id: \.id) { group in
                        Section {
                            ForEach(group.expenses) { expense in
                                row(for: expense, showsCreatorLabel: false)
                            }
                        } header: {
                            personSectionHeader(
                                creatorId: group.id,
                                creatorName: group.name,
                                count: group.expenses.count
                            )
                        }
                        .listCardRow()
                    }
                } else {
                    Section {
                        ForEach(expenses) { expense in
                            row(for: expense, showsCreatorLabel: true)
                        }
                    } header: {
                        summaryHeader
                    }
                    .listCardRow()
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Awaiting approval")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isProcessingBulk {
                        ProgressView()
                    } else {
                        bulkActionsMenu
                            .tint(HomeTheme.text)
                            .modifier(declineDialog { target in
                                if case .creator(_, _, true) = target { return false }
                                return true
                            })
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                }
            }
            .afterMenuDismissal($requestedDecline) { bulkDeclineTarget = $0 }
            .onChange(of: expenses.count) { _, count in
                if count == 0 {
                    dismiss()
                }
            }
        }
        .sheet(item: $selectedExpense, onDismiss: { detailProposeEdit = nil }) { expense in
            ExpenseDetailSheet(
                expense: expense,
                pendingActions: detailActions(for: expense)
            )
            .sheet(item: $detailProposeEdit) { expense in
                ProposeEditSheet(expense: expense, myUserId: myUserId)
            }
        }
        .sheet(item: $expensePendingProposeEdit) { expense in
            ProposeEditSheet(expense: expense, myUserId: myUserId)
        }
    }

    private func row(for expense: ExpenseRecord, showsCreatorLabel: Bool) -> some View {
        PendingExpenseListRow(
            expense: expense,
            myUserId: myUserId,
            showsCreatorLabel: showsCreatorLabel,
            onProposeEdit: { expensePendingProposeEdit = expense },
            onShowDetails: { selectedExpense = expense }
        )
    }

    private var summaryHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(expenses.count) pending")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HomeTheme.secondary)
                .textCase(nil)
            Spacer()
            Text(PendingAcceptanceFormatting.totalText(for: expenses, userId: myUserId))
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(HomeTheme.tertiary)
                .monospacedDigit()
                .textCase(nil)
        }
    }

    @ViewBuilder
    private var bulkActionsMenu: some View {
        Menu {
            if hasMultipleCreators {
                ForEach(creatorGroups, id: \.id) { group in
                    Section(group.name) {
                        creatorBulkMenuItems(
                            creatorId: group.id,
                            creatorName: group.name,
                            fromHeader: false
                        )
                    }
                }
                Divider()
                Button("Accept everything", systemImage: "checkmark") {
                    Task { await performBulkAccept(creatorId: nil, withTrust: false) }
                }
                Button(role: .destructive) {
                    requestedDecline = .all
                } label: {
                    DestructiveMenuLabel(title: "Decline everything", systemImage: "xmark")
                }
            } else if let onlyCreator = creatorGroups.first {
                creatorBulkMenuItems(
                    creatorId: onlyCreator.id,
                    creatorName: onlyCreator.name,
                    fromHeader: false
                )
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .disabled(isProcessingBulk || expenses.isEmpty)
        .accessibilityLabel("Bulk approval actions")
    }

    @ViewBuilder
    private func creatorBulkMenuItems(creatorId: UUID, creatorName: String, fromHeader: Bool) -> some View {
        Button("Accept all from \(creatorName)", systemImage: "checkmark") {
            Task { await performBulkAccept(creatorId: creatorId, withTrust: false) }
        }
        Button("Accept all & always trust \(creatorName)", systemImage: "hand.thumbsup") {
            Task { await performBulkAccept(creatorId: creatorId, withTrust: true) }
        }
        Button(role: .destructive) {
            requestedDecline = .creator(id: creatorId, name: creatorName, fromHeader: fromHeader)
        } label: {
            DestructiveMenuLabel(title: "Decline all from \(creatorName)", systemImage: "xmark")
        }
    }

    private func personSectionHeader(
        creatorId: UUID,
        creatorName: String,
        count: Int
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            (
                Text(creatorName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(HomeTheme.secondary)
                + Text(" · ")
                    .font(.subheadline)
                    .foregroundColor(HomeTheme.tertiary)
                + Text("\(count)")
                    .font(.subheadline)
                    .foregroundColor(HomeTheme.tertiary)
            )

            Spacer(minLength: 8)

            if count > 1 {
                Menu {
                    creatorBulkMenuItems(creatorId: creatorId, creatorName: creatorName, fromHeader: true)
                } label: {
                    Text("For all")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HomeTheme.text)
                }
                .disabled(isProcessingBulk)
                .accessibilityLabel("Actions for all expenses from \(creatorName)")
                .modifier(declineDialog { target in
                    if case .creator(let id, _, true) = target, id == creatorId { return true }
                    return false
                })
            }
        }
        .textCase(nil)
    }

    /// Attached to each menu that can decline in bulk, so the dialog points at the one that asked.
    private func declineDialog(for isMine: @escaping (PendingBulkDeclineTarget) -> Bool) -> BulkDeclineDialog {
        BulkDeclineDialog(target: $bulkDeclineTarget, isMine: isMine) { target in
            Task { await performBulkDecline(target) }
        }
    }

    private func respond(to expense: ExpenseRecord, action: ExpenseShareResponseAction) {
        Task {
            await expenseStore.respondToShare(
                expenseId: expense.id,
                userId: myUserId,
                action: action
            )
        }
    }

    private func detailActions(for expense: ExpenseRecord) -> ExpenseDetailPendingActions? {
        guard expense.isPendingAcceptance(for: myUserId) else { return nil }
        let creatorName = SplitPartnerOption.displayName(for: expense.createdBy)
        return ExpenseDetailPendingActions(
            creatorName: creatorName,
            onAccept: {
                selectedExpense = nil
                respond(to: expense, action: .accept)
            },
            onAcceptWithTrust: {
                selectedExpense = nil
                respond(to: expense, action: .acceptWithTrust)
            },
            onReject: {
                selectedExpense = nil
                respond(to: expense, action: .reject)
            },
            onProposeEdit: {
                detailProposeEdit = expense
            }
        )
    }

    private func performBulkAccept(creatorId: UUID?, withTrust: Bool) async {
        let ids = targetExpenseIds(creatorId: creatorId)
        guard !ids.isEmpty else { return }
        isProcessingBulk = true
        defer { isProcessingBulk = false }
        await expenseStore.respondToShares(
            expenseIds: ids,
            userId: myUserId,
            action: withTrust ? .acceptWithTrust : .accept
        )
    }

    private func performBulkDecline(_ target: PendingBulkDeclineTarget) async {
        let ids: [UUID]
        switch target {
        case .all:
            ids = expenses.map(\.id)
        case .creator(let id, _, _):
            ids = targetExpenseIds(creatorId: id)
        }
        guard !ids.isEmpty else { return }
        isProcessingBulk = true
        defer { isProcessingBulk = false }
        await expenseStore.respondToShares(
            expenseIds: ids,
            userId: myUserId,
            action: .reject
        )
    }

    private func targetExpenseIds(creatorId: UUID?) -> [UUID] {
        guard let creatorId else { return expenses.map(\.id) }
        return expenses.filter { $0.createdBy == creatorId }.map(\.id)
    }
}

private struct BulkDeclineDialog: ViewModifier {
    @Binding var target: PendingBulkDeclineTarget?
    let isMine: (PendingBulkDeclineTarget) -> Bool
    let decline: (PendingBulkDeclineTarget) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            target?.title ?? "",
            isPresented: Binding(
                get: { target.map(isMine) == true },
                set: { if !$0, target.map(isMine) == true { target = nil } }
            ),
            titleVisibility: .visible,
            presenting: target
        ) { target in
            Button("Decline all", role: .destructive) { decline(target) }
        } message: { target in
            Text(target.message)
        }
    }
}
