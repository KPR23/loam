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
    var onDelete: ((RecurringDeletionMode?) -> Void)?
    var onProposeEdit: (() -> Void)?
    var onMarkRefunded: (() -> Void)?
    var pendingActions: ExpenseDetailPendingActions?

    @EnvironmentObject var authSession: AuthSession
    @EnvironmentObject var expenseStore: ExpenseStore
    @EnvironmentObject var activityStore: ActivityStore
    /// Names everyone on the expense, so the sheet updates when they load.
    @EnvironmentObject private var connectionStore: ConnectionStore
    @ObservedObject private var offlineSync = OfflineSync.shared
    @ObservedObject private var connectivity = Connectivity.shared
    @ObservedObject private var exchangeRates = ExchangeRateStore.shared
    @AppStorage(AppPreferences.defaultCurrencyKey) var defaultCurrency = AppPreferences.fallbackCurrencyCode
    @Environment(\.dismiss) private var dismiss

    /// The height of what the sheet holds, bar included. Nil until it is laid out.
    @State private var fittedHeight: CGFloat?
    @State private var fittedSheet = FittedSheet()
    @State private var hasOpened = false
    /// Only how the sheet opens; `fittedSheet` sizes it from then on.
    @State private var openingDetent = PresentationDetent.height(ExpenseDetailSheet.openingHeight)
    /// How tall the last expense was, a close guess for the next one.
    private static var openingHeight: CGFloat = 480
    @State private var recurringRule: RecurringRuleRecord?
    @State var history: [ActivityEvent] = []
    @State var pendingHistory = ExpenseHistoryWrites()
    @State var isReverting = false
    @State var changesEvent: ActivityEvent?
    @State var historyState: HistoryState = .loading
    @State var respondingProposalId: UUID?
    @State var confirmRefund = false
    @State private var confirmDelete = false
    /// The last version the store had, shown while an expense an edit moved out
    /// of the loaded month is loaded back.
    @State private var lastKnownExpense: ExpenseRecord?

    enum HistoryState: Equatable {
        case loading, loaded, failed
    }

    init(
        expense: ExpenseRecord,
        onEdit: (() -> Void)? = nil,
        onSplit: (() -> Void)? = nil,
        onDelete: ((RecurringDeletionMode?) -> Void)? = nil,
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
    var expense: ExpenseRecord {
        expenseStore.knownExpense(id: initialExpense.id) ?? lastKnownExpense ?? initialExpense
    }

    var myUserId: UUID? { authSession.userId }

    var isOwner: Bool {
        myUserId == expense.createdBy
    }

    var proposals: [ExpenseEditProposal] {
        guard let myUserId else { return [] }
        return expenseStore.visibleProposals(forExpense: expense.id, userId: myUserId)
    }

    /// Observe the queue directly. A retry can finish without a month reload or a version change.
    private var historyRequest: HistoryRequest {
        let writes = myUserId.map { expenseStore.historyWrites(for: expense.id, userId: $0) } ?? ExpenseHistoryWrites()
        return HistoryRequest(
            userId: myUserId, expense: expense, proposalIds: proposals.map(\.id),
            revision: expenseStore.historyRevision, writes: writes, online: !offlineSync.isEnabled() || connectivity.isOnline
        )
    }

    var myShare: Money {
        guard let myUserId else { return expense.money }
        return expense.share(for: myUserId)
    }

    /// The amount from the top in the default currency, when it was paid in another one.
    var convertedAmount: Money? {
        guard !expense.isRefunded else { return nil }
        return exchangeRates.rates.converted(expense.isShared ? myShare : expense.money, to: defaultCurrency, on: expense.spentAt)
    }

    /// The rate `convertedAmount` uses, e.g. `1 USD = 3.6512 PLN`.
    var exchangeRate: String? {
        exchangeRates.rates.rate(from: expense.currency, to: defaultCurrency, on: expense.spentAt).map { rate in
            "1 \(expense.currency) = \(rate.formatted(.number.precision(.fractionLength(4)))) \(defaultCurrency)"
        }
    }

    /// The category this person sees: their own for their share, else the expense's.
    var viewerCategory: SpendCategory { expense.spendCategory(for: myUserId) }

    /// Someone else's expense this person accepted: its category is theirs to change.
    var canFileOwnCategory: Bool {
        guard let myUserId, !isOwner, pendingActions == nil else { return false }
        return expense.shareRecord(for: myUserId)?.status == .accepted
    }

    var ownCategoryBinding: Binding<SpendCategory> {
        Binding(
            get: { viewerCategory },
            set: { category in
                guard let myUserId, category != viewerCategory else { return }
                Task { await expenseStore.fileOwnCategory(of: expense, as: category, userId: myUserId) }
            }
        )
    }

    /// Pro: the sender's own category, offered as one to add when this person has nothing by that name.
    var addableSenderCategory: CustomCategory? {
        guard CategoryCustomizer.shared.isActive, let sender = expense.customCategory, sender.ownerId != myUserId,
              CustomCategoryStore.shared.categories.count < CustomCategoryStore.maxCount else { return nil }
        let name = ShareCategoryMemory.normalized(sender.name)
        let hasOne = CustomCategoryStore.shared.categories.contains { ShareCategoryMemory.normalized($0.name) == name }
        return hasOne ? nil : sender
    }

    var canEdit: Bool {
        pendingActions == nil && onEdit != nil && !expense.isRefunded
    }

    var canSplit: Bool {
        pendingActions == nil
            && onSplit != nil
            && !expense.isRefunded
            && SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured)
    }

    var canProposeEdit: Bool {
        pendingActions == nil && onProposeEdit != nil && !expense.isRefunded
    }

    var hasActions: Bool {
        canEdit || canSplit || canProposeEdit || onMarkRefunded != nil
    }

    /// Settlement flip lands on whoever paid the merchant, not necessarily the creator.
    var refundConfirmMessage: String {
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
        let request = historyRequest
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 24) {
                        header
                        actions
                    }
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                // The header already ends in its own space.
                .listSectionSpacing(24)

                if !proposals.isEmpty {
                    statusSection
                }

                facts

                if let recurringRule {
                    Section {
                        InfoRow("Frequency", value: recurringRule.scheduleDescription)
                        InfoRow("Started", value: recurringRule.startDate.formattedInAppTimeZone(.init(date: .complete, time: .omitted)))
                        InfoRow("Ends", value: recurringRule.endDateDisplay)

                        if recurringRule.isActive, !recurringRule.hasEnded {
                            InfoRow("Next charge", value: recurringRule.nextOccurrence.formattedInAppTimeZone(.init(date: .complete, time: .omitted)))
                        }

                        InfoRow(label: "Status") { _ in
                            recurringStatusLabel(for: recurringRule)
                        }
                    } header: {
                        Text("Recurring")
                    } footer: {
                        if let failure = recurringRule.generationFailure, recurringRule.isActive, !recurringRule.hasEnded {
                            Text("The next charge couldn't be added: \(failure). It will be retried.")
                        }
                    }
                    .listCardRow()
                } else if expense.isRecurring {
                    Section {
                        InfoRow(label: "Type") { _ in
                            Label("Recurring", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                                .labelStyle(.iconAndText)
                        }
                    }
                    .listCardRow()
                }

                if !expense.items.isEmpty {
                    itemsSection
                }

                if expense.isShared {
                    Section {
                        ForEach(sortedShares) { shareRow($0) }
                    } header: {
                        markSectionHeader("split-noun")
                    }
                    .listRowCard()
                }
                // A personal expense has history once Wallet AI corrected it or it was refunded,
                // so a failed load is shown when it has changed since it was saved.
                if expense.isShared || expense.isRefunded || !pendingHistory.previews.isEmpty
                    || history.contains(where: {
                        $0.kind.isWalletCorrection
                            || $0.kind == .refunded
                            || $0.kind == .refundUndone
                    })
                    || (historyState == .failed && (expense.version ?? 1) > 1) {
                    historySection
                }
            }
            .contentMargins(.top, 4, for: .scrollContent)
            .onContentHeight { height in
                fittedHeight = height
                if hasOpened { fit() }
            }
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDelete {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                DestructiveMenuLabel(title: "Delete", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .tint(HomeTheme.text)
                        .accessibilityLabel("Expense actions")
                        .expenseDeleteDialog(
                            isPresented: $confirmDelete,
                            expense: expense,
                            onEditSplit: onSplit,
                            onDelete: onDelete
                        )
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let pendingActions {
                    pendingActionsBar(pendingActions)
                        .keepsToastsAbove()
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
            // An expense opened from Activity or a notification can be from a month that isn't loaded.
            .task(id: DatePeriod(from: expense.spentAt)) {
                await ExchangeRateStore.shared.ensureRates(for: DatePeriod(from: expense.spentAt))
            }
            .task(id: request) {
                await loadHistory(request)
            }
        }
        .sheet(item: $changesEvent) { event in
            ExpenseChangesSheet(event: event, viewerId: myUserId)
        }
        .background { FittedSheet.Finder(sheet: fittedSheet) }
        .presentationDetents(fitsContent ? [openingDetent, .large] : [.large])
        .task {
            // Resizing the sheet while it slides in makes it pop up instead.
            try? await Task.sleep(for: .seconds(0.6))
            hasOpened = true
            fit()
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - Size

    /// The sheet is as tall as what it shows, up to the whole screen. Dragging it up still opens it whole.
    /// An expense waiting for an answer always takes the whole screen, with its buttons at the bottom.
    private var fitsContent: Bool {
        guard pendingActions == nil, #available(iOS 18, *) else { return false }
        return true
    }

    private func fit() {
        guard fitsContent, let fittedHeight else { return }
        Self.openingHeight = fittedHeight
        fittedSheet.fit(fittedHeight)
    }

    /// Rows with a mark start closer to the edge than rows of text, and the list moves their header along. This puts
    /// it back in line with the other sections' headers.
    func markSectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title).padding(.leading, FieldTileMetrics.horizontalPadding - HomeTheme.rowPadding)
    }

    @ViewBuilder
    private func recurringStatusLabel(for rule: RecurringRuleRecord) -> some View {
        let isActive = rule.isActive && !rule.hasEnded
        let isFailing = isActive && rule.generationFailure != nil
        HStack(spacing: 8) {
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

    var sortedShares: [ExpenseShareRecord] {
        expense.shares.sorted { lhs, rhs in
            if let myUserId {
                if lhs.userId == myUserId { return true }
                if rhs.userId == myUserId { return false }
            }
            return shareLabel(for: lhs.userId).localizedCaseInsensitiveCompare(shareLabel(for: rhs.userId)) == .orderedAscending
        }
    }

    func shareLabel(for userId: UUID) -> String {
        guard let myUserId else {
            return SplitPartnerOption.displayName(for: userId)
        }
        return userId == myUserId ? String(localized: "You") : SplitPartnerOption.displayName(for: userId)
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

private extension View {
    /// Reports how tall a list's content is together with the bar above it.
    @ViewBuilder
    func onContentHeight(_ action: @escaping (CGFloat) -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: CGFloat.self) { geometry in
                (geometry.contentSize.height + geometry.contentInsets.top).rounded()
            } action: { _, height in
                if height > 100 { action(height) }
            }
        } else {
            self
        }
    }
}
