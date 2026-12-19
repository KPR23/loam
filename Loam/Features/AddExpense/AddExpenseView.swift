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
    @Environment(\.dynamicTypeSize) private var typeSize

    /// When set, the form edits this expense instead of creating a new one.
    private let existingExpense: ExpenseRecord?
    /// Set when the form is a tab rather than a sheet: Cancel and Save call it with whether the expense was saved,
    /// instead of dismissing.
    private let onClose: ((_ saved: Bool) -> Void)?
    private var isTab: Bool { onClose != nil }

    @State private var step: AddExpenseStep = .amount
    @State private var amountText = ""
    @State private var category: SpendCategory = .builtIn(.groceries)
    @State private var title = ""
    @State private var merchant = ""
    @State private var note = ""
    @State private var location: ExpenseLocation?
    @State private var spentAt = Date()
    @State private var isRepeating = false
    @State private var repeatPreset: RecurringPreset = .monthly
    @State private var repeatInterval: RecurringIntervalUnit = .month
    @State private var repeatIntervalCount = 1
    @State private var repeatHasEndDate = false
    @State private var repeatEndDate = Date()
    /// Who is in the expense, who paid, its items and who has what.
    @State private var split = ItemSplitDraft()
    @State private var showsPlaceholderPrompt = false
    /// Set after a receipt scan, to bring the items into view once the details are showing.
    @State private var scrollsToItems = false
    @State private var isScanning = false
    @State private var scanTask: Task<Void, Never>?
    /// The date the form opened with: a scan may replace it only while it is still this one.
    @State private var openedDate = Date()
    @State private var editingItem: ReceiptEditorRequest?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var scanNote: String?
    @State private var showsPaywall = false
    /// The people page's own paywall, which presents from that page rather than the form under it.
    @State private var showsSplitPaywall = false
    /// Drives the amount's entrance each time the Add tab is shown. A sheet brings its own motion, so it starts shown.
    @State private var isShown: Bool
    /// A tab has no dismiss animation of its own, so a saved expense gets a short checkmark before the tab closes.
    @State private var showsSavedConfirmation = false
    @FocusState private var amountFocused: Bool
    @FocusState private var titleFocused: Bool
    @FocusState private var merchantFocused: Bool
    @FocusState private var noteFocused: Bool

    private var isEditing: Bool { existingExpense != nil }
    private var isSplit: Bool { split.isSplit }
    private var currencyCode: String { existingExpense?.currency ?? AppPreferences.defaultCurrencyCode }

    init(
        existingExpense: ExpenseRecord? = nil,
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
            .sheet(item: $editingItem) { $0.editor }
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
        .overlay { savedConfirmation }
        .hidesFloatingKeyboardButton()
        .sensoryFeedback(.selection, trigger: isRepeating)
        .sensoryFeedback(.selection, trigger: repeatHasEndDate)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Title", text: $title, prompt: Text("Title"))
                    .font(.system(.title2, design: .rounded).bold())
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 44)
                amountDisplay
                quickCategories
                let optionsLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout())
                optionsLayout {
                    DatePicker("Date", selection: $spentAt, displayedComponents: .date)
                        .labelsHidden()
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    if canShowSplitRow, let userId = authSession.userId {
                        NavigationLink {
                            peoplePage(userId: userId)
                        } label: {
                            Label(isSplit ? splitSummaryText : String(localized: "Split"),
                                  systemImage: "person.2")
                                .font(.headline)
                                .frame(minHeight: 44)
                        }
                    }
                }
                .padding(.horizontal, 22)
                if isSplit, let userId = authSession.userId, let money = parsedMoney,
                   money.amountMinor > 0, splitValidationError() == nil {
                    let mine = split.shares(totalMinor: money.amountMinor, myUserId: userId)
                        .first { $0.userId == userId }?.amountMinor ?? 0
                    LabeledContent("Your share", value: MoneyFormatter.string(from: Money(amountMinor: mine, currencyCode: currencyCode)))
                        .font(.headline)
                        .padding(.horizontal, 22)
                }
            }
            .padding(.top, 8)
            .adaptiveColumn(maxWidth: AdaptiveLayout.formColumnWidth)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            let actionLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            actionLayout {
                Button {
                    LoamFeedback.tap()
                    amountFocused = false
                    titleFocused = false
                    step = .details
                } label: {
                    Label("Details", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .accessibilityLabel("Add details")
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Button {
                    amountFocused = false
                    titleFocused = false
                    Task { await save() }
                } label: {
                    Text("Add now")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(HomeTheme.accentFill)
            }
            .font(.headline)
            .disabled(!canContinue || isScanning)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .adaptiveColumn(maxWidth: AdaptiveLayout.formColumnWidth)
            .background(HomeTheme.background)
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .fontDesign(.rounded)
    }

    private var quickCategories: some View {
        let options = CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
        let first = Array(options.prefix(3))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(first) { option in
                Button {
                    category = option
                    titleFocused = false
                } label: {
                    categoryTile(option, active: category == option)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(category == option ? .isSelected : [])
            }
            Menu {
                ForEach(options) { option in
                    Button { category = option } label: {
                        Label(option.displayName, systemImage: option.systemImage)
                    }
                }
            } label: {
                categoryTile(first.contains(category) ? nil : category, active: !first.contains(category))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Category")
            .accessibilityValue(category.displayName)
        }
        .padding(.horizontal, 18)
    }

    private func categoryTile(_ option: SpendCategory?, active: Bool) -> some View {
        VStack(spacing: 7) {
            Image(systemName: option?.systemImage ?? "ellipsis").font(.title3)
            Text(option?.displayName ?? String(localized: "More"))
                .font(.caption.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 72)
        .foregroundStyle(active ? HomeTheme.background : Color.primary)
        .background(active ? Color.primary : Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private var amountDisplay: some View {
        AmountEntryField(text: $amountText, currencyCode: currencyCode, focus: $amountFocused, leading: true)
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
                    .symbolEffect(.bounce, value: showsSavedConfirmation)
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
                .task(id: scrollsToItems) {
                    guard scrollsToItems else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(ExpenseItemsSection.scrollId, anchor: .top) }
                    scrollsToItems = false
                }
        }
    }

    private var detailsForm: some View {
        Form {
            Section {
                if isEditing {
                    LabeledContent("Amount") {
                        HStack(spacing: 6) {
                            TextField("0", text: sanitizedAmountBinding)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .focused($amountFocused)
                                .selectsAllOnFocus()
                            Text(currencyCode)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tapsToFocus($amountFocused)

                    ExpenseCategoryPicker(category: $category)
                }

                LabeledContent("Title") {
                    // Without a title the expense is named after its merchant, so the prompt shows that name.
                    TextField("Title", text: $title, prompt: Text(merchant.nilIfBlank ?? String(localized: "Optional")))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.sentences)
                        .focused($titleFocused)
                }

                LabeledContent("Merchant") {
                    TextField("Merchant", text: $merchant, prompt: Text("Optional"))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($merchantFocused)
                }

                DatePicker("Date", selection: $spentAt, displayedComponents: .date)

                // An existing note stays editable after Pro lapses.
                if subscriptions.isPro || !note.isEmpty {
                    // The label sits on the first line, so it stays put while the note wraps.
                    HStack(alignment: .top, spacing: 16) {
                        Text("Note")
                        TextField("Note", text: $note, prompt: Text("Optional"), axis: .vertical)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(1...3)
                            .focused($noteFocused)
                    }
                } else {
                    Button { showsPaywall = true } label: {
                        LabeledContent {
                            ProBadge()
                        } label: {
                            Text("Note").foregroundStyle(.primary)
                        }
                    }
                }
            } header: {
                Text("Details")
            }
            .listRowBackground(HomeTheme.surface)

            if let userId = authSession.userId {
                if canShowSplitRow {
                    Section {
                        NavigationLink {
                            peoplePage(userId: userId)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: splitRowSystemImage)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(isSplit ? Color.accentColor : Color.secondary)
                                    .frame(width: 22)

                                Text("People")
                                    .foregroundStyle(.primary)

                                Spacer(minLength: 12)

                                Text(splitSummaryText)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    } header: {
                        Text("Split")
                    }
                    .listRowBackground(HomeTheme.surface)
                }

                ExpenseItemsSection(
                    totalMinor: parsedMoney?.amountMinor ?? 0,
                    currencyCode: currencyCode,
                    myUserId: userId,
                    participants: ItemParticipant.list(split.participants(myUserId: userId), myUserId: userId, partners: splitPartners),
                    draft: $split,
                    editing: $editingItem,
                    onScanned: applyScan,
                    onScanFailure: { errorMessage = $0 },
                    isScanning: $isScanning,
                    scanTask: $scanTask,
                    scanNote: scanNote
                )
            }

            if FeatureFlags.places {
                Section {
                    ExpenseLocationPicker(location: $location)
                } header: {
                    Text("Place")
                }
                .listRowBackground(HomeTheme.surface)
            }

            if !isEditing {
                Section {
                    Toggle(isOn: repeatBinding) {
                        HStack {
                            Text("Repeat")
                            if !subscriptions.isPro { ProBadge() }
                        }
                    }
                    .tint(HomeTheme.accentFill)

                    if isRepeating {
                        Picker("Frequency", selection: $repeatPreset) {
                            ForEach(RecurringPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }

                        if repeatPreset == .custom {
                            Stepper(value: $repeatIntervalCount, in: 1...365, step: 1) {
                                Text(repeatInterval.scheduleDescription(intervalCount: repeatIntervalCount))
                            }
                            Picker("Unit", selection: $repeatInterval) {
                                ForEach(RecurringIntervalUnit.allCases) { unit in
                                    Text(unit.pickerName)
                                        .tag(unit)
                                }
                            }
                        }

                        Toggle("Ends", isOn: $repeatHasEndDate)
                            .tint(HomeTheme.accentFill)

                        if repeatHasEndDate {
                            DatePicker(
                                "End date",
                                selection: $repeatEndDate,
                                in: spentAt...,
                                displayedComponents: .date
                            )
                        }
                    }
                } header: {
                    Text("Repeat")
                } footer: {
                    if isRepeating {
                        Text(repeatFooterText)
                    }
                }
                .listRowBackground(HomeTheme.surface)
                .onChange(of: repeatPreset) { _, newValue in
                    if let interval = newValue.interval {
                        repeatInterval = interval.unit
                        repeatIntervalCount = interval.count
                    }
                }
                .onChange(of: spentAt) { _, newValue in
                    if repeatEndDate < newValue {
                        repeatEndDate = newValue
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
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

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        switch step {
        case .amount:
            ToolbarItem(placement: .cancellationAction) {
                cancelButton
            }

            if !isEditing, authSession.userId != nil {
                ToolbarItem(placement: .primaryAction) {
                    ReceiptScanMenu(onScanned: applyScan, onFailure: { errorMessage = $0 }, isReading: $isScanning, task: $scanTask) {
                        Label("Scan receipt", systemImage: "doc.text.viewfinder")
                    }
                    .accessibilityHint("Fills in the items from a photo of a receipt")
                }
            }

        case .details:
            ToolbarItem(placement: .topBarLeading) {
                if isEditing {
                    cancelButton
                        .disabled(isSaving)
                } else {
                    Button {
                        LoamFeedback.tap()
                        step = .amount
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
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

    private var sanitizedAmountBinding: Binding<String> {
        Binding(
            get: { amountText },
            set: { amountText = Money.sanitizeTypingInput($0) }
        )
    }

    private var splitPartners: [SplitPartnerOption] {
        guard let userId = authSession.userId else { return [] }
        if SupabaseConfig.isConfigured { return connectionStore.connections.filter { $0.userId != userId } }
        #if DEBUG
        return SplitPartnerOption.available(
            for: userId,
            savedMainAccount: authSession.savedMainAccountPartnerOption
        )
        #else
        return SplitPartnerOption.available(for: userId)
        #endif
    }

    private var recentSplitPartners: [SplitPartnerOption] {
        guard let userId = authSession.userId else { return [] }
        return SplitPartnerOption.recent(
            available: splitPartners,
            myUserId: userId,
            seedingFrom: expenseStore.expenses
        )
    }

    private var selectedSplitPartners: [SplitPartnerOption] {
        splitPartners.filter { split.partnerIds.contains($0.userId) }
    }

    private var canShowSplitRow: Bool {
        authSession.userId != nil && (SupabaseConfig.isConfigured || !splitPartners.isEmpty)
    }

    private var splitSummaryText: String {
        let partners = selectedSplitPartners
        guard !partners.isEmpty else { return String(localized: "Not split") }
        if partners.count == 1, let partner = partners.first {
            return String(localized: "With \(partner.displayName)")
        }
        let count = partners.count
        return String(localized: "\(count) people")
    }

    private var splitRowSystemImage: String {
        guard let userId = authSession.userId else {
            return "arrow.trianglehead.branch"
        }
        if let paidByUserId = split.paidBy, paidByUserId != userId {
            return "arrow.trianglehead.pull"
        }
        return "arrow.trianglehead.branch"
    }

    /// When split UI/partners aren't available, keep existing membership instead of clearing it.
    private var canChangeSplitMembership: Bool {
        guard SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured) else {
            return false
        }
        if SupabaseConfig.isConfigured {
            return connectionStore.hasLoadedConnections
                && !connectionStore.isLoading
                && connectionStore.lastError == nil
        }
        return !splitPartners.isEmpty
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
        // details step has no field to correct it, and the form couldn't be saved.
        let total = max(typed > 0 ? typed : receipt.totalMinor.map { $0 + kept } ?? 0, items)
        if total > 0 {
            amountText = MoneyFormatter.editableAmount(from: Money(amountMinor: total, currencyCode: currencyCode))
        }
        if merchant.nilIfBlank == nil, let name = receipt.merchant { merchant = name }
        if !isEditing, spentAt == openedDate, let date = receipt.spendDate(calendar: AppPreferences.calendar) { spentAt = date }
        if omitted > 0 {
            errorMessage = String(localized: "An expense can have at most 100 items. Left out from the receipt: \(omitted)")
        }
        amountFocused = false
        step = .details
        scrollsToItems = true
    }

    private var canContinue: Bool {
        (parsedMoney?.amountMinor ?? 0) > 0
    }

    /// Turning Repeat on opens the paywall for accounts without Pro.
    private var repeatBinding: Binding<Bool> {
        Binding(
            get: { isRepeating },
            set: { isOn in
                if isOn && !subscriptions.isPro {
                    showsPaywall = true
                } else {
                    isRepeating = isOn
                }
            }
        )
    }

    private var repeatScheduleDescription: String {
        repeatInterval.scheduleDescription(intervalCount: repeatIntervalCount).lowercased()
    }

    private var repeatFooterText: String {
        let schedule = repeatScheduleDescription
        var text = String(localized: "Creates a recurring expense like a subscription. Repeats \(schedule), starting from the date above.")
        if repeatHasEndDate {
            let end = repeatEndDate.formatted(date: .abbreviated, time: .omitted)
            text += " " + String(localized: "Ends on \(end).")
        }
        return text
    }

    private func focusAmountField() async {
        // A sheet waits for its presentation to settle; a tab is already in place.
        if !isTab { try? await Task.sleep(for: .milliseconds(400)) }
        guard !Task.isCancelled else { return }
        amountFocused = true
    }

    /// Searching for people, adding friends and picking who paid, one step in from the form.
    private func peoplePage(userId: UUID) -> some View {
        Form {
            SplitExpenseSection(
                myUserId: userId,
                myDisplayName: authSession.displayName ?? String(localized: "You"),
                availablePartners: splitPartners,
                recentPartners: recentSplitPartners,
                requiresPartner: false,
                onRequiresPro: { showsSplitPaywall = true },
                showsPlaceholderPrompt: $showsPlaceholderPrompt,
                selectedPartnerUserIds: $split.partnerIds,
                paidByUserId: Binding(
                    get: { split.payer(myUserId: userId) },
                    set: { split.paidBy = $0 }
                )
            )
        }
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .disabled(isSaving)
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .proPaywall(isPresented: $showsSplitPaywall, source: "split_expense")
        .placeholderFriendPrompt(isPresented: $showsPlaceholderPrompt) { friend in
            split.partnerIds.insert(friend.userId)
        }
        .task { await connectionStore.refresh(userId: userId) }
    }

    private func splitValidationError() -> String? {
        split.validationError(totalMinor: parsedMoney?.amountMinor ?? 0, myUserId: authSession.userId)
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

        if let validationError = splitValidationError() {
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
                amountFocused = false
                titleFocused = false
                merchantFocused = false
                noteFocused = false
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
        if isRepeating {
            recurring = RecurringRuleRecord(
                ownerUserId: userId,
                amountMinor: money.amountMinor,
                currency: currencyCode,
                category: category.builtInCategory,
                customCategory: category.customCategory,
                title: title.nilIfBlank,
                merchant: merchant.nilIfBlank,
                note: note.nilIfBlank,
                location: location,
                intervalUnit: repeatInterval,
                intervalCount: max(1, repeatIntervalCount),
                startDate: spentAt,
                endDate: repeatHasEndDate ? repeatEndDate : nil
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
                title: title.nilIfBlank,
                merchant: merchant.nilIfBlank,
                note: note,
                location: location,
                spentAt: spentAt,
                userId: userId,
                splitMode: .equal,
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
                title: title.nilIfBlank,
                merchant: merchant.nilIfBlank,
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
        var draft = self.split
        // Without a people picker the expense keeps the people it has.
        if shouldPreserveExistingSplit(for: expense) {
            draft.partnerIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: userId)
            guard draft.isSplit else { throw ExpenseRepositoryError.invalidShares }
        }

        try await expenseStore.update(
            expenseId: expense.id,
            amountMinor: money.amountMinor,
            category: category.builtInCategory,
            customCategory: category.customCategory,
            title: title.nilIfBlank,
            merchant: merchant.nilIfBlank,
            note: note,
            location: location,
            spentAt: spentAt,
            userId: userId,
            splitMode: .equal,
            paidBy: draft.isSplit ? draft.payer(myUserId: userId) : userId,
            partnerUserIds: draft.partnerIds.sorted { $0.uuidString < $1.uuidString },
            calculatedShares: draft.isSplit ? draft.shares(totalMinor: money.amountMinor, myUserId: userId) : nil,
            items: draft.savedItems(myUserId: userId),
            undoable: true
        )
    }

    private func shouldPreserveExistingSplit(for expense: ExpenseRecord) -> Bool {
        expense.isShared && !canChangeSplitMembership
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

#Preview {
    AddExpenseView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
}
