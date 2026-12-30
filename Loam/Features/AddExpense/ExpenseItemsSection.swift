import SwiftUI

/// Someone an item can be assigned to.
struct ItemParticipant: Identifiable, Hashable {
    let userId: UUID
    let name: String

    var id: UUID { userId }

    /// First names, with as much of the last name as it takes for people who share one: "Anna K.", or "Anna Ko." and
    /// "Anna Kl.".
    static func shortNames(of people: [ItemParticipant]) -> [UUID: String] {
        let parts = people.map { $0.name.split(whereSeparator: \.isWhitespace).map(String.init) }
        return Dictionary(people.indices.map { index in
            let person = people[index]
            guard let first = parts[index].first else { return (person.userId, person.name) }
            let namesakes = parts.indices.filter { $0 != index && parts[$0].first?.lowercased() == first.lowercased() }
            guard !namesakes.isEmpty, parts[index].count > 1, let last = parts[index].last else { return (person.userId, first) }
            let otherLasts = namesakes.compactMap { parts[$0].count > 1 ? parts[$0].last?.lowercased() : nil }
            let length = (1..<last.count).first { length in
                !otherLasts.contains { $0.hasPrefix(last.prefix(length).lowercased()) }
            }
            return (person.userId, length.map { "\(first) \(last.prefix($0))." } ?? "\(first) \(last)")
        }, uniquingKeysWith: { first, _ in first })
    }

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
/// Without anyone to split with there is nothing to show, unless `showsItemsWithoutPeople`.
struct ExpenseItemsSection: View {
    let totalMinor: Int
    let currencyCode: String
    let myUserId: UUID
    /// The expense's creator, who hands out cents that don't divide first. Defaults to `myUserId`.
    var creatorId: UUID?
    /// Everyone in the expense, in the order `ItemSplitDraft.participants` gives.
    let participants: [ItemParticipant]
    @Binding var draft: ItemSplitDraft
    /// The item to open. The host shows it with `itemEditor`: a sheet attached to a row is torn down with the row.
    @Binding var editedItem: ItemEditorTarget?
    /// Where a scanned receipt's items go. Without it the section has no scan row.
    var onScanned: ((ParsedReceipt) -> Void)?
    var onScanFailure: (String) -> Void = { _ in }
    var isScanning: Binding<Bool> = .constant(false)
    var scanTask: Binding<Task<Void, Never>?> = .constant(nil)
    /// Who read the last scanned receipt. Only Dev and RC builds pass it, so it isn't translated.
    var scanNote: String?

    /// Lists the items of an expense that is only mine, so ones it already has can be seen and fixed.
    var showsItemsWithoutPeople = false

    static let scrollId = "expense-items"

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                if dynamicTypeSize.isAccessibilitySize {
                    // Four segments can't hold text this large, so it becomes a menu.
                    Picker("Split by", selection: modeBinding) {
                        ForEach(ItemSplitDraft.Mode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .formCardRow()
                } else {
                    SplitModeControl(mode: modeBinding)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } footer: {
                if draft.losesItemsOnSave {
                    Label("Your items won't be saved with this split. Switch back to Items to keep them.", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.compactIconAndText)
                        .foregroundStyle(.orange)
                }
            }

            switch draft.mode {
            case .equal: equalSection
            case .percentages: percentagesSection
            case .amounts: amountsSection
            case .items: itemsSection
            }
            if showsPerPerson { perPersonSection }
        } else if showsItemsWithoutPeople {
            itemsSection
        }
    }

    private var modeBinding: Binding<ItemSplitDraft.Mode> {
        Binding(
            get: { draft.mode },
            set: { mode in
                LoamFeedback.selection()
                LoamMotion.animate {
                    draft.setMode(mode, totalMinor: totalMinor, myUserId: myUserId, creatorId: creatorId)
                }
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
                    LoamMotion.animate { draft.toggleEqual(userId: person.userId, participants: participantIds) }
                } label: {
                    HStack(spacing: 12) {
                        SelectableAvatar(userId: person.userId, name: person.name, isSelected: isSharing, isDimmed: !isSharing)
                        Text(person.name)
                            .foregroundStyle(isSharing ? .primary : .secondary)
                        Spacer()
                        Text(format(amounts[person.userId] ?? 0))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.secondary)
                    }
                    .fieldTileHeight()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSharing ? .isSelected : [])
                .dividerStartsAfterLeading()
                .formCardRow(fillsHeight: true, hasMark: true)
            }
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
                .dividerStartsAfterLeading()
                .formCardRow(hasMark: true)
            }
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
                .dividerStartsAfterLeading()
                .formCardRow(hasMark: true)
            }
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

    /// Every item on a line of its own: what it is, who had it and how much. Tapping one opens it to change.
    @ViewBuilder
    private var itemsSection: some View {
        if !draft.items.isEmpty {
            Section {
                ForEach(draft.items) { item in
                    itemRow(
                        item.name.isEmpty ? Text("Item") : Text(verbatim: item.name),
                        amountMinor: item.amountMinor,
                        assignees: item.assigneeIds,
                        opens: .item(item)
                    )
                }
                .onDelete { offsets in
                    LoamFeedback.tap()
                    draft.removeItems(atOffsets: offsets)
                }

                if showsRestRow {
                    // Who shares the rest is all there is to change, and a personal expense has nobody to pick.
                    itemRow(
                        Text("The rest"),
                        amountMinor: unlistedMinor,
                        assignees: draft.unlistedAssignees,
                        opens: canAssign ? .rest : nil
                    )
                }
            } header: {
                // In a split the selector right above already says these are the items.
                if !canAssign { Text("Items") }
            } footer: {
                if overTotal {
                    Text("The items add up to more than the expense total.")
                        .foregroundStyle(.red)
                }
            }
            .id(Self.scrollId)
        }

        Section {
            Button {
                LoamFeedback.tap()
                editedItem = .new
            } label: {
                ListRow("Add item", symbol: "plus")
            }
            .buttonStyle(.plain)
            .disabled(draft.items.count >= ItemSplitDraft.maxItems)
            .formCardRow(hasMark: true)

            if let onScanned, showsScanRow {
                ReceiptScanMenu(onScanned: onScanned, onFailure: onScanFailure, isReading: isScanning, task: scanTask) {
                    ListRow("Scan receipt", symbol: "doc.text.viewfinder")
                }
                .buttonStyle(.plain)
                .formCardRow(hasMark: true)
            }
        } footer: {
            // One view, so the note sits under the hint instead of being dropped.
            VStack(alignment: .leading, spacing: 6) {
                if !canAssign {
                    Text("Add people to split the items between them.")
                } else if draft.items.isEmpty {
                    Text("Add what's on the receipt, then pick who had each item.")
                }
                if let scanNote {
                    Text(verbatim: scanNote)
                }
            }
        }
    }

    private func itemRow(_ title: Text, amountMinor: Int, assignees: [UUID]?, opens target: ItemEditorTarget?) -> some View {
        Group {
            if let target {
                Button {
                    LoamFeedback.tap()
                    editedItem = target
                } label: {
                    itemRowContent(title, amountMinor: amountMinor, assignees: assignees, opensEditor: true)
                }
                .buttonStyle(.plain)
            } else {
                itemRowContent(title, amountMinor: amountMinor, assignees: assignees, opensEditor: false)
                    .accessibilityElement(children: .combine)
            }
        }
        .formCardRow(hasMark: true)
    }

    /// Laid out like an expense on Home: the amount keeps its width and a long name wraps beside it.
    private func itemRowContent(_ title: Text, amountMinor: Int, assignees: [UUID]?, opensEditor: Bool) -> some View {
        let sharing = ItemSplit.normalized(assignees, participants: participantIds)
        return ListRowLayout {
            mark(for: sharing)
        } content: {
            title
                .font(.system(.body, design: .rounded))
                .foregroundStyle(HomeTheme.text)
                .lineLimit(2)
            if canAssign {
                names(of: sharing)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(HomeTheme.secondary)
            }
        } trailing: {
            HStack(spacing: 8) {
                Text(format(amountMinor))
                    .font(.system(.body, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.secondary)
                    .lineLimit(1)
                if opensEditor {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HomeTheme.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// The person's own photo when only one had it, so whose it is shows at a glance.
    private func mark(for sharing: [UUID]?) -> ListMark {
        guard canAssign else { return ListMark(.icon("bag")) }
        if let sharing, sharing.count == 1, let userId = sharing.first {
            return ListMark(.person(userId, name: name(of: userId)))
        }
        return ListMark(.icon("person.2.fill"))
    }

    private func names(of sharing: [UUID]?) -> Text {
        guard let sharing else { return Text("Everyone") }
        let short = ItemParticipant.shortNames(of: participants)
        return Text(verbatim: sharing.map { short[$0] ?? name(of: $0) }.formatted(.list(type: .and)))
    }

    // MARK: - Per person

    /// Equal and amounts rows already say what everyone pays, so the summary is for the other two.
    private var showsPerPerson: Bool {
        guard totalMinor > 0 else { return false }
        switch draft.mode {
        case .equal, .amounts: return false
        case .percentages: return draft.completePercentages(participants: participantIds) != nil
        // Until there is an item everyone pays the same, which needs no list.
        case .items: return !draft.items.isEmpty && !overTotal
        }
    }

    private var perPersonSection: some View {
        Section("Per person") {
            ForEach(shares, id: \.userId) { share in
                HStack(spacing: 12) {
                    ListMark(.person(share.userId, name: name(of: share.userId)))
                    Text(name(of: share.userId))
                    Spacer()
                    Text(format(share.amountMinor))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .dividerStartsAfterLeading()
                .formCardRow(hasMark: true)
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
}

/// The system's segmented control at the height of a button. SwiftUI's own always stays at its small default.
private struct SplitModeControl: UIViewRepresentable {
    @Binding var mode: ItemSplitDraft.Mode
    @Environment(\.dynamicTypeSize) private var typeSize
    private let modes = Array(ItemSplitDraft.Mode.allCases)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: modes.map { String(localized: $0.title) })
        control.accessibilityLabel = String(localized: "Split by")
        control.apportionsSegmentWidthsByContent = true
        control.addAction(UIAction { [weak control, coordinator = context.coordinator] _ in
            guard let control else { return }
            coordinator.onSelect(control.selectedSegmentIndex)
        }, for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.onSelect = { index in
            if modes.indices.contains(index) { mode = modes[index] }
        }
        // Past 18 points the four Polish titles no longer fit side by side on the narrowest iPhone.
        let size = min(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))), 18)
        if context.coordinator.fontSize != size {
            context.coordinator.fontSize = size
            control.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: size, weight: .medium)], for: .normal)
            control.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: size, weight: .semibold)], for: .selected)
        }
        let index = modes.firstIndex(of: mode) ?? 0
        if control.selectedSegmentIndex != index { control.selectedSegmentIndex = index }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: 48)
    }

    @MainActor
    final class Coordinator {
        var onSelect: (Int) -> Void = { _ in }
        var fontSize: CGFloat = 0
    }
}

private extension ItemSplitDraft.Mode {
    var title: LocalizedStringResource {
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
        HStack(spacing: 12) {
            ListMark(.person(person.userId, name: person.name))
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
        HStack(spacing: 12) {
            ListMark(.person(person.userId, name: person.name))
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
