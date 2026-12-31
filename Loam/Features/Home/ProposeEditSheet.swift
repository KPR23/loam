import SwiftUI

private struct ProposeEditFormState: Equatable {
    var amountText: String
    var category: SpendCategory
    var title: String
    var merchant: String
    var note: String
    var location: ExpenseLocation?
    var spentAt: Date
    var split: ItemSplitDraft
    var message: String

    static func from(expense: ExpenseRecord, myUserId: UUID) -> ProposeEditFormState {
        ProposeEditFormState(
            amountText: MoneyFormatter.editableAmount(from: expense.money),
            category: expense.spendCategory,
            title: expense.title ?? "",
            merchant: expense.merchant ?? "",
            note: expense.note ?? "",
            location: expense.location,
            spentAt: expense.spentAt,
            split: ItemSplitDraft(expense: expense, myUserId: myUserId),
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
    @State private var editedItem: ItemEditorTarget?
    @State private var isSaving = false
    @State private var candidateIds: Set<UUID> = []
    @State private var showsPaywall = false
    @State private var errorMessage: String?

    private var splitPartners: [SplitPartnerOption] {
        let partners = SplitPartnerOption.selectable(for: myUserId, connections: connectionStore.connections, authSession: authSession)
        guard SupabaseConfig.isConfigured else { return partners }
        // The owner can only accept their own friends, besides who is already on the expense.
        let allowed = candidateIds.union(expense.shares.map(\.userId))
        return partners.filter { allowed.contains($0.userId) }
    }

    private var recentSplitPartners: [SplitPartnerOption] {
        SplitPartnerOption.recent(
            available: splitPartners,
            myUserId: myUserId,
            seedingFrom: expenseStore.expenses
        )
    }

    private var participants: [ItemParticipant] {
        ItemParticipant.list(
            formState.split.participants(myUserId: myUserId, creatorId: expense.createdBy),
            myUserId: myUserId,
            partners: splitPartners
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
                        .listCardRow()
                }

                Section {
                    FieldTileStack {
                        FloatingLabelField(title: "Title", text: $formState.title, prompt: ExpenseName.trimmed(formState.merchant))
                            .textInputAutocapitalization(.sentences)

                        FloatingLabelField(title: "Merchant", text: $formState.merchant)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()

                        FieldTilePair {
                            FloatingLabelField(title: "Amount", label: "Amount (\(expense.currency))", text: $formState.amountText.sanitizingAmountInput)
                                .keyboardType(.decimalPad)
                                .monospacedDigit()
                                .selectsAllOnFocus()
                            DateFieldTile(title: "Date", date: $formState.spentAt)
                        }

                        // Only the creator's categories can file their expense, so offer the built-in ones and the current one.
                        ExpenseCategoryPicker(
                            category: $formState.category,
                            style: .field,
                            options: ExpenseCategory.allCases.map(SpendCategory.builtIn) + [expense.spendCategory].filter { $0.customCategory != nil }
                        )

                        FloatingLabelField(title: "Note", label: "Note (optional)", text: $formState.note, axis: .vertical)
                            .lineLimit(1...4)
                    }
                }

                if FeatureFlags.places {
                    Section {
                        ExpenseLocationPicker(location: $formState.location)
                            .formCardRow()
                    }
                }

                SplitPeopleSections(
                    myUserId: myUserId,
                    availablePartners: splitPartners,
                    recentPartners: recentSplitPartners,
                    keptPartnerIds: Set(expense.shares.map(\.userId)).subtracting([myUserId]),
                    requiresPartner: true,
                    allowsAddingFriends: false,
                    selectedPartnerUserIds: $formState.split.partnerIds,
                    showsPaywall: $showsPaywall,
                    showsAddFriend: .constant(false)
                )

                if formState.split.isSplit {
                    Section {
                        PaidByRow(draft: $formState.split, myUserId: myUserId, creatorId: expense.createdBy, partners: splitPartners)
                    }
                }

                ExpenseItemsSection(
                    totalMinor: amountMinor,
                    currencyCode: expense.currency,
                    myUserId: myUserId,
                    creatorId: expense.createdBy,
                    participants: participants,
                    draft: $formState.split,
                    editedItem: $editedItem
                )

                Section {
                    FieldTileStack(startsGroup: true) {
                        FloatingLabelField(
                            title: "Message to owner",
                            text: $formState.message,
                            prompt: String(localized: "Optional note explaining your changes"),
                            axis: .vertical
                        )
                        .lineLimit(2...4)
                    }
                }
            }
            .listSectionSpacing(FieldTileMetrics.spacing)
            .keepsFieldsClearOfKeyboardButton()
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .task { await connectionStore.refresh(userId: myUserId) }
            .task { candidateIds = await connectionStore.expenseCandidates(expenseId: expense.id) }
            .splitPeopleSheets(
                allowsAddingFriends: false,
                selectedPartnerUserIds: $formState.split.partnerIds,
                showsPaywall: $showsPaywall,
                showsAddFriend: .constant(false)
            )
            .itemEditor($editedItem, draft: $formState.split, totalMinor: amountMinor, currencyCode: expense.currency, participants: participants)
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle("Suggest changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { LoamFeedback.tap(); dismiss() }
                        .tint(HomeTheme.text)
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

        let shares = formState.split.shares(totalMinor: amountMinor, myUserId: myUserId, creatorId: expense.createdBy)

        isSaving = true
        defer { isSaving = false }

        do {
            let proposal = ExpenseEditProposal(
                expenseId: expense.id,
                proposedBy: myUserId,
                baseVersion: expense.version ?? 1,
                amountMinor: amountMinor,
                category: formState.category.builtInCategory,
                title: ExpenseName.trimmed(formState.title),
                merchant: ExpenseName.trimmed(formState.merchant),
                note: ExpenseName.trimmed(formState.note),
                location: formState.location,
                spentAt: formState.spentAt,
                paidBy: formState.split.payer(myUserId: myUserId),
                shares: shares.map { ExpenseShareRecord(userId: $0.userId, amountMinor: $0.amountMinor) },
                items: formState.split.savedItems(myUserId: myUserId, creatorId: expense.createdBy),
                message: ExpenseName.trimmed(formState.message),
                // Built-in Other on an expense in a custom category moves it out; `.other` alone keeps it.
                clearsCustomCategory: expense.customCategory != nil && formState.category == .builtIn(.other)
            )
            try await expenseStore.proposeEdit(proposal, for: expense, userId: myUserId)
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
        return formState.split.validationError(totalMinor: amountMinor, requiresPartner: true, myUserId: myUserId, creatorId: expense.createdBy)
    }

    private var amountMinor: Int {
        Money(majorString: formState.amountText, currencyCode: expense.currency)?.amountMinor ?? 0
    }
}
