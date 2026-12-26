import SwiftUI

struct ExpenseDetailPendingActions {
    let creatorName: String
    let onAccept: () -> Void
    let onAcceptWithTrust: () -> Void
    let onReject: () -> Void
    let onProposeEdit: () -> Void
}

struct ExpenseDetailSheet: View {
    /// The expense as it was when the sheet opened; `expense` follows later changes.
    private let initialExpense: ExpenseRecord
    var onEdit: (() -> Void)?
    var onSplit: (() -> Void)?
    var onDelete: (() -> Void)?
    var onProposeEdit: (() -> Void)?
    var onMarkRefunded: (() -> Void)?
    var pendingActions: ExpenseDetailPendingActions?

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var activityStore: ActivityStore
    /// Names everyone on the expense, so the sheet updates when they load.
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.dismiss) private var dismiss

    @State private var recurringRule: RecurringRuleRecord?
    @State private var history: [ActivityEvent] = []
    @State private var isReverting = false
    @State private var changesEvent: ActivityEvent?
    @State private var historyState: HistoryState = .loading
    @State private var respondingProposalId: UUID?
    @State private var confirmRefund = false
    /// The last version the store had, shown while an expense an edit moved out
    /// of the loaded month is loaded back.
    @State private var lastKnownExpense: ExpenseRecord?

    private enum HistoryState: Equatable {
        case loading, loaded, failed
    }

    init(
        expense: ExpenseRecord,
        onEdit: (() -> Void)? = nil,
        onSplit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onProposeEdit: (() -> Void)? = nil,
        onMarkRefunded: (() -> Void)? = nil,
        pendingActions: ExpenseDetailPendingActions? = nil
    ) {
        self.initialExpense = expense
        self.onEdit = onEdit
        self.onSplit = onSplit
        self.onDelete = onDelete
        self.onProposeEdit = onProposeEdit
        self.onMarkRefunded = onMarkRefunded
        self.pendingActions = pendingActions
    }

    /// Reflects accepted proposals, responses and edits while the sheet is open.
    private var expense: ExpenseRecord {
        expenseStore.knownExpense(id: initialExpense.id) ?? lastKnownExpense ?? initialExpense
    }

    private var myUserId: UUID? { authSession.userId }

    private var isOwner: Bool {
        myUserId == expense.createdBy
    }

    private var proposals: [ExpenseEditProposal] {
        guard let myUserId else { return [] }
        return expenseStore.visibleProposals(forExpense: expense.id, userId: myUserId)
    }

    /// Changes whenever something the history could show has changed.
    private var historyReloadKey: String {
        let responses = expense.shares
            .map { "\($0.userId.uuidString):\($0.status.rawValue):\($0.category?.rawValue ?? ""):\($0.customCategory?.id.uuidString ?? "")" }
            .sorted()
            .joined(separator: ",")
        let proposalIds = proposals.map(\.id.uuidString).joined(separator: ",")
        let refunded = expense.refundedAt?.timeIntervalSince1970 ?? 0
        return "\(expense.id)|\(expense.version ?? 0)|\(responses)|\(proposalIds)|\(refunded)"
    }

    private var myShare: Money {
        guard let myUserId else { return expense.money }
        return expense.share(for: myUserId)
    }

    /// The category this person sees: their own for their share, else the expense's.
    private var viewerCategory: SpendCategory { expense.spendCategory(for: myUserId) }

    /// Someone else's expense this person accepted: its category is theirs to change.
    private var canFileOwnCategory: Bool {
        guard let myUserId, !isOwner, pendingActions == nil else { return false }
        return expense.shareRecord(for: myUserId)?.status == .accepted
    }

    private var ownCategoryBinding: Binding<SpendCategory> {
        Binding(
            get: { viewerCategory },
            set: { category in
                guard let myUserId, category != viewerCategory else { return }
                Task { await expenseStore.fileOwnCategory(of: expense, as: category, userId: myUserId) }
            }
        )
    }

    /// Pro: the sender's own category, offered as one to add when this person has nothing by that name.
    private var addableSenderCategory: CustomCategory? {
        guard CategoryCustomizer.shared.isActive, let sender = expense.customCategory, sender.ownerId != myUserId,
              CustomCategoryStore.shared.categories.count < CustomCategoryStore.maxCount else { return nil }
        let name = ShareCategoryMemory.normalized(sender.name)
        let hasOne = CustomCategoryStore.shared.categories.contains { ShareCategoryMemory.normalized($0.name) == name }
        return hasOne ? nil : sender
    }

    private var canEdit: Bool {
        pendingActions == nil && onEdit != nil && !expense.isRefunded
    }

    private var canSplit: Bool {
        pendingActions == nil
            && onSplit != nil
            && !expense.isRefunded
            && SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured)
    }

    private var canProposeEdit: Bool {
        pendingActions == nil && onProposeEdit != nil && !expense.isRefunded
    }

    private var hasOwnerActions: Bool {
        canEdit || canSplit || onDelete != nil || canProposeEdit || onMarkRefunded != nil
    }

    /// Settlement flip lands on whoever paid the merchant, not necessarily the creator.
    private var refundConfirmMessage: String {
        if !expense.isShared {
            return String(localized: "The amount is struck through and left out of your spend total. History keeps a record of the refund.")
        }
        if myUserId == expense.paidBy {
            return String(localized: "The amount is struck through and dropped from balances. If someone already settled, you will owe them their share back.")
        }
        let payer = SplitPartnerOption.displayName(for: expense.paidBy)
        return String(localized: "The amount is struck through and dropped from balances. If someone already settled, \(payer) will owe them their share back.")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 0) {
                        CategoryIconTile(
                            systemImage: viewerCategory.systemImage,
                            color: viewerCategory.color,
                            size: 64
                        )

                        Text(MoneyFormatter.string(from: expense.isShared ? myShare : expense.money))
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .strikethrough(expense.isRefunded)
                            .foregroundStyle(expense.isRefunded ? HomeTheme.tertiary : HomeTheme.text)
                            .padding(.top, 16)

                        if expense.isRefunded {
                            Text("Refunded")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(HomeTheme.tertiary)
                                .padding(.top, 4)
                        } else if expense.isShared {
                            Text("Your share of \(MoneyFormatter.string(from: expense.money))")
                                .font(.subheadline)
                                .foregroundStyle(HomeTheme.secondary)
                                .padding(.top, 4)
                        }

                        Text(viewerCategory.displayName)
                            .font(.system(.headline, design: .rounded))
                            .foregroundStyle(HomeTheme.secondary)
                            .padding(.top, expense.isShared || expense.isRefunded ? 10 : 8)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                if !proposals.isEmpty {
                    statusSection
                }

                Section("Details") {
                    if expense.hasCustomTitle {
                        DetailValueRow(label: "Title") { alignment in
                            ExpenseTitleLabel(
                                title: expense.displayTitle,
                                showsAI: expense.titleCorrectedByAI == true,
                                alignment: alignment
                            )
                            .font(.system(.body, design: .rounded))
                        }
                    }

                    if let merchant = ExpenseName.trimmed(expense.merchant) {
                        DetailValueRow(label: "Merchant") { alignment in
                            ExpenseTitleLabel(
                                title: merchant,
                                showsAI: expense.merchantCorrectedByAI == true,
                                aiAccessibilityLabel: ExpenseTitleLabel.merchantAILabel,
                                alignment: alignment
                            )
                            .font(.system(.body, design: .rounded))
                        }
                    }

                    if canFileOwnCategory {
                        ExpenseCategoryPicker(
                            category: ownCategoryBinding,
                            addable: addableSenderCategory,
                            onAdd: { _ in
                                guard let myUserId else { return }
                                Task { await expenseStore.addSenderCategory(for: expense, userId: myUserId) }
                            }
                        )
                    } else {
                        LabeledContent("Category") {
                            HStack(spacing: 6) {
                                Image(systemName: viewerCategory.systemImage)
                                Text(viewerCategory.displayName)
                                    .font(.system(.body, design: .rounded))
                                if expense.categoryCorrectedByAI == true, isOwner {
                                    Image(systemName: "sparkles")
                                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                                        .foregroundStyle(HomeTheme.accent)
                                        .accessibilityLabel("Category chosen by Apple Intelligence")
                                }
                            }
                            .foregroundStyle(viewerCategory.color)
                        }
                    }

                    if FeatureFlags.places, let location = expense.location {
                        LabeledContent("Location") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(location.name)
                                    .font(.system(.body, design: .rounded))
                                if let subtitle = location.displaySubtitle {
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    LabeledContent("Date") {
                        Text(expense.spentAt.formatted(date: .complete, time: .omitted))
                    }

                    LabeledContent("Total") {
                        Text(MoneyFormatter.string(from: expense.money))
                            .monospacedDigit()
                            .strikethrough(expense.isRefunded)
                            .foregroundStyle(expense.isRefunded ? HomeTheme.tertiary : HomeTheme.text)
                    }

                    if expense.isShared {
                        LabeledContent("Paid by") {
                            Text(payerLabel)
                        }
                    }

                    if let note = expense.note, !note.isEmpty {
                        DetailValueRow(label: "Note") { _ in
                            Text(note)
                        }
                    }
                }
                .listRowBackground(HomeTheme.surface)

                if let recurringRule {
                    Section {
                        LabeledContent("Frequency") {
                            Text(recurringRule.scheduleDescription)
                        }

                        LabeledContent("Started") {
                            Text(recurringRule.startDate.formatted(date: .complete, time: .omitted))
                        }

                        LabeledContent("Ends") {
                            Text(recurringRule.endDateDisplay)
                        }

                        if recurringRule.isActive, !recurringRule.hasEnded {
                            LabeledContent("Next charge") {
                                Text(recurringRule.nextOccurrence.formatted(date: .complete, time: .omitted))
                            }
                        }

                        LabeledContent("Status") {
                            recurringStatusLabel(for: recurringRule)
                        }
                    } header: {
                        Text("Recurring")
                    } footer: {
                        if let failure = recurringRule.generationFailure, recurringRule.isActive, !recurringRule.hasEnded {
                            Text("The next charge couldn't be added: \(failure). It will be retried.")
                        }
                    }
                    .listRowBackground(HomeTheme.surface)
                } else if expense.isRecurring {
                    Section("Recurring") {
                        LabeledContent("Type") {
                            Label("Recurring", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                        }
                    }
                    .listRowBackground(HomeTheme.surface)
                }

                if !expense.items.isEmpty {
                    itemsSection
                }

                if expense.isShared {
                    Section("Split") {
                        ForEach(sortedShares) { share in
                            LabeledContent(shareLabel(for: share.userId)) {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(MoneyFormatter.string(from: shareMoney(for: share)))
                                        .monospacedDigit()
                                    // A refunded expense can't be answered anymore, so a pending share isn't waiting on anyone.
                                    if share.userId != expense.createdBy, !(expense.isRefunded && share.status == .pending) {
                                        responseLabel(for: share.status, compact: true)
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(HomeTheme.surface)
                }
                // A personal expense has history once Wallet AI corrected it or it was refunded,
                // so a failed load is shown when it has changed since it was saved.
                if expense.isShared || expense.isRefunded
                    || history.contains(where: {
                        $0.kind.isWalletCorrection
                            || $0.kind == .refunded
                            || $0.kind == .refundUndone
                    })
                    || (historyState == .failed && (expense.version ?? 1) > 1) {
                    historySection
                }
            }
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Expense")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasOwnerActions {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            if canEdit, let onEdit {
                                Button("Edit", systemImage: "pencil", action: onEdit)
                            }
                            if canSplit, let onSplit {
                                Button(
                                    expense.isShared ? "Edit split" : "Split expense",
                                    systemImage: expense.sharedSplitSystemImage(for: myUserId),
                                    action: onSplit
                                )
                            }
                            if canProposeEdit, let onProposeEdit {
                                Button("Suggest changes", systemImage: "square.and.pencil", action: onProposeEdit)
                            }
                            if onMarkRefunded != nil {
                                if expense.isRefunded {
                                    Button("Undo refund", systemImage: "arrow.uturn.forward") {
                                        onMarkRefunded?()
                                    }
                                } else {
                                    Button("Mark as refund", systemImage: "arrow.uturn.backward") {
                                        confirmRefund = true
                                    }
                                }
                            }
                            if onDelete != nil {
                                Button(role: .destructive) {
                                    onDelete?()
                                } label: {
                                    DestructiveMenuLabel(title: "Delete", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("Expense actions")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let pendingActions {
                    pendingActionsBar(pendingActions)
                }
            }
            .onChange(of: expenseStore.knownExpense(id: initialExpense.id), initial: true) { _, latest in
                if let latest {
                    lastKnownExpense = latest
                } else if lastKnownExpense != nil, let myUserId {
                    // An edit moved the expense out of the loaded month. Load it back so
                    // Edit and Split here keep starting from, and saving, the latest version.
                    Task { await expenseStore.fetchExpense(id: initialExpense.id, userId: myUserId) }
                }
            }
            .task(id: expense.recurringId) {
                guard expense.isRecurring else {
                    recurringRule = nil
                    return
                }
                recurringRule = await expenseStore.fetchRecurringRule(for: expense)
            }
            .task(id: initialExpense.id) {
                guard let myUserId else { return }
                await expenseStore.reloadForDetail(expenseId: initialExpense.id, userId: myUserId)
            }
            .task(id: expense.shares.map(\.userId)) {
                await connectionStore.loadMissingNames(for: expense.shares.map(\.userId))
            }
            .task(id: historyReloadKey) {
                await loadHistory()
            }
            .alert("Mark as refund?", isPresented: $confirmRefund) {
                Button("Mark as refund") {
                    onMarkRefunded?()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(refundConfirmMessage)
            }
        }
        .sheet(item: $changesEvent) { event in
            ExpenseChangesSheet(event: event, viewerId: myUserId)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Status

    private enum StatusRole {
        case proposed
        case awaitingDecision
        case share(ExpenseShareStatus)
    }

    private struct StatusRow: Identifiable {
        let id: UUID
        let role: StatusRole
    }

    /// Suggested changes still waiting for the owner, then who proposed them,
    /// who still has to decide, and anyone else whose share would change.
    @ViewBuilder
    private var statusSection: some View {
        Section {
            ForEach(proposals) { proposal in
                proposalCard(proposal)

                ForEach(statusRows(for: proposal)) { row in
                    HStack(spacing: 10) {
                        AvatarView(userId: row.id, size: 26, name: SplitPartnerOption.displayName(for: row.id))
                        Text(shareLabel(for: row.id))
                            .font(.system(.body, design: .rounded))
                        Spacer(minLength: 8)
                        statusRoleLabel(row.role)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("Status")
        } footer: {
            Text(statusFooter)
        }
        .listRowBackground(HomeTheme.surface)
    }

    /// The proposer, then the owner who has to decide, then anyone else
    /// (excluding both) whose current share amount this proposal would change.
    private func statusRows(for proposal: ExpenseEditProposal) -> [StatusRow] {
        var rows: [StatusRow] = [StatusRow(id: proposal.proposedBy, role: .proposed)]
        if proposal.proposedBy != expense.createdBy {
            rows.append(StatusRow(id: expense.createdBy, role: .awaitingDecision))
        }
        let exclude: Set<UUID> = [proposal.proposedBy, expense.createdBy]
        let currentAmounts = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.amountMinor) })
        let statusByUser = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.status) })
        for share in proposal.shares where !exclude.contains(share.userId) {
            guard currentAmounts[share.userId] != share.amountMinor else { continue }
            rows.append(StatusRow(id: share.userId, role: .share(statusByUser[share.userId] ?? .pending)))
        }
        return rows
    }

    @ViewBuilder
    private func statusRoleLabel(_ role: StatusRole) -> some View {
        switch role {
        case .proposed:
            responseLabel("Proposed changes", systemImage: "square.and.pencil", color: HomeTheme.accent)
        case .awaitingDecision:
            responseLabel("Awaiting response", systemImage: "clock.fill", color: .orange)
        case .share(let status):
            responseLabel(for: status)
        }
    }

    private func proposalCard(_ proposal: ExpenseEditProposal) -> some View {
        let proposerIsMe = proposal.proposedBy == myUserId
        let ownerName = SplitPartnerOption.displayName(for: expense.createdBy)
        let isResponding = respondingProposalId == proposal.id
        return EditProposalReviewCard(
            proposal: proposal,
            expense: expense,
            proposerName: proposerIsMe ? String(localized: "You") : SplitPartnerOption.displayName(for: proposal.proposedBy),
            nameFor: shareLabel(for:),
            awaitingReviewFrom: isOwner ? nil : ownerName,
            onAccept: isOwner && !isResponding ? { respond(to: proposal, accept: true) } : nil,
            onReject: isOwner && !isResponding ? { respond(to: proposal, accept: false) } : nil
        )
    }

    private func respond(to proposal: ExpenseEditProposal, accept: Bool) {
        guard let myUserId else { return }
        respondingProposalId = proposal.id
        Task {
            await expenseStore.respondToProposal(proposalId: proposal.id, userId: myUserId, accept: accept)
            respondingProposalId = nil
        }
    }

    /// The owner and the proposer are forced onto the new amounts once a
    /// proposal is applied, so only participants whose share would actually
    /// change need to answer again.
    private var affectedShares: [ExpenseShareRecord] {
        let owner = expense.createdBy
        let proposers = Set(proposals.map(\.proposedBy))
        let currentAmounts = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.amountMinor) })
        var affectedIds: Set<UUID> = []
        for proposal in proposals {
            for share in proposal.shares where share.userId != owner && !proposers.contains(share.userId) {
                if currentAmounts[share.userId] != share.amountMinor {
                    affectedIds.insert(share.userId)
                }
            }
        }
        return sortedShares.filter { affectedIds.contains($0.userId) }
    }

    private var statusFooter: String {
        let shares = affectedShares
        guard !shares.isEmpty else { return String(localized: "Everyone else's share stays the same.") }
        let accepted = shares.filter { $0.status == .accepted }.count
        let declined = shares.filter { $0.status == .rejected }.count
        let waiting = shares.count - accepted - declined
        var parts: [String] = []
        if accepted > 0 { parts.append(String(localized: "\(accepted) accepted")) }
        if declined > 0 { parts.append(String(localized: "\(declined) declined")) }
        if waiting > 0 { parts.append(String(localized: "\(waiting) awaiting a response")) }
        let affected = parts.joined(separator: ", ")
        return String(localized: "This change affects \(affected).")
    }

    @ViewBuilder
    private func responseLabel(for status: ExpenseShareStatus, compact: Bool = false) -> some View {
        switch status {
        case .accepted:
            responseLabel("Accepted", systemImage: "checkmark.circle.fill", color: .green, compact: compact)
        case .rejected:
            responseLabel("Declined", systemImage: "xmark.circle.fill", color: .red, compact: compact)
        case .pending:
            responseLabel("Awaiting", systemImage: "clock.fill", color: .orange, compact: compact)
        }
    }

    private func responseLabel(_ title: LocalizedStringKey, systemImage: String, color: Color, compact: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
        .foregroundStyle(color)
    }

    // MARK: - History

    @ViewBuilder
    private var historySection: some View {
        Section("History") {
            if !history.isEmpty {
                ForEach(Array(history.reversed())) { event in
                    historyRow(event)
                }
            } else if historyState == .loading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if historyState == .failed {
                Text("History isn't available right now.")
                    .foregroundStyle(.secondary)
            } else {
                Text("No history yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .listRowBackground(HomeTheme.surface)
    }

    private func historyRow(_ event: ActivityEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: event.symbolName)
                .font(.body)
                .foregroundStyle(event.kind.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.sentence(viewerId: myUserId ?? event.actorId))
                    .font(.system(.subheadline, design: .rounded))
                Text(event.occurredAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let summary = event.changeSummary {
                    Button {
                        changesEvent = event
                    } label: {
                        HStack(spacing: 4) {
                            Text("Changed: \(summary)")
                                .multilineTextAlignment(.leading)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .font(.system(.footnote, design: .rounded))
                    .buttonStyle(.borderless)
                    .padding(.top, 2)
                    .accessibilityHint("Shows what changed")
                }
                if let field = revertableField(for: event) {
                    Button("Revert", systemImage: "arrow.uturn.backward") {
                        Task { await revert(field) }
                    }
                    .font(.system(.footnote, design: .rounded).weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(isReverting)
                    .padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The AI change this entry records, while it is still what the expense shows. A manual edit
    /// clears it, and a newer AI change of the same field takes over the button.
    private func revertableField(for event: ActivityEvent) -> WalletCorrectionField? {
        guard expense.createdBy == myUserId, history.last(where: { $0.kind == event.kind })?.id == event.id else { return nil }
        switch event.kind {
        case .walletMerchantCorrected: return expense.merchantCorrectedByAI == true ? .merchant : nil
        case .walletCategoryCorrected: return expense.categoryCorrectedByAI == true ? .category : nil
        default: return nil
        }
    }

    private func revert(_ field: WalletCorrectionField) async {
        guard let myUserId, !isReverting else { return }
        isReverting = true
        defer { isReverting = false }
        if await expenseStore.revertWalletCorrection(id: expense.id, userId: myUserId, field: field) {
            LoamFeedback.success()
        }
        await loadHistory()
    }

    private func loadHistory() async {
        guard let myUserId else { return }
        if history.isEmpty { historyState = .loading }
        do {
            let events = try await activityStore.history(forExpense: expense.id, userId: myUserId)
            guard !Task.isCancelled else { return }
            history = events
            historyState = .loaded
        } catch {
            // A newer load replaces a cancelled one.
            guard !Task.isCancelled else { return }
            historyState = .failed
        }
    }

    @ViewBuilder
    private func recurringStatusLabel(for rule: RecurringRuleRecord) -> some View {
        let isActive = rule.isActive && !rule.hasEnded
        let isFailing = isActive && rule.generationFailure != nil
        HStack(spacing: 4) {
            Image(systemName: isFailing ? "exclamationmark.triangle.fill" : isActive ? "checkmark.circle.fill" : "xmark.circle.fill")
            Text(isFailing ? "Needs attention" : isActive ? "Active" : "Inactive")
        }
        .font(.body.weight(.medium))
        .foregroundStyle(isFailing ? Color.orange : isActive ? Color.green : Color.red)
    }

    private func pendingActionsBar(_ actions: ExpenseDetailPendingActions) -> some View {
        VStack(spacing: 0) {
            Divider()
            PendingExpenseActions(
                creatorName: actions.creatorName,
                menuOpensUpward: true,
                onAccept: actions.onAccept,
                onAcceptWithTrust: actions.onAcceptWithTrust,
                onReject: actions.onReject,
                onProposeEdit: actions.onProposeEdit
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Items

    /// What the expense was made of and who had each part. Whatever no item covers shows last, as Unlisted.
    private var itemsSection: some View {
        let seed = ItemSplitDraft(expense: expense, myUserId: expense.createdBy)
        return Section("Items") {
            ForEach(expense.items) { item in
                itemRow(name: item.name, amountMinor: item.amountMinor, assignees: item.assigneeIds)
            }
            if expense.unlistedMinor > 0 {
                itemRow(
                    name: String(localized: "Unlisted"),
                    amountMinor: expense.unlistedMinor,
                    assignees: seed.unlistedAssignees,
                    splitUnevenly: seed.unlistedCustomShares != nil || seed.unlistedPercentages != nil
                )
            }
        }
        .listRowBackground(HomeTheme.surface)
    }

    private func itemRow(name: String, amountMinor: Int, assignees: [UUID]?, splitUnevenly: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                Spacer()
                Text(MoneyFormatter.string(from: Money(amountMinor: amountMinor, currencyCode: expense.currency)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if expense.isShared {
                if splitUnevenly {
                    Text("Split unevenly")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if let assignees {
                    HStack(spacing: -6) {
                        ForEach(assignees, id: \.self) { userId in
                            AvatarView(userId: userId, size: 22, name: shareLabel(for: userId))
                                .overlay { Circle().strokeBorder(HomeTheme.surface, lineWidth: 2) }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(assignees.map(shareLabel(for:)).formatted(.list(type: .and)))
                } else {
                    Label("Everyone", systemImage: "person.2.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var payerLabel: String {
        guard let myUserId else {
            return SplitPartnerOption.displayName(for: expense.paidBy)
        }
        return expense.paidBy == myUserId
            ? String(localized: "You")
            : SplitPartnerOption.displayName(for: expense.paidBy)
    }

    private var sortedShares: [ExpenseShareRecord] {
        expense.shares.sorted { lhs, rhs in
            if let myUserId {
                if lhs.userId == myUserId { return true }
                if rhs.userId == myUserId { return false }
            }
            return shareLabel(for: lhs.userId).localizedCaseInsensitiveCompare(shareLabel(for: rhs.userId)) == .orderedAscending
        }
    }

    private func shareLabel(for userId: UUID) -> String {
        guard let myUserId else {
            return SplitPartnerOption.displayName(for: userId)
        }
        return userId == myUserId ? String(localized: "You") : SplitPartnerOption.displayName(for: userId)
    }

    private func shareMoney(for share: ExpenseShareRecord) -> Money {
        Money(amountMinor: share.amountMinor, currencyCode: expense.currency)
    }
}

#Preview("Personal") {
    let userId = UUID()
    ExpenseDetailSheet(expense: ExpenseRecord(
        amountMinor: 4200,
        category: .groceries,
        note: "Weekly shop",
        paidBy: userId,
        createdBy: userId,
        shares: [ExpenseShareRecord(userId: userId, amountMinor: 4200)]
    ))
    .environmentObject(AuthSession())
    .environmentObject(ExpenseStore())
    .environmentObject(ActivityStore())
    .environmentObject(ConnectionStore())
}

#Preview("Shared") {
    let myId = UUID()
    let partnerId = UUID()
    ExpenseDetailSheet(expense: ExpenseRecord(
        amountMinor: 8000,
        category: .dining,
        note: "Dinner out",
        paidBy: partnerId,
        createdBy: myId,
        shares: [
            ExpenseShareRecord(userId: myId, amountMinor: 4000),
            ExpenseShareRecord(userId: partnerId, amountMinor: 4000),
        ]
    ))
    .environmentObject(AuthSession())
    .environmentObject(ExpenseStore())
    .environmentObject(ActivityStore())
    .environmentObject(ConnectionStore())
}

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

    func body(content: Content) -> some View {
        content
            .sheet(item: $selectedExpense, onDismiss: { detailSheet = nil }) { expense in
                ExpenseDetailSheet(
                    expense: expense,
                    onEdit: isOwner(of: expense) && !expense.isRefunded ? { presentOverDetail(.edit(expense)) } : nil,
                    onSplit: isOwner(of: expense) && !expense.isRefunded ? { presentOverDetail(.split(expense)) } : nil,
                    onDelete: isOwner(of: expense) ? { deleteFromDetail(expense) } : nil,
                    onProposeEdit: canPropose(expense) && !expense.isRefunded ? { presentOverDetail(.proposeEdit(expense)) } : nil,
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
                Button("Delete this occurrence only") {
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
