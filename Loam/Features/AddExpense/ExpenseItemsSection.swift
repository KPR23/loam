import SwiftUI

/// Someone an item can be assigned to.
struct ItemParticipant: Identifiable, Hashable {
    let userId: UUID
    let name: String

    var id: UUID { userId }

    /// `userIds` named for the form: "You" for the person filling it in, then the names the partner list has.
    static func list(_ userIds: [UUID], myUserId: UUID, partners: [SplitPartnerOption]) -> [ItemParticipant] {
        userIds.map { userId in
            if userId == myUserId { return ItemParticipant(userId: userId, name: String(localized: "You")) }
            let name = partners.first(where: { $0.userId == userId })?.displayName ?? SplitPartnerOption.displayName(for: userId)
            return ItemParticipant(userId: userId, name: name)
        }
    }
}

/// The items an expense was made of, and who had what: an "Add item" row, one row per item and a
/// last row for what no item covers. Every row is split equally among the people picked on it, and
/// by default among everyone.
struct ExpenseItemsSection: View {
    let totalMinor: Int
    let currencyCode: String
    let myUserId: UUID
    /// The expense's creator, who hands out cents that don't divide first. Defaults to `myUserId`.
    var creatorId: UUID?
    /// Everyone in the expense, in the order `ItemSplitDraft.participants` gives.
    let participants: [ItemParticipant]
    @Binding var draft: ItemSplitDraft
    /// Where a scanned receipt's items go. Without it the section has no scan row.
    var onScanned: ((ParsedReceipt) -> Void)?
    var onScanFailure: (String) -> Void = { _ in }
    var isScanning: Binding<Bool> = .constant(false)
    var scanTask: Binding<Task<Void, Never>?> = .constant(nil)
    /// Who read the last scanned receipt. Only Dev and RC builds pass it, so it isn't translated.
    var scanNote: String?

    static let scrollId = "expense-items"

    @FocusState private var focusedItem: UUID?

    private var participantIds: [UUID] { participants.map(\.userId) }
    private var canAssign: Bool { participants.count > 1 }
    private var unlistedMinor: Int { draft.unlistedMinor(totalMinor: totalMinor) }
    private var overTotal: Bool { totalMinor > 0 && unlistedMinor < 0 }
    /// Nothing is left for the row to hold once the items cover the whole amount. A remainder with its own
    /// percentages stays, since those still have to total 100.
    private var showsUnlistedRow: Bool {
        !(totalMinor > 0 && !draft.items.isEmpty && unlistedMinor == 0 && draft.unlistedPercentages == nil)
    }

    var body: some View {
        if canAssign {
            Section {
                Picker("Split by", selection: modeBinding) {
                    Text("Items").tag(ItemSplitDraft.Mode.items)
                    Text("Amounts").tag(ItemSplitDraft.Mode.amounts)
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        if draft.mode == .amounts, canAssign {
            amountsSection
        } else {
            itemsSections
        }
    }

    private var modeBinding: Binding<ItemSplitDraft.Mode> {
        Binding(
            get: { draft.mode },
            set: { mode in
                LoamFeedback.selection()
                draft.setMode(mode, totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId)
            }
        )
    }

    // MARK: - Amounts

    /// A figure per person, for when the bill isn't worth listing: it has to add up to the total.
    @ViewBuilder
    private var amountsSection: some View {
        let entered = participantIds.reduce(0) { $0 + (draft.exactAmounts[$1] ?? 0) }
        Section {
            ForEach(participants) { person in
                AmountRow(
                    person: person,
                    currencyCode: currencyCode,
                    minor: Binding(
                        get: { draft.exactAmounts[person.userId] },
                        set: { draft.exactAmounts[person.userId] = $0 }
                    )
                )
            }
        } header: {
            Text("Amounts")
        } footer: {
            if totalMinor > 0, entered != totalMinor {
                if entered > totalMinor {
                    Text("\(format(entered - totalMinor)) over the total")
                        .foregroundStyle(.red)
                } else {
                    Text("\(format(totalMinor - entered)) left to assign")
                        .foregroundStyle(.red)
                }
            } else {
                Text("Write what each person owes. The amounts have to add up to the expense total.")
            }
        }
        .listRowBackground(HomeTheme.surface)
    }

    @ViewBuilder
    private var itemsSections: some View {
        Section {
            Button(action: addItem) {
                Label("Add item", systemImage: "plus.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
            .disabled(draft.items.count >= ItemSplitDraft.maxItems)

            if let onScanned, draft.items.count < ItemSplitDraft.maxItems {
                ReceiptScanMenu(onScanned: onScanned, onFailure: onScanFailure, isReading: isScanning, task: scanTask) {
                    Label("Scan receipt", systemImage: "doc.text.viewfinder")
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            ForEach($draft.items) { $item in
                ExpenseItemRow(
                    number: (draft.items.firstIndex { $0.id == item.id } ?? 0) + 1,
                    item: $item,
                    currencyCode: currencyCode,
                    participants: participants,
                    focus: $focusedItem,
                    onToggle: { draft.toggleItem(item.id, userId: $0, participants: participantIds) },
                    onEveryone: { draft.assignItemToEveryone(item.id) }
                )
            }
            .onDelete { offsets in
                LoamFeedback.tap()
                draft.items.remove(atOffsets: offsets)
            }

            if showsUnlistedRow {
                unlistedRow
            }
        } header: {
            Text("Items")
        } footer: {
            // One view, so the note sits under the hint instead of being dropped.
            VStack(alignment: .leading, spacing: 6) {
                footer
                if let scanNote {
                    Text(verbatim: scanNote)
                }
            }
        }
        .listRowBackground(HomeTheme.surface)
        .id(Self.scrollId)

        if draft.isSplit, totalMinor > 0, !overTotal, draft.unlistedPercentages == nil || percentagesValid {
            Section("Per person") {
                ForEach(shares, id: \.userId) { share in
                    HStack(spacing: 10) {
                        AvatarView(userId: share.userId, size: 26, name: name(of: share.userId))
                        Text(name(of: share.userId))
                        Spacer()
                        Text(format(share.amountMinor))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .listRowBackground(HomeTheme.surface)
        }
    }

    // MARK: - Rows

    /// What no item covers. It is split like any item, so a bill with nothing listed is just this row.
    private var unlistedRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Unlisted")
                Spacer()
                Text(format(max(0, unlistedMinor)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if canAssign, draft.unlistedPercentages != nil {
                percentageFields
            } else if canAssign {
                AssigneeChips(
                    participants: participants,
                    assignees: draft.unlistedAssignees,
                    keepsCustomSplit: draft.keepsCustomSplit(myUserId: myUserId, creatorId: creatorId),
                    onEveryone: { draft.assignUnlistedToEveryone() },
                    onToggle: { draft.toggleUnlisted(userId: $0, participants: participantIds) }
                )
            }
            if canAssign, unlistedMinor > 0 {
                Toggle("Split by percentage", isOn: Binding(
                    get: { draft.unlistedPercentages != nil },
                    set: { draft.setUnlistedPercentages($0, myUserId: myUserId, creatorId: creatorId) }
                ))
                .font(.subheadline)
                .tint(HomeTheme.accentFill)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .contain)
    }

    private var percentagesValid: Bool {
        let values = participantIds.compactMap { draft.unlistedPercentages?[$0] }
        return values.count == participantIds.count && values.reduce(0, +) == 100
    }

    /// A whole percentage per person, which has to come to 100.
    private var percentageFields: some View {
        VStack(spacing: 8) {
            ForEach(participants) { person in
                PercentageRow(
                    person: person,
                    percentage: Binding(
                        get: { draft.unlistedPercentages?[person.userId] },
                        set: { draft.setUnlistedPercentage($0, for: person.userId, among: participantIds) }
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if overTotal {
            Text("The items add up to more than the expense total.")
                .foregroundStyle(.red)
        } else if draft.unlistedPercentages != nil, !percentagesValid {
            Text("Percentage shares must total 100%.")
                .foregroundStyle(.red)
        } else if canAssign {
            if showsUnlistedRow, draft.keepsCustomSplit(myUserId: myUserId, creatorId: creatorId) {
                Text("This expense keeps the uneven split it was saved with. Pick people to change it.")
            } else {
                Text("Everyone shares an item equally. Tap people to share it with just them.")
            }
        } else {
            Text("Add people to split items between them. Items add up to the total; Unlisted is what's left.")
        }
    }

    // MARK: - Helpers

    private var shares: [SplitCalculator.Share] {
        draft.shares(totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId)
    }

    private func name(of userId: UUID) -> String {
        participants.first(where: { $0.userId == userId })?.name ?? String(localized: "Someone")
    }

    private func format(_ minor: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: minor, currencyCode: currencyCode))
    }

    private func addItem() {
        LoamFeedback.tap()
        let item = ExpenseItemRecord(name: "", amountMinor: 0)
        draft.items.append(item)
        focusedItem = item.id
    }
}

/// What one person owes, typed as an amount.
private struct AmountRow: View {
    let person: ItemParticipant
    let currencyCode: String
    @Binding var minor: Int?

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(person: ItemParticipant, currencyCode: String, minor: Binding<Int?>) {
        self.person = person
        self.currencyCode = currencyCode
        _minor = minor
        _text = State(initialValue: minor.wrappedValue.map {
            MoneyFormatter.editableAmount(from: Money(amountMinor: $0, currencyCode: currencyCode))
        } ?? "")
    }

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(userId: person.userId, size: 26, name: person.name)
            Text(person.name)
            Spacer()
            TextField("0,00", text: Binding(
                get: { text },
                set: { newValue in
                    text = Money.sanitizeTypingInput(newValue)
                    minor = Money(majorString: text, currencyCode: currencyCode)?.amountMinor
                }
            ))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isFocused)
            .selectsAllOnFocus()
            .frame(maxWidth: 110)
            Text(currencyCode).foregroundStyle(.secondary)
        }
        .tapsToFocus($isFocused)
    }
}

/// What share of the unlisted amount one person pays, as a whole percentage.
private struct PercentageRow: View {
    let person: ItemParticipant
    @Binding var percentage: Int?

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(userId: person.userId, size: 26, name: person.name)
            Text(person.name)
            Spacer()
            TextField("0", text: Binding(
                get: { percentage.map(String.init) ?? "" },
                // Three digits cover 0...100, and a longer run would overflow `Int` and clear the field.
                set: { text in percentage = Int(text.filter(\.isNumber).prefix(3)).map { min($0, 100) } }
            ))
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isFocused)
            .selectsAllOnFocus()
            .frame(maxWidth: 60)
            Text("%").foregroundStyle(.secondary)
        }
        .tapsToFocus($isFocused)
    }
}

/// One item: its name and amount, and who shares it.
private struct ExpenseItemRow: View {
    let number: Int
    @Binding var item: ExpenseItemRecord
    let currencyCode: String
    let participants: [ItemParticipant]
    var focus: FocusState<UUID?>.Binding
    let onToggle: (UUID) -> Void
    let onEveryone: () -> Void

    @State private var amountText: String
    @FocusState private var amountFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Room for two digits, so the names line up from the first item to the last.
    @ScaledMetric(relativeTo: .subheadline) private var numberWidth = 20

    init(
        number: Int,
        item: Binding<ExpenseItemRecord>,
        currencyCode: String,
        participants: [ItemParticipant],
        focus: FocusState<UUID?>.Binding,
        onToggle: @escaping (UUID) -> Void,
        onEveryone: @escaping () -> Void
    ) {
        self.number = number
        _item = item
        self.currencyCode = currencyCode
        self.participants = participants
        self.focus = focus
        self.onToggle = onToggle
        self.onEveryone = onEveryone
        let minor = item.wrappedValue.amountMinor
        _amountText = State(initialValue: minor > 0
            ? MoneyFormatter.editableAmount(from: Money(amountMinor: minor, currencyCode: currencyCode))
            : "")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: numberWidth, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                // At accessibility text sizes a line of its own keeps both readable.
                let fields = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 12))
                fields {
                    TextField("Item", text: $item.name)
                        .textInputAutocapitalization(.sentences)
                        .focused(focus, equals: item.id)
                        .submitLabel(.next)
                    HStack(spacing: 12) {
                        TextField("0,00", text: amountBinding)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($amountFocused)
                            .selectsAllOnFocus()
                            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 84)
                        Text(currencyCode)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .tapsToFocus($amountFocused)
                }
                if participants.count > 1 {
                    AssigneeChips(
                        participants: participants,
                        assignees: item.assigneeIds,
                        keepsCustomSplit: false,
                        onEveryone: onEveryone,
                        onToggle: onToggle
                    )
                }
            }
        }
        .padding(.vertical, 2)
        // Without this the line under the row starts at its first Text.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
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

/// An "everyone" chip and one avatar per person. Everyone is the default; tapping a person makes
/// the item theirs alone, and tapping more people shares it between them.
struct AssigneeChips: View {
    let participants: [ItemParticipant]
    /// Nil for everyone.
    let assignees: [UUID]?
    /// The remainder keeps a split saved before items existed, so no chip says who has it.
    let keepsCustomSplit: Bool
    let onEveryone: () -> Void
    let onToggle: (UUID) -> Void

    private var everyoneSelected: Bool { assignees == nil && !keepsCustomSplit }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    LoamFeedback.selection()
                    onEveryone()
                } label: {
                    Label("Everyone", systemImage: "person.2.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .foregroundStyle(everyoneSelected ? Color.white : Color.secondary)
                        .background(everyoneSelected ? HomeTheme.accentFill : HomeTheme.tileEmpty, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(everyoneSelected ? .isSelected : [])

                ForEach(participants) { person in
                    let isSelected = isAssigned(person.userId)
                    Button {
                        LoamFeedback.selection()
                        onToggle(person.userId)
                    } label: {
                        AvatarView(userId: person.userId, size: 32, name: person.name)
                            .opacity(isSelected ? 1 : 0.35)
                            .overlay {
                                Circle().strokeBorder(HomeTheme.accentFill, lineWidth: isSelected && assignees != nil ? 2.5 : 0)
                            }
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(person.name)
                    .accessibilityAddTraits(isSelected && assignees != nil ? .isSelected : [])
                }
            }
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    private func isAssigned(_ userId: UUID) -> Bool {
        guard let assignees else { return !keepsCustomSplit }
        return assignees.contains(userId)
    }
}
