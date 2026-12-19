import SwiftUI

struct SplitExpenseSheet: View {
    let expense: ExpenseRecord
    let myUserId: UUID

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ItemSplitDraft
    @State private var editingItem: ReceiptEditorRequest?
    @State private var isSaving = false
    @State private var expandedPeople = false
    @State private var showsPaywall = false
    @State private var showsPlaceholderPrompt = false
    @State private var errorMessage: String?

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

    private var participants: [ItemParticipant] {
        ItemParticipant.list(draft.participants(myUserId: myUserId), myUserId: myUserId, partners: splitPartners)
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
        _expandedPeople = State(initialValue: !expense.isShared)
        _draft = State(initialValue: ItemSplitDraft(expense: expense, myUserId: myUserId))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let note = expense.note, !note.isEmpty {
                    Section {
                        LabeledContent("Note") {
                            Text(note)
                        }
                    }
                    .listRowBackground(HomeTheme.surface)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(expense.displayTitle).font(.system(.title2, design: .rounded).bold())
                            Text(MoneyFormatter.string(from: expense.money)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            expandedPeople.toggle()
                        } label: {
                            Label(expandedPeople ? "Done" : "People", systemImage: expandedPeople ? "checkmark" : "person.2")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))

                if expandedPeople || !draft.isSplit {
                    SplitExpenseSection(
                        myUserId: myUserId,
                        myDisplayName: authSession.displayName ?? String(localized: "You"),
                        availablePartners: splitPartners,
                        recentPartners: recentSplitPartners,
                        requiresPartner: true,
                        onRequiresPro: { showsPaywall = true },
                        showsPlaceholderPrompt: $showsPlaceholderPrompt,
                        selectedPartnerUserIds: $draft.partnerIds,
                        paidByUserId: Binding(
                            get: { draft.payer(myUserId: myUserId) },
                            set: { draft.paidBy = $0 }
                        )
                    )
                }

                ExpenseItemsSection(
                    totalMinor: expense.amountMinor,
                    currencyCode: expense.currency,
                    myUserId: myUserId,
                    participants: participants,
                    draft: $draft,
                    editing: $editingItem
                )

                if draft.isSplit, validationError == nil {
                    let before = expense.acceptedShareMinor(for: myUserId)
                    let after = draft.shares(totalMinor: expense.amountMinor, myUserId: myUserId)
                        .first { $0.userId == myUserId }?.amountMinor ?? 0
                    if before != after {
                        Section {
                            LabeledContent("Your share") {
                                Text("\(formatted(before)) → \(formatted(after))").fontWeight(.semibold)
                            }
                        } footer: {
                            let delta = formatted(abs(before - after))
                            if after < before {
                                Text("Your spending will decrease by \(delta).")
                            } else {
                                Text("Your spending will increase by \(delta).")
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .readableContentWidth(AdaptiveLayout.formColumnWidth)
            .background(HomeTheme.background.ignoresSafeArea())
            .task { await connectionStore.refresh(userId: myUserId) }
            .proPaywall(isPresented: $showsPaywall, source: "split_expense")
            .placeholderFriendPrompt(isPresented: $showsPlaceholderPrompt) { friend in
                draft.partnerIds.insert(friend.userId)
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .sheet(item: $editingItem) { $0.editor }
            .navigationTitle(expense.isShared ? "Edit split" : "Split expense")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { LoamFeedback.tap(); dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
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

    private func formatted(_ minor: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: minor, currencyCode: expense.currency))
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
            try await expenseStore.applySplit(
                to: expense.id,
                userId: myUserId,
                splitMode: .equal,
                paidBy: draft.payer(myUserId: myUserId),
                partnerUserIds: draft.partnerIds.sorted { $0.uuidString < $1.uuidString },
                calculatedShares: draft.shares(totalMinor: expense.amountMinor, myUserId: myUserId),
                items: draft.savedItems(myUserId: myUserId),
                undoable: true
            )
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
