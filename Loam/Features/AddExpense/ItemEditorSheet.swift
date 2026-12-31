import SwiftUI

/// What the item sheet opens: a new item, one of the expense's items, or what no item covers.
enum ItemEditorTarget: Identifiable {
    case new
    case item(ExpenseItemRecord)
    case rest

    var id: String {
        switch self {
        case .new: "new"
        case let .item(item): item.id.uuidString
        case .rest: "rest"
        }
    }
}

/// One item on its own: what it is, how much it was and who had it. The rest only has who shares it.
/// Everyone is the default; tapping a person makes the item theirs alone, and tapping more people
/// shares it between them.
private struct ItemEditorSheet: View {
    let target: ItemEditorTarget
    let restMinor: Int
    let currencyCode: String
    let participants: [ItemParticipant]
    let onSave: (ExpenseItemRecord) -> Void
    let onRemove: () -> Void

    @State private var item: ExpenseItemRecord
    @State private var amountText: String
    @State private var amountFocusRequests = 0
    /// State like `item`: the sheet is initialized again while open, and a new record would get another id.
    @State private var original: ExpenseItemRecord
    @Environment(\.dismiss) private var dismiss

    init(
        target: ItemEditorTarget,
        restMinor: Int,
        restAssignees: [UUID]?,
        currencyCode: String,
        participants: [ItemParticipant],
        onSave: @escaping (ExpenseItemRecord) -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.target = target
        self.restMinor = restMinor
        self.currencyCode = currencyCode
        self.participants = participants
        self.onSave = onSave
        self.onRemove = onRemove
        let opened = switch target {
        case .new: ExpenseItemRecord(name: "", amountMinor: 0)
        case let .item(item): item
        case .rest: ExpenseItemRecord(name: "", amountMinor: restMinor, assigneeIds: restAssignees)
        }
        _original = State(initialValue: opened)
        _item = State(initialValue: opened)
        _amountText = State(initialValue: opened.amountMinor > 0
            ? MoneyFormatter.editableAmount(from: Money(amountMinor: opened.amountMinor, currencyCode: currencyCode))
            : "")
    }

    private var isRest: Bool { if case .rest = target { true } else { false } }
    private var isNew: Bool { if case .new = target { true } else { false } }

    private var title: LocalizedStringKey {
        switch target {
        case .new: "New item"
        case .item: "Edit item"
        case .rest: "The rest"
        }
    }

    private var participantIds: [UUID] { participants.map(\.userId) }
    /// Nil for everyone, also when someone who had it has left the expense.
    private var picked: [UUID]? { ItemSplit.normalized(item.assigneeIds, participants: participantIds) }

    private var canSave: Bool {
        isRest || (item.amountMinor > 0 && !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !isRest {
                    Section {
                        FieldTileStack(endsGroup: true) {
                            FloatingLabelField(title: "Item", text: $item.name, focusesOnAppear: isNew)
                                .textInputAutocapitalization(.sentences)
                                .submitLabel(.next)
                                .onSubmit { amountFocusRequests += 1 }
                            FloatingLabelField(title: "Amount", label: "Amount (\(currencyCode))", text: amountBinding, focusRequests: amountFocusRequests)
                                .keyboardType(.decimalPad)
                                .monospacedDigit()
                                .selectsAllOnFocus()
                        }
                    }
                }

                if participants.count > 1 { peopleSection }

                if case .item = target {
                    Section {
                        Button {
                            LoamFeedback.tap()
                            onRemove()
                            dismiss()
                        } label: {
                            ListRow("Remove item", symbol: "trash", destructive: true)
                        }
                        .buttonStyle(.plain)
                        .formCardRow(hasMark: true)
                    }
                }
            }
            .listSectionSpacing(FieldTileMetrics.spacing)
            .contentMargins(.top, 8, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .readableContentWidth(AdaptiveLayout.formColumnWidth)
            .background(HomeTheme.background.ignoresSafeArea())
            .keepsFieldsClearOfKeyboardButton()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { LoamFeedback.tap(); dismiss() }
                        .tint(HomeTheme.text)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        LoamFeedback.tap()
                        onSave(item)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
        .interactiveDismissDisabled(item != original)
        .presentationDetents(isRest ? [.medium, .large] : [.large])
        .adaptiveSheetSizing(.form)
    }

    private var peopleSection: some View {
        Section {
            pickRow(Text("Everyone"), mark: ListMark(.icon("person.2.fill")), isPicked: picked == nil) {
                item.assigneeIds = nil
            }
            ForEach(participants) { person in
                pickRow(Text(verbatim: person.name), mark: ListMark(.person(person.userId, name: person.name)), isPicked: picked?.contains(person.userId) == true) {
                    item.assigneeIds = ItemSplitDraft.toggled(item.assigneeIds, userId: person.userId, participants: participantIds)
                }
            }
        } header: {
            Text("Split between")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let perPerson { perPerson }
                if isRest { Text("The rest is what the items don't cover, like a tip.") }
            }
        }
    }

    private func pickRow(_ title: Text, mark: ListMark, isPicked: Bool, onPick: @escaping () -> Void) -> some View {
        Button {
            LoamMotion.animate(onPick)
        } label: {
            ListRow(title, mark: mark) { SelectionCircle(isSelected: isPicked) }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isPicked)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .formCardRow(hasMark: true)
    }

    /// What it comes to for each of the people sharing it.
    private var perPerson: Text? {
        let count = picked?.count ?? participants.count
        guard count > 1, item.amountMinor >= count else { return nil }
        let each = MoneyFormatter.string(from: Money(amountMinor: item.amountMinor / count, currencyCode: currencyCode))
        return item.amountMinor.isMultiple(of: count) ? Text("\(each) per person") : Text("About \(each) per person")
    }

    private var amountBinding: Binding<String> {
        Binding(
            get: { amountText },
            set: { newValue in
                amountText = Money.sanitizeTypingInput(newValue)
                item.amountMinor = Money(majorString: amountText, currencyCode: currencyCode)?.amountMinor ?? 0
            }
        )
    }
}

extension View {
    /// Shows the item an `ExpenseItemsSection` of this form asks to open.
    func itemEditor(
        _ target: Binding<ItemEditorTarget?>,
        draft: Binding<ItemSplitDraft>,
        totalMinor: Int,
        currencyCode: String,
        participants: [ItemParticipant]
    ) -> some View {
        sheet(item: target) { opened in
            ItemEditorSheet(
                target: opened,
                restMinor: draft.wrappedValue.unlistedMinor(totalMinor: totalMinor),
                restAssignees: draft.wrappedValue.unlistedAssignees,
                currencyCode: currencyCode,
                participants: participants
            ) { item in
                LoamMotion.animate {
                    if case .rest = opened { draft.wrappedValue.unlistedAssignees = item.assigneeIds } else { draft.wrappedValue.saveItem(item) }
                }
            } onRemove: {
                guard case let .item(item) = opened, let index = draft.wrappedValue.items.firstIndex(where: { $0.id == item.id }) else { return }
                LoamMotion.animate { draft.wrappedValue.removeItems(atOffsets: IndexSet(integer: index)) }
            }
        }
    }
}
