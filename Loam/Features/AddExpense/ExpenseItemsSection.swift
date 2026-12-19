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
    @Binding var editing: ReceiptEditorRequest?
    /// Where a scanned receipt's items go. Without it the section has no scan row.
    var onScanned: ((ParsedReceipt) -> Void)?
    var onScanFailure: (String) -> Void = { _ in }
    var isScanning: Binding<Bool> = .constant(false)
    var scanTask: Binding<Task<Void, Never>?> = .constant(nil)
    /// Who read the last scanned receipt. Only Dev and RC builds pass it, so it isn't translated.
    var scanNote: String?

    static let scrollId = "expense-items"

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
        if draft.isSplit, totalMinor > 0, !overTotal, draft.unlistedPercentages == nil || percentagesValid {
            splitPreview
        }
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

            ForEach(draft.items) { item in
                Button { edit(item) } label: {
                    itemLabel(item)
                }
                .buttonStyle(.plain)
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
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
        .id(Self.scrollId)
    }

    private func edit(_ item: ExpenseItemRecord) {
        editing = ReceiptEditorRequest(item: item, draft: $draft, participants: participants,
                                       total: totalMinor, currency: currencyCode,
                                       userId: myUserId, creator: creatorId)
    }

    private func itemLabel(_ item: ExpenseItemRecord) -> some View {
        let ids = ItemSplit.assigned(item.assigneeIds, among: participantIds)
        let labels = ids.map { name(of: $0) }
        let number = (draft.items.firstIndex { $0.id == item.id } ?? 0) + 1
        return HStack(spacing: 10) {
            Text(number, format: .number)
                .font(.caption.bold()).foregroundStyle(HomeTheme.accent)
                .frame(minWidth: 26, minHeight: 26)
                .background(HomeTheme.accent.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name.isEmpty ? String(localized: "Item") : item.name)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                if canAssign {
                    Text(ids.count == participants.count ? String(localized: "Everyone") : labels.formatted(.list(type: .and)))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if canAssign {
                HStack(spacing: -5) {
                    ForEach(ids.prefix(3), id: \.self) { id in
                        AvatarView(userId: id, size: 20)
                    }
                }
            }
            Text(format(item.amountMinor)).fontWeight(.medium).layoutPriority(1)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @Environment(\.dynamicTypeSize) private var type

    private var splitPreview: some View {
        let portions = shares
        let diagram = portions.count <= 5 && type < .xxLarge
        return Section {
            HStack(spacing: 12) {
                if diagram {
                    VStack(alignment: .leading) {
                        Text("Paid by")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(name(of: draft.payer(myUserId: myUserId)))
                            .foregroundStyle(.secondary).font(.subheadline)
                        Text(format(totalMinor)).font(.title3.bold())
                    }.frame(maxWidth: 96, alignment: .leading)
                    BranchDiagram(values: portions.map(\.amountMinor),
                                  colors: portions.map { PersonFlower.color($0.userId) })
                        .frame(height: CGFloat(portions.count) * 52)
                }
                VStack(spacing: 0) {
                    ForEach(portions, id: \.userId) { share in
                        HStack(spacing: 8) {
                            AvatarView(userId: share.userId, size: 26)
                            VStack(alignment: .leading) {
                                Text(name(of: share.userId)).font(.subheadline).foregroundStyle(.secondary)
                                Text(format(share.amountMinor)).font(.headline.bold())
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 52)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: diagram ? 120 : .infinity)
            }
            .fontDesign(.rounded).minimumScaleFactor(0.72)
        } header: {
            Text("Per person")
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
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
                Text("Tap an item to edit its price or who shared it.")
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
        participants.first(where: { $0.userId == userId })?.name ?? String(localized: "Partner")
    }

    private func format(_ minor: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: minor, currencyCode: currencyCode))
    }

    private func addItem() {
        LoamFeedback.tap()
        edit(ExpenseItemRecord(name: "", amountMinor: 0))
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

/// The form presents this sheet. A section inside a lazy list can disappear
/// when the keyboard opens, taking a presentation attached to a row with it.
struct ReceiptEditorRequest: Identifiable {
    let item: ExpenseItemRecord
    @Binding var draft: ItemSplitDraft
    let participants: [ItemParticipant]
    let total: Int
    let currency: String
    let userId: UUID
    let creator: UUID?
    var id: UUID { item.id }

    var editor: some View {
        ReceiptItemEditor(item: item, draft: draft, participants: participants,
                          total: total, currency: currency, userId: userId, creator: creator) { result in
            if let index = draft.items.firstIndex(where: { $0.id == result.id }) {
                draft.items[index] = result
            } else if draft.items.count < ItemSplitDraft.maxItems {
                draft.items.append(result)
            }
        }
    }
}

/// Stage assignments locally. Cancel must leave a scanned row and its metadata intact.
private struct ReceiptItemEditor: View {
    @State var item: ExpenseItemRecord
    let draft: ItemSplitDraft
    let participants: [ItemParticipant]
    let total: Int
    let currency: String
    let userId: UUID
    let creator: UUID?
    let save: (ExpenseItemRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @State private var amount = ""
    @State private var noSelection = false
    @FocusState private var focus: Field?
    private enum Field { case name, amount }

    private var ids: [UUID] { participants.map(\.userId) }
    private var isNew: Bool { !draft.items.contains { $0.id == item.id } }
    private var preview: ItemSplitDraft {
        var copy = draft
        if let index = copy.items.firstIndex(where: { $0.id == item.id }) {
            copy.items[index] = item
        } else {
            copy.items.append(item)
        }
        return copy
    }

    private var remaining: Int { preview.unlistedMinor(totalMinor: total) }

    private func mine(_ split: ItemSplitDraft) -> Int {
        split.shares(totalMinor: total, myUserId: userId, creatorId: creator)
            .first { $0.userId == userId }?.amountMinor ?? 0
    }

    private func money(_ value: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: value, currencyCode: currency))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    fields
                    Divider()
                    if participants.count > 1 {
                        HStack {
                            Text("Who shared it?").font(.headline)
                            Spacer()
                            Button("Everyone") {
                                item.assigneeIds = nil
                                noSelection = false
                                focus = nil
                            }
                        }
                        choices
                    }
                    if noSelection {
                        Text("Select at least one person.").foregroundStyle(.red)
                    } else if total > 0 {
                        if remaining < 0 {
                            Label("\(money(-remaining)) over the total", systemImage: "exclamationmark.circle")
                                .foregroundStyle(.red)
                        } else {
                            LabeledContent("Still unlisted", value: money(remaining))
                            if participants.count > 1 {
                                LabeledContent("Your share") {
                                    Text("\(money(mine(draft))) → \(money(mine(preview)))")
                                        .fontWeight(.semibold).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                .fontDesign(.rounded).padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "Add item" : "Edit item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { SheetCloseButton { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save(item)
                        dismiss()
                    } label: { Label("Save", systemImage: "checkmark") }
                    .disabled(noSelection || item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              item.amountMinor <= 0 || (remaining < 0 && total > 0 && isNew))
                }
            }
        }
        .onAppear {
            if item.amountMinor > 0 {
                amount = MoneyFormatter.editableAmount(from: Money(amountMinor: item.amountMinor, currencyCode: currency))
            }
            if isNew { focus = .name }
        }
        .presentationDetents([.fraction(0.65), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.regularMaterial)
    }

    private var fields: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            TextField("Item", text: $item.name)
                .focused($focus, equals: .name).submitLabel(.next)
                .onSubmit { focus = .amount }
            TextField("0,00", text: $amount)
                .focused($focus, equals: .amount)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .selectsAllOnFocus().frame(maxWidth: 105)
                .onChange(of: amount) { _, value in
                    amount = Money.sanitizeTypingInput(value)
                    item.amountMinor = Money(majorString: amount, currencyCode: currency)?.amountMinor ?? 0
                }
            Text(currency).font(.subheadline).foregroundStyle(.secondary)
        }
        .font(.title3.bold())
    }

    private var choices: some View {
        let selected = noSelection ? [] : ItemSplit.assigned(item.assigneeIds, among: ids)
        let portions = ItemSplit.shares(totalMinor: item.amountMinor, items: [item],
                                        unlistedAssignees: nil, participants: ids, paidBy: draft.payer(myUserId: userId))
        let count = type >= .xxLarge ? 1 : min(3, participants.count)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: count), spacing: 10) {
            ForEach(participants) { person in
                let included = selected.contains(person.id)
                let portion = portions.first { $0.userId == person.id }?.amountMinor ?? 0
                Button {
                    focus = nil
                    LoamFeedback.selection()
                    var chosen = Set(selected)
                    if included { chosen.remove(person.id) }
                    else { chosen.insert(person.id) }
                    noSelection = chosen.isEmpty
                    item.assigneeIds = ItemSplit.normalized(Array(chosen), participants: ids)
                } label: {
                    VStack(spacing: 8) {
                        AvatarView(userId: person.id, size: 44).opacity(included ? 1 : 0.45)
                        Text(person.name).fontWeight(.semibold)
                        Text(included ? money(portion) : String(localized: "Excluded"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 22)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 140)
                    .background(included ? HomeTheme.accent.opacity(0.12) : Color.secondary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 22))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: included ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(included ? HomeTheme.accent : .secondary)
                            .padding(9).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(included ? .isSelected : [])
            }
        }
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
                            .opacity(isSelected || assignees == nil && !keepsCustomSplit ? 1 : 0.35)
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
