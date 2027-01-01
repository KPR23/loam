import SwiftUI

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
    var scanId: UUID?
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
    private var showsScanRow: Bool { onScanned != nil && scanId != nil && draft.items.count < ItemSplitDraft.maxItems }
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

            if let onScanned, let scanId, showsScanRow {
                ReceiptScanMenu(scanId: scanId, onScanned: onScanned, onFailure: onScanFailure, isReading: isScanning, task: scanTask) {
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
