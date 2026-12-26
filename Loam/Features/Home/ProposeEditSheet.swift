import SwiftUI

private struct ProposeEditFormState: Equatable {
    var amountText: String
    var category: SpendCategory
    var title: String
    var merchant: String
    var note: String
    var location: ExpenseLocation?
    var spentAt: Date
    var selectedPartnerUserIds: Set<UUID>
    var splitMode: SplitExpenseMode
    var paidByUserId: UUID
    var myPercentage: Int
    var myExactAmountText: String
    var participantPercentages: [UUID: Int]
    var participantAmountTexts: [UUID: String]
    var message: String

    static func from(expense: ExpenseRecord, myUserId: UUID) -> ProposeEditFormState {
        let partnerUserIds = SplitPartnerOption.partnerUserIds(in: expense, myUserId: myUserId)
        let splitSeed = SplitFormSeed.from(expense: expense, myUserId: myUserId)
        return ProposeEditFormState(
            amountText: MoneyFormatter.editableAmount(from: expense.money),
            category: expense.spendCategory,
            title: expense.title ?? "",
            merchant: expense.merchant ?? "",
            note: expense.note ?? "",
            location: expense.location,
            spentAt: expense.spentAt,
            selectedPartnerUserIds: partnerUserIds,
            splitMode: splitSeed.splitMode,
            paidByUserId: expense.paidBy,
            myPercentage: splitSeed.myPercentage,
            myExactAmountText: splitSeed.myExactAmountText,
            participantPercentages: splitSeed.participantPercentages,
            participantAmountTexts: splitSeed.participantAmountTexts,
            message: ""
        )
    }
}

struct ProposeEditSheet: View {
    let expense: ExpenseRecord
    let myUserId: UUID

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.dismiss) private var dismiss

    @State private var formState: ProposeEditFormState
    @State private var isSaving = false
    @State private var showsPaywall = false
    @State private var showsPlaceholderPrompt = false
    @State private var errorMessage: String?
    @FocusState private var amountFocused: Bool

    private var splitPartners: [SplitPartnerOption] {
        if SupabaseConfig.isConfigured { return connectionStore.connections.filter { $0.userId != myUserId } }
        #if DEBUG
        return SplitPartnerOption.available(
            for: myUserId,
            savedMainAccount: authSession.savedMainAccountPartnerOption
        )
        #else
        return SplitPartnerOption.available(for: myUserId)
        #endif
    }

    private var recentSplitPartners: [SplitPartnerOption] {
        SplitPartnerOption.recent(
            available: splitPartners,
            myUserId: myUserId,
            seedingFrom: expenseStore.expenses
        )
    }

    init(expense: ExpenseRecord, myUserId: UUID) {
        self.expense = expense
        self.myUserId = myUserId
        _formState = State(initialValue: ProposeEditFormState.from(expense: expense, myUserId: myUserId))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your suggested changes will be sent to the expense owner. Nothing changes until they approve.")
                        .font(.footnote)
                        .foregroundStyle(HomeTheme.secondary)
                }
                .listRowBackground(HomeTheme.surface)

                Section("Amount") {
                    HStack {
                        TextField("0,00", text: sanitizedAmountBinding)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .focused($amountFocused)
                            .selectsAllOnFocus()
                        Text(expense.currency)
                            .foregroundStyle(.secondary)
                    }
                    .tapsToFocus($amountFocused)
                }
                .listRowBackground(HomeTheme.surface)

                Section("Details") {
                    LabeledContent("Title") {
                        TextField("Title", text: $formState.title, prompt: Text(ExpenseName.trimmed(formState.merchant) ?? String(localized: "Optional")))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.sentences)
                    }
                    LabeledContent("Merchant") {
                        TextField("Merchant", text: $formState.merchant, prompt: Text("Optional"))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                    }
                    // Only the creator's categories can file their expense, so offer the built-in ones and the current one.
                    ExpenseCategoryPicker(
                        category: $formState.category,
                        options: ExpenseCategory.allCases.map(SpendCategory.builtIn) + [expense.spendCategory].filter { $0.customCategory != nil }
                    )
                    DatePicker("Date", selection: $formState.spentAt, displayedComponents: .date)
                    if FeatureFlags.places {
                        ExpenseLocationPicker(location: $formState.location)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        Text("Note")
                        TextField("Note", text: $formState.note, prompt: Text("Optional"), axis: .vertical)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(1...4)
                    }
                }
                .listRowBackground(HomeTheme.surface)

                SplitExpenseSection(
                    totalMinor: Money(majorString: formState.amountText, currencyCode: expense.currency)?.amountMinor ?? 0,
                    myUserId: myUserId,
                    myDisplayName: authSession.displayName ?? String(localized: "You"),
                    availablePartners: splitPartners,
                    currencyCode: expense.currency,
                    recentPartners: recentSplitPartners,
                    requiresPartner: true,
                    onRequiresPro: { showsPaywall = true },
                    showsPlaceholderPrompt: $showsPlaceholderPrompt,
                    selectedPartnerUserIds: $formState.selectedPartnerUserIds,
                    splitMode: $formState.splitMode,
                    paidByUserId: $formState.paidByUserId,
                    participantPercentages: $formState.participantPercentages,
                    participantAmountTexts: $formState.participantAmountTexts
                )

                Section("Message to owner") {
                    TextField("Optional note explaining your changes", text: $formState.message, axis: .vertical)
                        .lineLimit(2...4)
                }
                .listRowBackground(HomeTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .proPaywall(isPresented: $showsPaywall, source: "propose_edit")
            .placeholderFriendPrompt(isPresented: $showsPlaceholderPrompt) { friend in
                formState.selectedPartnerUserIds.insert(friend.userId)
            }
            .task { await connectionStore.refresh(userId: myUserId) }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle("Suggest changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { LoamFeedback.tap(); dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        SavingActionLabel(title: "Send", isSaving: isSaving)
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || validationError != nil)
                }
            }
            .errorToast($errorMessage)
        }
    }

    private var sanitizedAmountBinding: Binding<String> {
        Binding(
            get: { formState.amountText },
            set: { formState.amountText = Money.sanitizeTypingInput($0) }
        )
    }

    private func submit() async {
        guard !isSaving else { return }
        guard let amountMinor = Money(majorString: formState.amountText, currencyCode: expense.currency)?.amountMinor, amountMinor > 0 else {
            errorMessage = String(localized: "Enter a valid amount.")
            return
        }

        if let validationError {
            errorMessage = validationError
            return
        }

        let partnerIds = Array(formState.selectedPartnerUserIds)
        let shares = SplitCalculator.split(
            totalMinor: amountMinor,
            mode: formState.splitMode,
            myUserId: myUserId,
            partnerUserIds: partnerIds,
            paidByUserId: formState.paidByUserId,
            myPercentage: formState.myPercentage,
            myExactAmountMinor: Money(majorString: formState.myExactAmountText, currencyCode: expense.currency)?.amountMinor,
            participantPercentages: formState.participantPercentages,
            participantExactAmountMinors: participantExactAmountMinors
        )

        isSaving = true
        defer { isSaving = false }

        do {
            let trimmedTitle = formState.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedNote = formState.note.trimmingCharacters(in: .whitespacesAndNewlines)
            try await expenseStore.proposeEdit(
                for: expense,
                userId: myUserId,
                amountMinor: amountMinor,
                category: formState.category.builtInCategory,
                title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                merchant: ExpenseName.trimmed(formState.merchant),
                note: trimmedNote.isEmpty ? nil : trimmedNote,
                location: formState.location,
                spentAt: formState.spentAt,
                paidBy: formState.paidByUserId,
                shares: shares.map { ExpenseShareRecord(userId: $0.userId, amountMinor: $0.amountMinor) },
                message: formState.message.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                // Built-in Other on an expense in a custom category moves it out; `.other` alone keeps it.
                clearsCustomCategory: expense.customCategory != nil && formState.category == .builtIn(.other)
            )
            LoamFeedback.success()
            dismiss()
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }

    private var validationError: String? {
        guard let amountMinor = Money(majorString: formState.amountText, currencyCode: expense.currency)?.amountMinor,
              amountMinor > 0 else {
            return String(localized: "Enter a valid amount.")
        }
        return SplitExpenseSection.validationError(
            totalMinor: amountMinor,
            selectedPartnerCount: formState.selectedPartnerUserIds.count,
            requiresPartner: true,
            splitMode: formState.splitMode,
            participantUserIds: [myUserId] + Array(formState.selectedPartnerUserIds),
            participantPercentages: formState.participantPercentages,
            participantAmountTexts: formState.participantAmountTexts
        )
    }

    private var participantExactAmountMinors: [UUID: Int] {
        formState.participantAmountTexts.compactMapValues { Money(majorString: $0, currencyCode: expense.currency)?.amountMinor }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
