import SwiftUI

private enum AddExpenseStep {
    case amount
    case details
}

struct AddExpenseView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let focusNote: Bool
    private let startsSeries: Bool
    /// When set, the form edits this expense instead of creating a new one.
    private let existingExpense: ExpenseRecord?
    /// Set when the form is a tab rather than a sheet: Cancel and Save call it with whether the expense was saved,
    /// instead of dismissing.
    private let onClose: ((_ saved: Bool) -> Void)?
    private var isTab: Bool { onClose != nil }

    @State private var step: AddExpenseStep = .amount
    @State private var form: ExpenseForm
    /// Set after a receipt scan or picking people, to bring what comes next into view once the details are showing.
    @State private var scrollTarget: String?
    private static let splitScrollId = "expense-split"
    @State private var editedItem: ItemEditorTarget?
    @State private var isScanning = false
    @State private var scanTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showsPaywall = false
    @State private var recurringCount: Int?
    /// Drives the amount's entrance each time the Add tab is shown. A sheet brings its own motion, so it starts shown.
    @State private var isShown: Bool
    @FocusState private var amountFocused: Bool

    private var isEditing: Bool { existingExpense != nil }
    private var isSplit: Bool { form.split.isSplit }

    /// `partner` starts a new expense already split with them.
    init(
        existingExpense: ExpenseRecord? = nil,
        partner: SplitPartnerOption? = nil,
        focusNote: Bool = false,
        repeating source: ExpenseRecord? = nil,
        onClose: ((_ saved: Bool) -> Void)? = nil
    ) {
        self.focusNote = focusNote
        self.startsSeries = source != nil
        self.existingExpense = existingExpense
        self.onClose = onClose
        _isShown = State(initialValue: onClose == nil)
        if let existingExpense {
            _form = State(initialValue: ExpenseForm(editing: existingExpense))
            // Editing is one form with the amount and category included, so there is no amount step.
            _step = State(initialValue: .details)
        } else if let source {
            var draft = ExpenseForm()
            draft.amountText = MoneyFormatter.editableAmount(from: source.money)
            draft.currencyCode = source.currency
            draft.category = source.spendCategory
            draft.title = source.title ?? ""
            draft.merchant = source.merchant ?? ""
            // Start with the next charge so saving never defaults to duplicating today's payment.
            let nextCharge = AppPreferences.calendar.date(byAdding: .month, value: 1, to: source.spentAt)
            draft.spentAt = max(draft.spentAt, nextCharge ?? draft.spentAt)
            draft.repeatSchedule.select(.monthly)
            _form = State(initialValue: draft)
            _step = State(initialValue: .details)
        } else {
            _form = State(initialValue: ExpenseForm(partner: partner))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .amount:
                    amountStep.transition(.opacity)
                case .details:
                    detailsStep.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: step)
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            // As a tab, the form takes the whole screen like a sheet would: the tab bar would otherwise sit under
            // the buttons and show through the keyboard. The close button leads back.
            .toolbar(isTab ? .hidden : .automatic, for: .tabBar)
            .task(id: step) {
                guard step == .amount else { return }
                await focusAmountField()
            }
            .errorToast($errorMessage)
        }
        .onAppear {
            guard isTab else { return }
            isShown = true
            if step == .amount { amountFocused = true }
        }
        .onDisappear {
            // A receipt still being read has no form left to fill.
            scanTask?.cancel()
            guard isTab else { return }
            isShown = false
            amountFocused = false
        }
        // The amount step's buttons sit right above the keyboard, where it would cover them.
        .hidesFloatingKeyboardButton(step == .amount)
        // Without the keypad the amount and the buttons would drop, and climb back for the next digit.
        .keepsKeyboardOnTap(step == .amount)
        .adaptiveSheetSizing(.form)
    }

    private var navigationTitle: String {
        if startsSeries { return String(localized: "New expense") }
        if isEditing { return String(localized: "Edit expense") }
        return step == .amount ? String(localized: "Add expense") : String(localized: "Details")
    }

    private var amountStep: some View {
        ExpenseAmountStep(
            form: $form, isShown: isShown, isScanning: isScanning, focus: $amountFocused,
            onAddNow: { Task { await save() } }, onNext: { step = .details }
        )
    }

    // MARK: - Details step

    private var detailsStep: some View {
        ScrollViewReader { proxy in
            detailsForm
                .task(id: scrollTarget) {
                    guard let scrollTarget else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(scrollTarget, anchor: .top) }
                    self.scrollTarget = nil
                }
        }
    }

    private var canStartRepeating: Bool {
        subscriptions.isPro || (recurringCount ?? 0) < FreePlan.recurringExpenses
    }

    private var detailsForm: some View {
        Form {
            Section {
                FieldTileStack(endsGroup: !canShowSplitRow) {
                    // Without a title the expense is named after its merchant, so the prompt shows that name.
                    FloatingLabelField(title: "Title", text: $form.title, prompt: ExpenseName.trimmed(form.merchant))
                        .textInputAutocapitalization(.sentences)

                    FloatingLabelField(title: "Merchant", text: $form.merchant)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()

                    // A scan skips the amount step, and a receipt from abroad says its total but not its currency.
                    if isEditing || startsSeries || form.hasScannedReceipt {
                        FieldTilePair {
                            AmountFieldTile(text: $form.amountText)
                            MenuFieldTile(title: "Currency", value: form.currencyCode) {
                                CurrencyOptions(currencyCode: $form.currencyCode)
                            }
                        }
                    }

                    if isEditing {
                        DateFieldTile(title: "Date", date: $form.spentAt)
                        ExpenseCategoryPicker(category: $form.category, style: .field)
                    } else {
                        if startsSeries {
                            ExpenseCategoryPicker(category: $form.category, style: .field)
                        }
                        FieldTilePair {
                            DateFieldTile(title: "Date", date: $form.spentAt)
                            RepeatFieldTile(schedule: $form.repeatSchedule, canStart: canStartRepeating) { showsPaywall = true }
                        }
                        if form.repeatSchedule.isRepeating {
                            VStack(spacing: FieldTileMetrics.spacing) {
                                RepeatOptionFields(schedule: $form.repeatSchedule, startDate: form.spentAt)
                            }
                        }
                    }

                    noteField
                }
            }

            if let userId = authSession.userId {
                if canShowSplitRow {
                    Section {
                        NavigationLink {
                            ExpensePeoplePage(
                                userId: userId,
                                partners: splitPartners,
                                keptPartnerIds: Set(existingExpense?.shares.map(\.userId) ?? []).subtracting([userId]),
                                selectedPartnerIds: $form.split.partnerIds,
                                onNext: { scrollTarget = Self.splitScrollId }
                            )
                            .disabled(isSaving)
                        } label: {
                            ListRow("People", symbol: splitRowSystemImage, value: splitSummaryText)
                        }
                        .formCardRow(hasMark: true)
                        .id(Self.splitScrollId)
                    } header: {
                        Text("split-noun", comment: "Section title for how an expense is divided; a noun, unlike the Split button")
                    } footer: {
                        if !isSplit, !form.showsSoloItems, !form.split.items.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Your items are kept. Add people to split them.")
                                if let scanNote = form.scanNote { Text(verbatim: scanNote) }
                            }
                        }
                    }

                    if isSplit {
                        Section { PaidByRow(draft: $form.split, myUserId: userId, partners: splitPartners) }
                    }
                }

                ExpenseItemsSection(
                    totalMinor: form.amountMinor,
                    currencyCode: form.currencyCode,
                    myUserId: userId,
                    participants: itemParticipants,
                    draft: $form.split,
                    editedItem: $editedItem,
                    onScanned: applyScan,
                    onScanFailure: { errorMessage = $0 },
                    scanId: form.scanId,
                    isScanning: $isScanning,
                    scanTask: $scanTask,
                    scanNote: form.scanNote,
                    showsItemsWithoutPeople: form.showsSoloItems
                )
            }

            if FeatureFlags.places {
                Section {
                    ExpenseLocationPicker(location: $form.location)
                        .formCardRow()
                } header: {
                    // Only the gap: the row says what it is.
                    Color.clear.frame(height: FieldTileMetrics.groupSpacing - FieldTileMetrics.spacing)
                        .listRowInsets(EdgeInsets())
                        .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: form.split.soloItemsNeedFixing(totalMinor: form.amountMinor), initial: true) { _, needsFixing in
            if needsFixing { form.showsSoloItems = true }
        }
        // The first tiles have no section header, so the form's own top margin would leave a gap.
        .contentMargins(.top, 8, for: .scrollContent)
        .listSectionSpacing(FieldTileMetrics.spacing)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .keepsFieldsClearOfKeyboardButton()
        .proPaywall(isPresented: $showsPaywall, source: "add_expense")
        .task {
            if !isEditing, let userId = authSession.userId { recurringCount = await expenseStore.activeRecurringCount(userId: userId) }
        }
        .itemEditor(
            $editedItem,
            draft: $form.split,
            totalMinor: form.amountMinor,
            currencyCode: form.currencyCode,
            participants: itemParticipants
        )
        .onAppear {
            // Never wipe partners while editing — Release has no partner picker, and clearing
            // would demote shared expenses to personal on Save.
            if !isEditing,
               isSplit,
               !SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured) {
                form.split.partnerIds = []
            }
        }
    }

    private var noteField: some View {
        FloatingLabelField(title: "Note", label: "Note (optional)", text: $form.note, axis: .vertical, focusesOnAppear: focusNote)
            .lineLimit(1...3)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        switch step {
        case .amount:
            ToolbarItem(placement: .cancellationAction) {
                cancelButton
                    .tint(HomeTheme.text)
            }

            if authSession.userId != nil {
                ToolbarItem(placement: .primaryAction) {
                    ReceiptScanMenu(scanId: form.scanId, onScanned: applyScan, onFailure: { errorMessage = $0 }, isReading: $isScanning, task: $scanTask) {
                        Label("Scan receipt", systemImage: "doc.text.viewfinder")
                    }
                    .tint(HomeTheme.text)
                    .accessibilityHint("Fills in the items from a photo of a receipt")
                }
            }

        case .details:
            ToolbarItem(placement: .topBarLeading) {
                if isEditing || startsSeries {
                    cancelButton
                        .tint(HomeTheme.text)
                        .disabled(isSaving)
                } else {
                    Button {
                        LoamFeedback.tap()
                        step = .amount
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .tint(HomeTheme.text)
                    .disabled(isSaving)
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    SavingActionLabel(title: "Save", isSaving: isSaving)
                }
                .fontWeight(.semibold)
                .disabled(isSaving || isScanning || ((isEditing || startsSeries) && form.amountMinor <= 0))
            }
        }
    }

    // MARK: - Helpers

    /// iOS 26 draws the system close button (a glass ×) for the close role; earlier systems keep the text.
    @ViewBuilder
    private var cancelButton: some View {
        if #available(iOS 26.0, *) {
            Button(role: .close) {
                LoamFeedback.tap()
                close(saved: false)
            }
        } else {
            Button("Cancel") {
                LoamFeedback.tap()
                close(saved: false)
            }
        }
    }

    private func close(saved: Bool) {
        if let onClose {
            onClose(saved)
        } else {
            dismiss()
        }
    }

    private var splitPartners: [SplitPartnerOption] {
        guard let userId = authSession.userId else { return [] }
        return SplitPartnerOption.selectable(for: userId, connections: connectionStore.connections, authSession: authSession)
    }

    private var itemParticipants: [ItemParticipant] {
        guard let userId = authSession.userId else { return [] }
        return ItemParticipant.list(form.split.participants(myUserId: userId), myUserId: userId, partners: splitPartners)
    }

    private var canShowSplitRow: Bool {
        authSession.userId != nil && (SupabaseConfig.isConfigured || !splitPartners.isEmpty)
    }

    private var splitSummaryText: String {
        // Counts everyone on the expense, including people who are no longer friends.
        let partnerIds = form.split.partnerIds
        guard !partnerIds.isEmpty else { return String(localized: "Not split") }
        if partnerIds.count == 1, let partnerId = partnerIds.first {
            return String(localized: "With \(SplitPartnerOption.displayName(for: partnerId))")
        }
        let count = partnerIds.count
        return String(localized: "\(count) people")
    }

    private var splitRowSystemImage: String {
        if let userId = authSession.userId, let paidByUserId = form.split.paidBy, paidByUserId != userId {
            return "arrow.trianglehead.pull"
        }
        return "arrow.trianglehead.branch"
    }

    /// Fills the form from a scanned receipt and opens the items, ready to be given out.
    private func applyScan(_ receipt: ParsedReceipt) {
        let omitted = form.fill(from: receipt)
        if omitted > 0 {
            errorMessage = String(localized: "An expense can have at most 100 items. Left out from the receipt: \(omitted)")
        }
        amountFocused = false
        step = .details
        scrollTarget = ExpenseItemsSection.scrollId
    }

    private func focusAmountField() async {
        // A sheet waits for its presentation to settle; a tab is already in place.
        if !isTab { try? await Task.sleep(for: .milliseconds(400)) }
        guard !Task.isCancelled else { return }
        amountFocused = true
    }
}

extension AddExpenseView {
    private func save() async {
        guard !isSaving, !isScanning else { return }
        guard let userId = authSession.userId else {
            errorMessage = ExpenseRepositoryError.notSignedIn.localizedDescription
            return
        }
        guard let money = form.money, money.amountMinor > 0 else {
            errorMessage = String(localized: "Enter a valid amount.")
            if !isEditing {
                step = .amount
                await focusAmountField()
            }
            return
        }

        isSaving = true
        defer { isSaving = false }

        if let validationError = form.split.validationError(totalMinor: money.amountMinor, myUserId: authSession.userId) {
            errorMessage = validationError
            return
        }

        let draft = form.draft(money: money, userId: userId)
        let toastsBeforeSave = ToastCenter.shared.showCount
        do {
            if let existingExpense {
                try await expenseStore.update(existingExpense.id, .details(draft), userId: userId, undoable: true)
                // Cross-month edits are revealed inside `ExpenseStore.update`; same-month edits stay put.
            } else {
                try await expenseStore.add(draft, userId: userId, recurring: form.recurringRule(money: money, userId: userId))
                // Kick the month change without holding Save on a second full refresh.
                let target = DatePeriod(from: form.spentAt)
                if expenseStore.isOpen(for: userId), expenseStore.applyPeriod(target) {
                    Task { await expenseStore.refreshUnlessSwitched(userId: userId) }
                }
            }
            LoamFeedback.success()
            let createdSplit = existingExpense == nil && isSplit
            if isTab { Keyboard.dismiss() }
            close(saved: true)
            confirmAdded(unlessToastSince: toastsBeforeSave)
            // A friend's answer is what notifications are for, so ask once the first split is out.
            if createdSplit, !authSession.isTryingDemo { await PushNotificationStore.shared.requestPermissionInContext(trigger: "shared_expense") }
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }

    /// A message from the save itself, such as being offline, says more than this one.
    private func confirmAdded(unlessToastSince before: Int) {
        guard !isEditing else { return }
        Task {
            // Shown while the keyboard and the form are still leaving, the toast starts mid-screen and drops into place.
            try? await Task.sleep(for: .milliseconds(500))
            guard ToastCenter.shared.showCount == before else { return }
            ToastCenter.shared.show(.success(String(localized: "Expense added")))
        }
    }
}

#Preview {
    AddExpenseView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
}
