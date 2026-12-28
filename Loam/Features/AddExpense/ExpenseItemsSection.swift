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

/// How an expense is split: equally, by percentage, by amount or by items. Only `.items` shows the items,
/// where every row, and the rest no item covers, is split equally among the people picked on it.
/// Without anyone to split with there is nothing to choose, so it is just the items.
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
    private var showsScanRow: Bool { onScanned != nil && draft.items.count < ItemSplitDraft.maxItems }
    /// The rest needs items to be the rest of, and something left over.
    private var showsRestRow: Bool { !draft.items.isEmpty && unlistedMinor > 0 }

    var body: some View {
        if canAssign {
            Section {
                Picker("Split by", selection: modeBinding) {
                    ForEach(ItemSplitDraft.Mode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } footer: {
                if draft.losesItemsOnSave {
                    Label("Your items won't be saved with this split. Switch back to Items to keep them.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch draft.mode {
            case .equal: equalSection
            case .percentages: percentagesSection
            case .amounts: amountsSection
            case .items: itemsSection
            }
            if showsPerPerson { perPersonSection }
        } else {
            itemsSection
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

    // MARK: - Equally

    /// Everyone in the expense with what they pay. Tapping someone takes them out of the split.
    private var equalSection: some View {
        let sharing = Set(draft.equalSharers(among: participantIds))
        let amounts = Dictionary(uniqueKeysWithValues: shares.map { ($0.userId, $0.amountMinor) })
        return Section {
            ForEach(participants) { person in
                let isSharing = sharing.contains(person.userId)
                Button {
                    LoamFeedback.selection()
                    draft.toggleEqual(userId: person.userId, participants: participantIds)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isSharing ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSharing ? Color.accentColor : Color.secondary.opacity(0.55))
                            .accessibilityHidden(true)
                        AvatarView(userId: person.userId, size: 26, name: person.name)
                        Text(person.name)
                            .foregroundStyle(isSharing ? .primary : .secondary)
                        Spacer()
                        Text(format(amounts[person.userId] ?? 0))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSharing ? .isSelected : [])
                .cardRow(isFirst: person.id == participants.first?.id, isLast: person.id == participants.last?.id)
            }
        } header: {
            Text("Per person")
        } footer: {
            Text("Tap someone to leave them out. Use Items when everyone had something different.")
        }
    }

    // MARK: - Percent

    /// A whole percentage of the amount per person, which has to come to 100.
    private var percentagesSection: some View {
        Section {
            ForEach(participants) { person in
                PercentageRow(
                    person: person,
                    percentage: Binding(
                        get: { draft.percentages[person.userId] },
                        set: { draft.setPercentage($0, for: person.userId, among: participantIds) }
                    )
                )
                .cardRow(isFirst: person.id == participants.first?.id, isLast: person.id == participants.last?.id)
            }
        } header: {
            Text("Percent")
        } footer: {
            if draft.completePercentages(participants: participantIds) == nil {
                Text("Percentage shares must total 100%.")
                    .foregroundStyle(.red)
            }
        }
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
                .cardRow(isFirst: person.id == participants.first?.id, isLast: person.id == participants.last?.id)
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
    }

    // MARK: - Items

    private var itemsSection: some View {
        Section {
            ForEach($draft.items) { $item in
                ExpenseItemRow(
                    item: $item,
                    currencyCode: currencyCode,
                    participants: participants,
                    focus: $focusedItem,
                    onToggle: { draft.toggleItem(item.id, userId: $0, participants: participantIds) },
                    onEveryone: { draft.assignItemToEveryone(item.id) }
                )
                .cardRow(isFirst: item.id == draft.items.first?.id, isLast: false)
            }
            .onDelete { offsets in
                LoamFeedback.tap()
                draft.removeItems(atOffsets: offsets)
            }

            Button(action: addItem) {
                Label("Add item", systemImage: "plus.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
            .disabled(draft.items.count >= ItemSplitDraft.maxItems)
            .cardRow(isFirst: draft.items.isEmpty, isLast: !showsScanRow && !showsRestRow)

            if let onScanned, showsScanRow {
                ReceiptScanMenu(onScanned: onScanned, onFailure: onScanFailure, isReading: isScanning, task: scanTask) {
                    Label("Scan receipt", systemImage: "doc.text.viewfinder")
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .cardRow(isFirst: false, isLast: !showsRestRow)
            }

            if showsRestRow {
                restRow
                    .cardRow(isFirst: false)
            }
        } header: {
            Text(canAssign ? "Who had what?" : "Items")
        } footer: {
            // One view, so the note sits under the hint instead of being dropped.
            VStack(alignment: .leading, spacing: 6) {
                itemsFooter
                if let scanNote {
                    Text(verbatim: scanNote)
                }
            }
        }
        .id(Self.scrollId)
    }

    /// What no item covers, split like any item.
    private var restRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("The rest")
                Spacer()
                Text(format(unlistedMinor))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if canAssign {
                AssigneeChips(
                    participants: participants,
                    assignees: draft.unlistedAssignees,
                    amountMinor: unlistedMinor,
                    currencyCode: currencyCode,
                    onEveryone: { draft.assignUnlistedToEveryone() },
                    onToggle: { draft.toggleUnlisted(userId: $0, participants: participantIds) }
                )
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var itemsFooter: some View {
        if overTotal {
            Text("The items add up to more than the expense total.")
                .foregroundStyle(.red)
        } else if showsRestRow {
            Text("The rest is what the items don't cover, like a tip.")
        } else if !canAssign {
            Text("Add people to split the items between them.")
        } else if draft.items.isEmpty {
            Text("Add what's on the receipt, then pick who had each item.")
        }
    }

    // MARK: - Per person

    /// Equal and amounts rows already say what everyone pays, so the summary is for the other two.
    private var showsPerPerson: Bool {
        guard totalMinor > 0 else { return false }
        switch draft.mode {
        case .equal, .amounts: return false
        case .percentages: return draft.completePercentages(participants: participantIds) != nil
        case .items: return !overTotal
        }
    }

    private var perPersonSection: some View {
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
                .cardRow(isFirst: share.userId == shares.first?.userId, isLast: share.userId == shares.last?.userId)
            }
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
        focusedItem = draft.addItem()
    }
}

private extension ItemSplitDraft.Mode {
    var title: LocalizedStringKey {
        switch self {
        case .equal: "Equally"
        case .percentages: "Percent"
        case .amounts: "Amounts"
        case .items: "Items"
        }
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

/// What share of the amount one person pays, as a whole percentage.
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
    @Binding var item: ExpenseItemRecord
    let currencyCode: String
    let participants: [ItemParticipant]
    var focus: FocusState<UUID?>.Binding
    let onToggle: (UUID) -> Void
    let onEveryone: () -> Void

    @State private var amountText: String
    @FocusState private var amountFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        item: Binding<ExpenseItemRecord>,
        currencyCode: String,
        participants: [ItemParticipant],
        focus: FocusState<UUID?>.Binding,
        onToggle: @escaping (UUID) -> Void,
        onEveryone: @escaping () -> Void
    ) {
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
                    .onSubmit { amountFocused = true }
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
                    amountMinor: item.amountMinor,
                    currencyCode: currencyCode,
                    onEveryone: onEveryone,
                    onToggle: onToggle
                )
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

/// An "everyone" chip and one per person, only the picked ones filled, and what it comes to under them.
/// Everyone is the default; tapping a person makes the item theirs alone, and tapping more people
/// shares it between them.
struct AssigneeChips: View {
    let participants: [ItemParticipant]
    /// Nil for everyone.
    let assignees: [UUID]?
    let amountMinor: Int
    let currencyCode: String
    let onEveryone: () -> Void
    let onToggle: (UUID) -> Void

    /// Who it is split among, by the same rule the shares use.
    private var sharing: [ItemParticipant] {
        let ids = Set(ItemSplit.assigned(assignees, among: participants.map(\.userId)))
        return participants.filter { ids.contains($0.userId) }
    }

    private var isEveryone: Bool { sharing.count == participants.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(isSelected: isEveryone, action: onEveryone) {
                        Text("Everyone")
                            .padding(.leading, 6)
                    }
                    ForEach(participants) { person in
                        chip(isSelected: !isEveryone && sharing.contains(person)) {
                            onToggle(person.userId)
                        } label: {
                            AvatarView(userId: person.userId, size: 24, name: person.name)
                                .accessibilityHidden(true)
                            Text(person.name)
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollClipDisabled()

            if amountMinor >= sharing.count {
                caption
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func chip(isSelected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button {
            LoamFeedback.selection()
            action()
        } label: {
            HStack(spacing: 6, content: label)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.leading, 5)
                .padding(.trailing, 11)
                .frame(minHeight: 34)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .background(isSelected ? HomeTheme.accentFill : HomeTheme.tileEmpty, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var caption: some View {
        if sharing.count > 1 {
            let each = MoneyFormatter.string(from: Money(amountMinor: amountMinor / sharing.count, currencyCode: currencyCode))
            if amountMinor.isMultiple(of: sharing.count) {
                Text("\(each) per person")
            } else {
                Text("About \(each) per person")
            }
        } else if let person = sharing.first {
            Text("Only: \(person.name)")
        }
    }
}
