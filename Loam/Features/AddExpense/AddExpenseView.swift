import SwiftUI

private enum AddExpenseStep {
    case amount
    case details
}

/// Arrangements of the first step to choose from. Only the picked one stays; the rest goes before merging.
/// All but the current one draw their own keypad and have a single main button.
private enum AmountStepLayout: String, CaseIterable {
    case current
    /// Only the amount, with the category under it.
    case g
    /// The amount over a list of what else is worth filling in.
    case h
    /// The app's field tiles, with the category and the amount sharing the first.
    case i
}

struct AddExpenseView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// When set, the form edits this expense instead of creating a new one.
    private let existingExpense: ExpenseRecord?
    /// Set when the form is a tab rather than a sheet: Cancel and Save call it with whether the expense was saved,
    /// instead of dismissing.
    private let onClose: ((_ saved: Bool) -> Void)?
    private var isTab: Bool { onClose != nil }

    @State private var step: AddExpenseStep = .amount
    @State private var amountText = ""
    /// Nil until picked, so a new expense follows the default currency and an edit keeps its own.
    @State private var pickedCurrency: String?
    @State private var category: SpendCategory = .builtIn(.groceries)
    @State private var title = ""
    @State private var merchant = ""
    @State private var note = ""
    @State private var location: ExpenseLocation?
    @State private var spentAt = Date()
    @State private var repeatSchedule = RepeatSchedule()
    /// Who is in the expense, who paid, its items and who has what.
    @State private var split = ItemSplitDraft()
    /// Items are part of a split, so an expense that is only mine lists them only when it was saved with some,
    /// or when they have to be fixed before saving. Once listed they stay, so fixing one doesn't hide them.
    @State private var showsSoloItems = false
    /// Set after a receipt scan or picking people, to bring what comes next into view once the details are showing.
    @State private var scrollTarget: String?
    private static let splitScrollId = "expense-split"
    @State private var hasScannedReceipt = false
    @State private var isScanning = false
    @State private var scanTask: Task<Void, Never>?
    /// The date the form opened with: a scan may replace it only while it is still this one.
    @State private var openedDate = Date()
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var scanNote: String?
    @State private var showsPaywall = false
    /// The people page's own paywall, which presents from that page rather than the form under it.
    @State private var showsSplitPaywall = false
    @State private var showsAddFriend = false
    /// Drives the amount's entrance each time the Add tab is shown. A sheet brings its own motion, so it starts shown.
    @State private var isShown: Bool
    /// A tab has no dismiss animation of its own, so a saved expense gets a short checkmark before the tab closes.
    @State private var showsSavedConfirmation = false
    @FocusState private var amountFocused: Bool
    @FocusState private var titleFocused: Bool
    @AppStorage("addExpenseLayout") private var layout: AmountStepLayout = .current

    private var isEditing: Bool { existingExpense != nil }
    private var isSplit: Bool { split.isSplit }
    private var usesKeypad: Bool { layout != .current }
    /// The room the first step has without a keyboard.
    @State private var fullStepSize = CGSize.zero
    private var currencyCode: String { pickedCurrency ?? existingExpense?.currency ?? AppPreferences.defaultCurrencyCode }
    private var currencySelection: Binding<String> {
        Binding(
            get: { currencyCode },
            set: { pickedCurrency = $0 }
        )
    }

    /// `partner` starts a new expense already split with them.
    init(
        existingExpense: ExpenseRecord? = nil,
        partner: SplitPartnerOption? = nil,
        onClose: ((_ saved: Bool) -> Void)? = nil
    ) {
        self.existingExpense = existingExpense
        self.onClose = onClose
        _isShown = State(initialValue: onClose == nil)
        let now = Date()
        _spentAt = State(initialValue: now)
        _openedDate = State(initialValue: now)
        guard let expense = existingExpense else {
            // New expenses start on a category the member can see; only edits keep a removed one.
            let options = CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
            if !options.contains(.builtIn(.groceries)), let first = options.first {
                _category = State(initialValue: first)
            }
            if let partner {
                var draft = ItemSplitDraft()
                draft.partnerIds = [partner.userId]
                _split = State(initialValue: draft)
            }
            return
        }

        // Editing is one form with the amount and category included, so there is no amount step.
        _step = State(initialValue: .details)

        _amountText = State(
            initialValue: MoneyFormatter.editableAmount(from: expense.money)
        )
        _category = State(initialValue: expense.spendCategory)
        _title = State(initialValue: expense.title ?? "")
        _merchant = State(initialValue: expense.merchant ?? "")
        _note = State(initialValue: expense.note ?? "")
        _location = State(initialValue: expense.location)
        _spentAt = State(initialValue: expense.spentAt)
        _split = State(initialValue: ItemSplitDraft(expense: expense, myUserId: expense.createdBy))
        _showsSoloItems = State(initialValue: !expense.items.isEmpty)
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
            if step == .amount, !usesKeypad { amountFocused = true }
        }
        .onDisappear {
            // A receipt still being read has no form left to fill.
            scanTask?.cancel()
            guard isTab else { return }
            isShown = false
            amountFocused = false
        }
        .overlay { savedConfirmation }
        // The amount step's buttons sit right above the keyboard, where it would cover them.
        .hidesFloatingKeyboardButton(step == .amount)
        // Without the keypad the amount and the buttons would drop, and climb back for the next digit.
        .keepsKeyboardOnTap(step == .amount && !usesKeypad)
        .adaptiveSheetSizing(.form)
    }

    private var navigationTitle: String {
        switch step {
        case .amount:
            return isEditing ? String(localized: "Edit expense") : String(localized: "Add expense")
        case .details:
            return isEditing ? String(localized: "Edit expense") : String(localized: "Details")
        }
    }

    // MARK: - Amount step

    private var amountStep: some View {
        VStack(spacing: 0) {
            layoutPicker
                .padding(.horizontal, 16)
                .padding(.top, 8)

            VStack(spacing: 0) {
                switch layout {
                case .current: currentLayout
                case .g: amountLayout
                case .h: listLayout
                case .i: tilesLayout
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        // On wide windows the amount and its buttons stay together in a centred column.
        .adaptiveColumn(maxWidth: AdaptiveLayout.formColumnWidth)
        // The keyboard for the title covers the keypad instead of squeezing everything into what is left.
        .frame(height: usesKeypad && fullStepSize.height > 0 ? fullStepSize.height : nil)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width != fullStepSize.width || size.height > fullStepSize.height { fullStepSize = size }
        }
        .background(HomeTheme.background.ignoresSafeArea())
    }

    /// Lets the arrangements be compared on a phone.
    @ViewBuilder
    private var layoutPicker: some View {
        if !LaunchEnvironment.isUITesting, !isEditing {
            Picker(selection: $layout) {
                ForEach(AmountStepLayout.allCases, id: \.self) { option in
                    Text(verbatim: option == .current ? "0" : option.rawValue.uppercased()).tag(option)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .onChange(of: layout) { _, _ in amountFocused = !usesKeypad }
        }
    }

    @ViewBuilder
    private var currentLayout: some View {
        Spacer(minLength: 0)
        amountDisplay
        Spacer(minLength: 0)
        VStack(spacing: 10) {
            ExpenseCategoryPicker(category: $category, style: .chip)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if !isEditing {
                    Button {
                        amountFocused = false
                        Task { await save() }
                    } label: {
                        Label("Add now", systemImage: "checkmark")
                    }
                    .buttonStyle(.loamSecondary)
                    .accessibilityHint("Saves this expense without opening details")
                }

                Button {
                    LoamFeedback.tap()
                    step = .details
                    amountFocused = false
                } label: {
                    Label("Next", systemImage: "arrow.right")
                }
                .buttonStyle(.loamPrimary)
                .accessibilityLabel("Add details")
            }
            .disabled(!canContinue || isScanning)
        }
    }

    @ViewBuilder
    private var amountLayout: some View {
        Spacer(minLength: 0)
        amountDisplay
        HStack(spacing: 8) {
            ExpenseCategoryPicker(category: $category, style: .pill)
            Button { openDetails() } label: {
                Text("Details")
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .foregroundStyle(HomeTheme.text)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(HomeTheme.surface, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add details")
        }
        .padding(.top, 12)
        Spacer(minLength: 0)
        AmountKeypad(text: $amountText)
        addButton
            .padding(.top, 12)
    }

    @ViewBuilder
    private var listLayout: some View {
        Spacer(minLength: 0)
        amountDisplay
        Spacer(minLength: 0)
        VStack(spacing: 0) {
            listLayoutRow {
                ListRowLayout {
                    ListMark(.icon("pencil"))
                } content: {
                    titleTextField
                } trailing: {
                    EmptyView()
                }
                .onTapGesture { titleFocused = true }
            }
            listLayoutRow { ExpenseCategoryPicker(category: $category, style: .row) }
            if canShowSplitRow, let userId = authSession.userId {
                listLayoutRow {
                    NavigationLink { peoplePage(userId: userId) } label: {
                        ListRow("People", symbol: splitRowSystemImage, value: splitSummaryText) { rowChevron }
                    }
                    .buttonStyle(.plain)
                }
            }
            listLayoutRow(isLast: true) {
                Button { openDetails() } label: {
                    ListRow("Details", symbol: "ellipsis") { rowChevron }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add details")
            }
        }
        .background(HomeTheme.surface, in: HomeTheme.cardShape)
        AmountKeypad(text: $amountText)
            .padding(.top, 8)
        addButton
            .padding(.top, 8)
    }

    private func listLayoutRow<Row: View>(isLast: Bool = false, @ViewBuilder row: () -> Row) -> some View {
        row()
            .padding(.horizontal, HomeTheme.rowPadding)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if !isLast {
                    Divider()
                        .padding(.leading, HomeTheme.rowPadding + ListMark.size + ListMark.spacing)
                        .padding(.trailing, FieldTileMetrics.horizontalPadding)
                }
            }
    }

    private var rowChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var tilesLayout: some View {
        VStack(spacing: FieldTileMetrics.spacing) {
            HStack(spacing: 12) {
                ExpenseCategoryPicker(category: $category, style: .inline)
                AmountEntryField(
                    text: $amountText, currencyCode: currencyCode, currencySelection: currencySelection,
                    focus: $amountFocused, usesKeypad: true, isCompact: true
                )
            }
            .padding(.leading, HomeTheme.rowPadding)
            .padding(.trailing, FieldTileMetrics.horizontalPadding)
            .frame(minHeight: 88)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)

            FloatingLabelField(title: "Title", text: $title, prompt: ExpenseName.trimmed(merchant))
                .textInputAutocapitalization(.sentences)
                .submitLabel(.done)

            FieldTilePair {
                DateFieldTile(title: "Date", date: $spentAt)
                if canShowSplitRow, let userId = authSession.userId {
                    NavigationLink { peoplePage(userId: userId) } label: {
                        FieldTileLabel(title: "People") { Text(splitSummaryText).minimumScaleFactor(0.75) }
                            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                            .fieldTileSurface()
                    }
                    .buttonStyle(LoamPressStyle())
                }
            }
        }
        .padding(.top, 12)
        Spacer(minLength: 12)
        AmountKeypad(text: $amountText)
        HStack(spacing: 10) {
            Button { openDetails() } label: { Text("Details") }
                .buttonStyle(LoamCapsuleButtonStyle(isPrimary: false, fillsWidth: false))
                .accessibilityLabel("Add details")
            addButton
        }
        .padding(.top, 12)
    }

    private var titleTextField: some View {
        TextField("Title", text: $title)
            .font(.system(.body, design: .rounded))
            .focused($titleFocused)
            .textInputAutocapitalization(.sentences)
            .submitLabel(.done)
    }

    private var addButton: some View {
        Button {
            titleFocused = false
            Task { await save() }
        } label: {
            Text("Add expense")
        }
        .buttonStyle(.loamPrimary)
        .disabled(!canContinue || isScanning)
    }

    private func openDetails() {
        LoamFeedback.tap()
        titleFocused = false
        step = .details
    }

    private var amountDisplay: some View {
        AmountEntryField(text: $amountText, currencyCode: currencyCode, currencySelection: currencySelection, focus: $amountFocused, usesKeypad: usesKeypad)
            .scaleEffect(isShown ? 1 : 0.9)
            .opacity(isShown ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3), value: isShown)
    }

    /// Covers the form while the keyboard drops, then the tab hands over to Expenses.
    @ViewBuilder
    private var savedConfirmation: some View {
        ZStack {
            if showsSavedConfirmation {
                HomeTheme.background
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            if showsSavedConfirmation {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 76, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(HomeTheme.accentFill)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .accessibilityLabel("Expense added")
            }
        }
        .allowsHitTesting(showsSavedConfirmation)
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

    private var detailsForm: some View {
        Form {
            Section {
                FieldTileStack(endsGroup: !canShowSplitRow) {
                    // Without a title the expense is named after its merchant, so the prompt shows that name.
                    FloatingLabelField(title: "Title", text: $title, prompt: ExpenseName.trimmed(merchant))
                        .textInputAutocapitalization(.sentences)

                    FloatingLabelField(title: "Merchant", text: $merchant)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()

                    // A scan skips the amount step, and a receipt from abroad says its total but not its currency.
                    if isEditing || hasScannedReceipt {
                        FieldTilePair {
                            FloatingLabelField(title: "Amount", text: $amountText.sanitizingAmountInput)
                                .keyboardType(.decimalPad)
                                .monospacedDigit()
                                .selectsAllOnFocus()
                            MenuFieldTile(title: "Currency", value: currencyCode) {
                                CurrencyOptions(currencyCode: currencySelection)
                            }
                        }
                    }

                    if isEditing {
                        DateFieldTile(title: "Date", date: $spentAt)
                        ExpenseCategoryPicker(category: $category, style: .field)
                    } else {
                        FieldTilePair {
                            DateFieldTile(title: "Date", date: $spentAt)
                            RepeatFieldTile(schedule: $repeatSchedule, isPro: subscriptions.isPro) { showsPaywall = true }
                        }
                        if repeatSchedule.isRepeating {
                            VStack(spacing: FieldTileMetrics.spacing) {
                                RepeatOptionFields(schedule: $repeatSchedule, startDate: spentAt)
                            }
                            .fieldNote(Text(repeatFooterText))
                        }
                    }

                    noteField
                }
            }

            if let userId = authSession.userId {
                if canShowSplitRow {
                    Section {
                        NavigationLink {
                            peoplePage(userId: userId)
                        } label: {
                            ListRow("People", symbol: splitRowSystemImage, value: splitSummaryText)
                        }
                        .formCardRow(hasMark: true)
                        .id(Self.splitScrollId)
                    } header: {
                        Text("split-noun", comment: "Section title for how an expense is divided; a noun, unlike the Split button")
                    } footer: {
                        if !isSplit, !showsSoloItems, !split.items.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Your items are kept. Add people to split them.")
                                if let scanNote { Text(verbatim: scanNote) }
                            }
                        }
                    }

                    if isSplit {
                        Section { PaidByRow(draft: $split, myUserId: userId, partners: splitPartners) }
                    }
                }

                ExpenseItemsSection(
                    totalMinor: parsedMoney?.amountMinor ?? 0,
                    currencyCode: currencyCode,
                    myUserId: userId,
                    participants: ItemParticipant.list(split.participants(myUserId: userId), myUserId: userId, partners: splitPartners),
                    draft: $split,
                    onScanned: applyScan,
                    onScanFailure: { errorMessage = $0 },
                    isScanning: $isScanning,
                    scanTask: $scanTask,
                    scanNote: scanNote,
                    showsItemsWithoutPeople: showsSoloItems
                )
            }

            if FeatureFlags.places {
                Section {
                    ExpenseLocationPicker(location: $location)
                        .formCardRow()
                } header: {
                    // Only the gap: the row says what it is.
                    Color.clear.frame(height: FieldTileMetrics.groupSpacing - FieldTileMetrics.spacing)
                        .listRowInsets(EdgeInsets())
                        .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: spentAt) { _, newValue in
            if let endDate = repeatSchedule.endDate, endDate < newValue { repeatSchedule.endDate = newValue }
        }
        .onChange(of: split.soloItemsNeedFixing(totalMinor: parsedMoney?.amountMinor ?? 0), initial: true) { _, needsFixing in
            if needsFixing { showsSoloItems = true }
        }
        // The first tiles have no section header, so the form's own top margin would leave a gap.
        .contentMargins(.top, 8, for: .scrollContent)
        .listSectionSpacing(FieldTileMetrics.spacing)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .keepsFieldsClearOfKeyboardButton()
        .proPaywall(isPresented: $showsPaywall, source: "add_expense")
        .onAppear {
            // Never wipe partners while editing — Release has no partner picker, and clearing
            // would demote shared expenses to personal on Save.
            if !isEditing,
               isSplit,
               !SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured) {
                split.partnerIds = []
            }
        }
    }

    /// An existing note stays editable after Pro lapses.
    @ViewBuilder
    private var noteField: some View {
        if subscriptions.isPro || !note.isEmpty {
            FloatingLabelField(title: "Note", label: "Note (optional)", text: $note, axis: .vertical)
                .lineLimit(1...3)
        } else {
            ProFieldTile(title: "Note") { showsPaywall = true }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        switch step {
        case .amount:
            ToolbarItem(placement: .cancellationAction) {
                cancelButton
                    .tint(HomeTheme.text)
            }

            if !isEditing, authSession.userId != nil {
                ToolbarItem(placement: .primaryAction) {
                    ReceiptScanMenu(onScanned: applyScan, onFailure: { errorMessage = $0 }, isReading: $isScanning, task: $scanTask) {
                        Label("Scan receipt", systemImage: "doc.text.viewfinder")
                    }
                    .tint(HomeTheme.text)
                    .accessibilityHint("Fills in the items from a photo of a receipt")
                }
            }

        case .details:
            ToolbarItem(placement: .topBarLeading) {
                if isEditing {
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
                .disabled(isSaving || isScanning || (isEditing && !canContinue))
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

    private var recentSplitPartners: [SplitPartnerOption] {
        guard let userId = authSession.userId else { return [] }
        return SplitPartnerOption.recent(
            available: splitPartners,
            myUserId: userId,
            seedingFrom: expenseStore.expenses
        )
    }

    private var canShowSplitRow: Bool {
        authSession.userId != nil && (SupabaseConfig.isConfigured || !splitPartners.isEmpty)
    }

    private var splitSummaryText: String {
        // Counts everyone on the expense, including people who are no longer friends.
        let partnerIds = split.partnerIds
        guard !partnerIds.isEmpty else { return String(localized: "Not split") }
        if partnerIds.count == 1, let partnerId = partnerIds.first {
            return String(localized: "With \(SplitPartnerOption.displayName(for: partnerId))")
        }
        let count = partnerIds.count
        return String(localized: "\(count) people")
    }

    private var splitRowSystemImage: String {
        if let userId = authSession.userId, let paidByUserId = split.paidBy, paidByUserId != userId {
            return "arrow.trianglehead.pull"
        }
        return "arrow.trianglehead.branch"
    }

    private var parsedMoney: Money? {
        Money(majorString: amountText, currencyCode: currencyCode)
    }

    /// Fills the form from a scanned receipt and opens the items, ready to be given out.
    private func applyScan(_ receipt: ParsedReceipt) {
        // App Store builds carry no stamp and never say who read a receipt.
        if BuildStamp.current != nil { scanNote = receipt.readBy }
        let typed = parsedMoney?.amountMinor ?? 0
        let kept = split.items.reduce(0) { $0 + $1.amountMinor }
        let omitted = split.addScannedItems(receipt)
        let items = split.items.reduce(0) { $0 + $1.amountMinor }
        // What the member typed stays. Otherwise the amount is the receipt's total, on top of items
        // already there. It is never less than the items, even when the total was misread: the
        // form couldn't be saved.
        let total = max(typed > 0 ? typed : receipt.totalMinor.map { $0 + kept } ?? 0, items)
        if total > 0 {
            amountText = MoneyFormatter.editableAmount(from: Money(amountMinor: total, currencyCode: currencyCode))
        }
        if ExpenseName.trimmed(merchant) == nil, let name = receipt.merchant { merchant = name }
        if !isEditing, spentAt == openedDate, let date = receipt.spendDate(calendar: AppPreferences.calendar) { spentAt = date }
        if omitted > 0 {
            errorMessage = String(localized: "An expense can have at most 100 items. Left out from the receipt: \(omitted)")
        }
        amountFocused = false
        hasScannedReceipt = true
        step = .details
        scrollTarget = ExpenseItemsSection.scrollId
    }

    private var canContinue: Bool {
        (parsedMoney?.amountMinor ?? 0) > 0
    }

    private var repeatFooterText: String {
        let schedule = (repeatSchedule.description ?? "").lowercased()
        var text = String(localized: "Creates a recurring expense like a subscription. Repeats \(schedule), starting from the date above.")
        if let endDate = repeatSchedule.endDate {
            text += " " + String(localized: "Ends on \(endDate.formatted(date: .abbreviated, time: .omitted)).")
        }
        return text
    }

    private func focusAmountField() async {
        guard !usesKeypad else { return }
        // A sheet waits for its presentation to settle; a tab is already in place.
        if !isTab { try? await Task.sleep(for: .milliseconds(400)) }
        guard !Task.isCancelled else { return }
        amountFocused = true
    }

    /// Searching for people and adding friends, one step in from the form.
    private func peoplePage(userId: UUID) -> some View {
        Form {
            SplitPeopleSections(
                myUserId: userId,
                availablePartners: splitPartners,
                recentPartners: recentSplitPartners,
                keptPartnerIds: Set(existingExpense?.shares.map(\.userId) ?? []).subtracting([userId]),
                selectedPartnerUserIds: $split.partnerIds,
                showsPaywall: $showsSplitPaywall,
                showsAddFriend: $showsAddFriend
            )
        }
        .listSectionSpacing(FieldTileMetrics.spacing)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSplit {
                SplitNextButton { if step == .details { scrollTarget = Self.splitScrollId } }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // It would cover a checkbox; scrolling the list hides the keyboard too.
        .hidesFloatingKeyboardButton()
        .splitPeopleSheets(
            selectedPartnerUserIds: $split.partnerIds,
            showsPaywall: $showsSplitPaywall,
            showsAddFriend: $showsAddFriend
        )
        .disabled(isSaving)
        .task { await connectionStore.refresh(userId: userId) }
    }

    private func save() async {
        guard !isSaving, !isScanning else { return }
        guard let userId = authSession.userId else {
            errorMessage = ExpenseRepositoryError.notSignedIn.localizedDescription
            return
        }
        guard let money = parsedMoney, money.amountMinor > 0 else {
            errorMessage = String(localized: "Enter a valid amount.")
            if !isEditing {
                step = .amount
                await focusAmountField()
            }
            return
        }

        isSaving = true
        defer { isSaving = false }

        if let validationError = split.validationError(totalMinor: money.amountMinor, myUserId: authSession.userId) {
            errorMessage = validationError
            return
        }

        do {
            if let existingExpense {
                try await saveEdit(
                    expense: existingExpense,
                    money: money,
                    userId: userId
                )
                // Cross-month edits are revealed inside `ExpenseStore.update`; same-month edits stay put.
            } else {
                try await saveCreate(money: money, userId: userId)
                // Kick the month change without holding Save on a second full refresh.
                let target = DatePeriod(from: spentAt)
                if expenseStore.applyPeriod(target) {
                    Task { await expenseStore.refresh(userId: userId) }
                }
            }
            LoamFeedback.success()
            let createdSplit = existingExpense == nil && isSplit
            if isTab {
                Keyboard.dismiss()
                withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.35)) {
                    showsSavedConfirmation = true
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
            close(saved: true)
            // A friend's answer is what notifications are for, so ask once the first split is out.
            if createdSplit { await PushNotificationStore.shared.requestPermissionInContext(trigger: "shared_expense") }
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }

    private func saveCreate(money: Money, userId: UUID) async throws {
        let recurring: RecurringRuleRecord?
        if repeatSchedule.isRepeating {
            recurring = RecurringRuleRecord(
                ownerUserId: userId,
                amountMinor: money.amountMinor,
                currency: currencyCode,
                category: category.builtInCategory,
                customCategory: category.customCategory,
                title: ExpenseName.trimmed(title),
                merchant: ExpenseName.trimmed(merchant),
                note: ExpenseName.trimmed(note),
                location: location,
                intervalUnit: repeatSchedule.unit,
                intervalCount: max(1, repeatSchedule.count),
                startDate: spentAt,
                endDate: repeatSchedule.endDate
            )
        } else {
            recurring = nil
        }

        let items = split.savedItems(myUserId: userId)
        if isSplit {
            try await expenseStore.addSplit(
                amountMinor: money.amountMinor,
                currency: currencyCode,
                category: category.builtInCategory,
                customCategory: category.customCategory,
                title: ExpenseName.trimmed(title),
                merchant: ExpenseName.trimmed(merchant),
                note: note,
                location: location,
                spentAt: spentAt,
                userId: userId,
                paidBy: split.payer(myUserId: userId),
                partnerUserIds: split.partnerIds.sorted { $0.uuidString < $1.uuidString },
                calculatedShares: split.shares(totalMinor: money.amountMinor, myUserId: userId),
                items: items,
                recurring: recurring
            )
        } else {
            try await expenseStore.addPersonal(
                amountMinor: money.amountMinor,
                currency: currencyCode,
                category: category.builtInCategory,
                customCategory: category.customCategory,
                title: ExpenseName.trimmed(title),
                merchant: ExpenseName.trimmed(merchant),
                note: note,
                location: location,
                spentAt: spentAt,
                userId: userId,
                items: items,
                recurring: recurring
            )
        }
    }

    private func saveEdit(expense: ExpenseRecord, money: Money, userId: UUID) async throws {
        try await expenseStore.update(
            expenseId: expense.id,
            amountMinor: money.amountMinor,
            currency: money.currencyCode,
            category: category.builtInCategory,
            customCategory: category.customCategory,
            title: ExpenseName.trimmed(title),
            merchant: ExpenseName.trimmed(merchant),
            note: note,
            location: location,
            spentAt: spentAt,
            userId: userId,
            paidBy: split.isSplit ? split.payer(myUserId: userId) : userId,
            partnerUserIds: split.partnerIds.sorted { $0.uuidString < $1.uuidString },
            calculatedShares: split.isSplit ? split.shares(totalMinor: money.amountMinor, myUserId: userId) : nil,
            items: split.savedItems(myUserId: userId),
            undoable: true
        )
    }

}

#Preview {
    AddExpenseView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
}
