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
    @State private var selectedPartnerUserIds: Set<UUID> = []
    @State private var showsPlaceholderPrompt = false
    @State private var splitMode: SplitExpenseMode = .equal
    @State private var paidByUserId: UUID?
    @State private var myPercentage = 50
    @State private var myExactAmountText = ""
    @State private var participantPercentages: [UUID: Int] = [:]
    @State private var participantAmountTexts: [UUID: String] = [:]
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isSplitSheetPresented = false
    @State private var showsPaywall = false
    /// The split sheet's own paywall: `showsPaywall` lives on the view under that sheet, which can't present while it's up.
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
    private var isSplit: Bool { !selectedPartnerUserIds.isEmpty }
    private var currencyCode: String { existingExpense?.currency ?? AppPreferences.defaultCurrencyCode }

    init(
        existingExpense: ExpenseRecord? = nil,
        onClose: ((_ saved: Bool) -> Void)? = nil
    ) {
        self.existingExpense = existingExpense
        self.onClose = onClose
        _isShown = State(initialValue: onClose == nil)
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
        let myUserId = expense.createdBy
        let partnerUserIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: myUserId)
        let splitSeed = SplitFormSeed.from(expense: expense, myUserId: myUserId)

        _amountText = State(
            initialValue: MoneyFormatter.editableAmount(from: expense.money)
        )
        _category = State(initialValue: expense.spendCategory)
        _title = State(initialValue: expense.title ?? "")
        _merchant = State(initialValue: expense.merchant ?? "")
        _note = State(initialValue: expense.note ?? "")
        _location = State(initialValue: expense.location)
        _spentAt = State(initialValue: expense.spentAt)
        _selectedPartnerUserIds = State(initialValue: partnerUserIds)
        _splitMode = State(initialValue: splitSeed.splitMode)
        _paidByUserId = State(initialValue: expense.paidBy)
        _myPercentage = State(initialValue: splitSeed.myPercentage)
        _myExactAmountText = State(initialValue: splitSeed.myExactAmountText)
        _participantPercentages = State(initialValue: splitSeed.participantPercentages)
        _participantAmountTexts = State(initialValue: splitSeed.participantAmountTexts)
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
            guard isTab else { return }
            isShown = false
            amountFocused = false
        }
        .overlay { savedConfirmation }
        .hidesFloatingKeyboardButton()
        .sheet(isPresented: $isSplitSheetPresented) {
            splitConfigurationSheet
        }
        .sensoryFeedback(.selection, trigger: isRepeating)
        .sensoryFeedback(.selection, trigger: repeatHasEndDate)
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
            Spacer(minLength: 0)

            amountDisplay

            Spacer(minLength: 0)

            GeometryReader { proxy in
                let spacing: CGFloat = 10
                let buttonWidth = (proxy.size.width - spacing) / 2
                VStack(spacing: spacing) {
                    ExpenseCategoryPicker(category: $category, style: .chip)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 44)

                    HStack(spacing: spacing) {
                        if !isEditing {
                            Button {
                                amountFocused = false
                                Task { await save() }
                            } label: {
                                Label("Add now", systemImage: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .background(HomeTheme.surface, in: Capsule())
                            .disabled(!canContinue)
                            .accessibilityHint("Saves this expense without opening details")
                            .frame(width: buttonWidth, height: 44)
                        }

                        Button {
                            LoamFeedback.tap()
                            step = .details
                            amountFocused = false
                            titleFocused = false
                        } label: {
                            Label("Next", systemImage: "arrow.right")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(HomeTheme.accentFill)
                        .buttonBorderShape(.capsule)
                        .disabled(!canContinue)
                        .accessibilityLabel("Add details")
                        .frame(
                            width: isEditing ? proxy.size.width : buttonWidth,
                            height: 44
                        )
                    }
                }
            }
            .frame(height: 98)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Reaching under the keyboard keeps its rounded top corners on this color instead of the window's.
        .background(HomeTheme.background.ignoresSafeArea())
    }

    private var amountDisplay: some View {
        AmountEntryField(text: $amountText, currencyCode: currencyCode, focus: $amountFocused)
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

            if canShowSplitRow {
                Section {
                    Button {
                        LoamFeedback.tap()
                        isSplitSheetPresented = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: splitRowSystemImage)
                                .font(.body.weight(.medium))
                                .foregroundStyle(isSplit ? Color.accentColor : Color.secondary)
                                .frame(width: 22)

                            Text("Split")
                                .foregroundStyle(.primary)

                            Spacer(minLength: 12)

                            Text(splitSummaryText)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)

                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("Split")
                }
                .listRowBackground(HomeTheme.surface)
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
        .background(HomeTheme.background.ignoresSafeArea())
        .proPaywall(isPresented: $showsPaywall, source: "add_expense")
        .onAppear {
            if paidByUserId == nil {
                paidByUserId = authSession.userId
            }
            // Never wipe partners while editing — Release has no partner picker, and clearing
            // would demote shared expenses to personal on Save.
            if !isEditing,
               isSplit,
               !SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured) {
                selectedPartnerUserIds = []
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
                .disabled(isSaving || (isEditing && !canContinue))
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
        splitPartners.filter { selectedPartnerUserIds.contains($0.userId) }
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
        if let paidByUserId, paidByUserId != userId {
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

    @ViewBuilder
    private var splitConfigurationSheet: some View {
        if let userId = authSession.userId {
            splitConfigurationForm(userId: userId)
        }
    }

    private func splitConfigurationForm(userId: UUID) -> some View {
        NavigationStack {
            Form {
                SplitExpenseSection(
                    totalMinor: parsedMoney?.amountMinor ?? 0,
                    myUserId: userId,
                    myDisplayName: authSession.displayName ?? String(localized: "You"),
                    availablePartners: splitPartners,
                    currencyCode: currencyCode,
                    recentPartners: recentSplitPartners,
                    requiresPartner: false,
                    onRequiresPro: { showsSplitPaywall = true },
                    showsPlaceholderPrompt: $showsPlaceholderPrompt,
                    selectedPartnerUserIds: $selectedPartnerUserIds,
                    splitMode: $splitMode,
                    paidByUserId: Binding(
                        get: { paidByUserId ?? userId },
                        set: { paidByUserId = $0 }
                    ),
                    participantPercentages: $participantPercentages,
                    participantAmountTexts: $participantAmountTexts
                )
            }
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle("Split expense")
            .proPaywall(isPresented: $showsSplitPaywall, source: "split_expense")
            .placeholderFriendPrompt(isPresented: $showsPlaceholderPrompt) { friend in
                selectedPartnerUserIds.insert(friend.userId)
            }
            .task { await connectionStore.refresh(userId: userId) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        isSplitSheetPresented = false
                    }
                    .fontWeight(.semibold)
                    .disabled(splitValidationError(userId: userId) != nil)
                }
            }
        }
    }

    private func splitValidationError(userId: UUID) -> String? {
        guard isSplit else { return nil }
        return SplitExpenseSection.validationError(
            totalMinor: parsedMoney?.amountMinor ?? 0,
            selectedPartnerCount: selectedPartnerUserIds.count,
            requiresPartner: true,
            splitMode: splitMode,
            participantUserIds: [userId] + Array(selectedPartnerUserIds),
            participantPercentages: participantPercentages,
            participantAmountTexts: participantAmountTexts
        )
    }

    private func save() async {
        guard !isSaving else { return }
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

        if let validationError = splitValidationError(userId: userId) {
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

        if isSplit {
            let partners = selectedSplitPartners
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
                splitMode: splitMode,
                paidBy: paidByUserId ?? userId,
                partnerUserIds: partners.map(\.userId),
                myPercentage: myPercentage,
                myExactAmountMinor: Money(majorString: myExactAmountText)?.amountMinor,
                participantPercentages: participantPercentages,
                participantExactAmountMinors: participantExactAmountMinors,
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
                recurring: recurring
            )
        }
    }

    private func saveEdit(expense: ExpenseRecord, money: Money, userId: UUID) async throws {
        if shouldPreserveExistingSplit(for: expense) {
            try await saveEditPreservingSplit(expense: expense, money: money, userId: userId)
            return
        }

        if isSplit {
            let partners = selectedSplitPartners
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
                splitMode: splitMode,
                paidBy: paidByUserId ?? userId,
                partnerUserIds: partners.map(\.userId),
                myPercentage: myPercentage,
                myExactAmountMinor: Money(majorString: myExactAmountText, currencyCode: currencyCode)?.amountMinor,
                participantPercentages: participantPercentages,
                participantExactAmountMinors: participantExactAmountMinors,
                undoable: true
            )
        } else {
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
                paidBy: userId,
                partnerUserIds: [],
                undoable: true
            )
        }
    }

    private func shouldPreserveExistingSplit(for expense: ExpenseRecord) -> Bool {
        expense.isShared && !canChangeSplitMembership
    }

    private func saveEditPreservingSplit(expense: ExpenseRecord, money: Money, userId: UUID) async throws {
        let partnerIds = Array(SplitPartnerOption.partnerUserIds(in: expense, myUserId: userId))
        guard !partnerIds.isEmpty else {
            throw ExpenseRepositoryError.invalidShares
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
            splitMode: splitMode,
            paidBy: paidByUserId ?? expense.paidBy,
            partnerUserIds: partnerIds,
            myPercentage: myPercentage,
            myExactAmountMinor: Money(majorString: myExactAmountText, currencyCode: currencyCode)?.amountMinor,
            participantPercentages: participantPercentages,
            participantExactAmountMinors: participantExactAmountMinors,
            undoable: true
        )
    }

    private var participantExactAmountMinors: [UUID: Int] {
        participantAmountTexts.compactMapValues { Money(majorString: $0, currencyCode: currencyCode)?.amountMinor }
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
