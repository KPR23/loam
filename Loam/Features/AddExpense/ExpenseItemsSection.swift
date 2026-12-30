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

    @FocusState private var focusedItem: UUID?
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

    private var itemsSection: some View {
        Section {
            ForEach($draft.items) { $item in
                ExpenseItemRow(
                    item: $item,
                    currencyCode: currencyCode,
                    participants: participants,
                    focus: $focusedItem,
                    onToggle: { userId in LoamMotion.animate { draft.toggleItem(item.id, userId: userId, participants: participantIds) } },
                    onEveryone: { LoamMotion.animate { draft.assignItemToEveryone(item.id) } }
                )
                .itemCardRow()
            }
            .onDelete { offsets in
                LoamFeedback.tap()
                draft.removeItems(atOffsets: offsets)
            }

            // Side by side the two don't fit once the text is large.
            let actions = dynamicTypeSize >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 16))
            actions {
                Button(action: addItem) {
                    Label("Add item", systemImage: "plus.circle.fill")
                        .labelStyle(.iconAndText)
                        .fontWeight(.medium)
                        .fieldTileHeight()
                        .contentShape(Rectangle())
                }
                .disabled(draft.items.count >= ItemSplitDraft.maxItems)

                if let onScanned, showsScanRow {
                    ReceiptScanMenu(onScanned: onScanned, onFailure: onScanFailure, isReading: isScanning, task: scanTask) {
                        Label("Scan receipt", systemImage: "doc.text.viewfinder")
                            .labelStyle(.iconAndText)
                            .font(.subheadline)
                            .foregroundStyle(HomeTheme.secondary)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
            .foregroundStyle(HomeTheme.accent)
            // Without a style of its own a tap anywhere in the row would press both.
            .buttonStyle(.borderless)
            .dividerStartsAfterLeading(width: 0, spacing: 0)
            .formCardRow(fillsHeight: true)

            if showsRestRow {
                restRow
                    .itemCardRow()
            }
        } header: {
            // In a split the selector right above already says these are the items.
            if !canAssign { Text("Items") }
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
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("The rest")
                Spacer()
                Text(format(unlistedMinor))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            if canAssign {
                AssigneePicker(
                    participants: participants,
                    assignees: draft.unlistedAssignees,
                    amountMinor: unlistedMinor,
                    currencyCode: currencyCode,
                    onEveryone: { LoamMotion.animate { draft.assignUnlistedToEveryone() } },
                    onToggle: { userId in LoamMotion.animate { draft.toggleUnlisted(userId: userId, participants: participantIds) } }
                )
            }
        }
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

    private func addItem() {
        LoamFeedback.tap()
        LoamMotion.animate { focusedItem = draft.addItem() }
    }
}

private extension View {
    /// A receipt line in the items' card, taller than a one-line row, with a divider across the whole text.
    func itemCardRow() -> some View {
        padding(.vertical, 4)
            .dividerStartsAfterLeading(width: 0, spacing: 0)
            .formCardRow()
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
        VStack(alignment: .leading, spacing: 2) {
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
                AssigneePicker(
                    participants: participants,
                    assignees: item.assigneeIds,
                    amountMinor: item.amountMinor,
                    currencyCode: currencyCode,
                    onEveryone: onEveryone,
                    onToggle: onToggle
                )
            }
        }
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

/// An "Everyone" chip and an avatar per person, the picked ones checked, with what it comes to beside them.
/// Everyone is the default; tapping a person makes the item theirs alone, and tapping more people
/// shares it between them.
struct AssigneePicker: View {
    let participants: [ItemParticipant]
    /// Nil for everyone.
    let assignees: [UUID]?
    let amountMinor: Int
    let currencyCode: String
    let onEveryone: () -> Void
    let onToggle: (UUID) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Who it is split among, by the same rule the shares use.
    private var sharing: [ItemParticipant] {
        let ids = Set(ItemSplit.assigned(assignees, among: participants.map(\.userId)))
        return participants.filter { ids.contains($0.userId) }
    }

    private var isEveryone: Bool { sharing.count == participants.count }

    private var shortNames: [UUID: String] { ItemParticipant.shortNames(of: participants) }

    var body: some View {
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 4) {
                    everyoneChip
                    ForEach(participants, content: personButton)
                }
                // Room for the checkmark of the last person.
                .padding(.trailing, 4)
            }
            if amountMinor >= sharing.count {
                caption
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .frame(maxWidth: dynamicTypeSize >= .xxLarge ? nil : 150, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private static var chipSize: CGFloat { 32 }

    private var everyoneChip: some View {
        Button {
            LoamFeedback.selection()
            onEveryone()
        } label: {
            Text("Everyone")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: Self.chipSize)
                .foregroundStyle(isEveryone ? Color.white : Color.secondary)
                .background(isEveryone ? HomeTheme.accentFill : HomeTheme.tileEmpty, in: Capsule())
                .padding(.vertical, 4)
                .frame(minHeight: 44, alignment: .top)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isEveryone ? .isSelected : [])
    }

    private func personButton(_ person: ItemParticipant) -> some View {
        let isPicked = !isEveryone && sharing.contains(person)
        return Button {
            LoamFeedback.selection()
            onToggle(person.userId)
        } label: {
            VStack(spacing: 4) {
                SelectableAvatar(userId: person.userId, name: person.name, isSelected: isPicked, isDimmed: !isEveryone && !isPicked, size: Self.chipSize)
                // Initials and colors can match, so the name tells people apart.
                Text(shortNames[person.userId] ?? person.name)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(isPicked ? HomeTheme.text : HomeTheme.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 40, maxWidth: 72)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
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
