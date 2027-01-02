import SwiftUI

enum SplitLayout: String {
    static let key = "splitLayout"
    case payerFirst
    case pinned
}

/// The entire split lives here. The expense form pushes it, while Edit split presents it directly.
struct ExpensePeoplePage: View {
    let userId: UUID
    var creatorId: UUID?
    let partners: [SplitPartnerOption]
    let keptPartnerIds: Set<UUID>
    var requiresPartner = false
    var allowsAddingFriends = true
    let totalMinor: Int
    let currencyCode: String
    @Binding var draft: ItemSplitDraft
    var onScanned: ((ParsedReceipt) -> Void)?
    var onScanFailure: (String) -> Void = { _ in }
    var scanId: UUID?
    var isScanning: Binding<Bool> = .constant(false)
    var scanTask: Binding<Task<Void, Never>?> = .constant(nil)
    var scanNote: String?

    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @State private var showsPeople = false
    @State private var showsPaywall = false
    @State private var showsAddFriend = false
    #if DEBUG
    @AppStorage(SplitLayout.key) private var layout = SplitLayout.payerFirst
    @AppStorage(SplitPeopleStyle.key) private var peopleStyle = SplitPeopleStyle.screen
    #else
    private let layout = SplitLayout.payerFirst
    private let peopleStyle = SplitPeopleStyle.screen
    #endif
    @State private var retainedPartnerIds: Set<UUID> = []
    @State private var editedItem: ItemEditorTarget?
    /// Items that keep an expense with nobody else from being saved have to be in view to be fixed. They stay listed
    /// afterwards, so a row doesn't vanish with the fix.
    @State private var showsSoloItems = false

    private var participants: [ItemParticipant] {
        ItemParticipant.list(draft.participants(myUserId: userId, creatorId: creatorId), myUserId: userId, partners: partners)
    }

    var body: some View {
        Form {
            if !pinsTotal || draft.isSplit || controlsError != nil { controls }
            ExpenseItemsSection(
                totalMinor: totalMinor, currencyCode: currencyCode, myUserId: userId, creatorId: creatorId,
                participants: participants, draft: $draft, editedItem: $editedItem,
                onScanned: onScanned, onScanFailure: onScanFailure, scanId: scanId,
                isScanning: isScanning, scanTask: scanTask, scanNote: scanNote,
                showsItemsWithoutPeople: showsSoloItems, directory: peopleStyle == .list ? directory : nil
            )
            if pinsTotal { suggestedPeople }
        }
        .navigationDestination(isPresented: $showsPeople) {
            SplitPeopleSelection(choices: directory.choices, allowsAddingFriends: allowsAddingFriends, selected: $draft.partnerIds)
        }
        .listSectionSpacing(FieldTileMetrics.spacing)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinsTotal { pinnedTotal }
        }
        .keepsFieldsClearOfKeyboardButton()
        .scrollDismissesKeyboard(.interactively)
        .proPaywall(isPresented: $showsPaywall, source: "split_expense")
        .addFriendSheet(isPresented: $showsAddFriend, offersFollowUps: false) { friend in
            draft.partnerIds.insert(friend.userId)
        }
        .itemEditor($editedItem, draft: $draft, totalMinor: totalMinor, currencyCode: currencyCode, participants: participants)
        .onChange(of: !requiresPartner && draft.soloItemsNeedFixing(totalMinor: totalMinor), initial: true) { _, needsFixing in
            if needsFixing { showsSoloItems = true }
        }
        .onChange(of: draft.partnerIds) { previous, _ in
            retainedPartnerIds.formUnion(previous)
            draft.fillRemainder(totalMinor: totalMinor, among: participants.map(\.userId))
        }
        .task { await connectionStore.refresh(userId: userId) }
    }

    var validationError: String? {
        draft.validationError(totalMinor: totalMinor, requiresPartner: requiresPartner, myUserId: userId, creatorId: creatorId)
    }

    private var controls: some View {
        Section {
            FieldTileStack {
                if peopleStyle == .screen {
                    switch layout {
                    case .payerFirst:
                        if draft.isSplit {
                            PaidByRow(draft: $draft, myUserId: userId, creatorId: creatorId, partners: partners, total: totalText)
                        } else {
                            amountRow
                        }
                        peopleField
                        shortcuts
                    case .pinned:
                        if draft.isSplit { payer }
                    }
                } else {
                    amountRow
                    if peopleStyle == .avatars { directory.avatarStrip }
                    if draft.isSplit { payer }
                }
                if let error = controlsError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        }
    }

    private var pinsTotal: Bool { peopleStyle == .screen && layout == .pinned }

    @ViewBuilder
    private var suggestedPeople: some View {
        let options = directory
        let people = options.choices.frequent(in: expenseStore.expenses).filter { !draft.partnerIds.contains($0.id) }
        if !people.isEmpty {
            Section("Suggested people") {
                options.quickSelection(people, asRows: true)
            }
        }
    }

    private var pinnedTotal: some View {
        FieldTilePair {
            VStack(alignment: .leading, spacing: 2) {
                Text("Total").font(.footnote).foregroundStyle(HomeTheme.secondary)
                SplitTotal(value: totalText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: choosePeople) {
                HStack(spacing: 8) {
                    Image(systemName: "person.2")
                    if draft.isSplit {
                        Text("\(participants.count) people")
                    } else {
                        Text("Choose people")
                    }
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                }
                .font(.body.weight(.medium))
                .foregroundStyle(HomeTheme.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(LoamPressStyle())
            .accessibilityIdentifier("split-people")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var payer: some View {
        PaidByRow(draft: $draft, myUserId: userId, creatorId: creatorId, partners: partners)
    }

    private var totalText: String {
        MoneyFormatter.string(from: Money(amountMinor: totalMinor, currencyCode: currencyCode))
    }

    private var amountRow: some View {
        HStack(spacing: 10) {
            Text("Total").foregroundStyle(HomeTheme.secondary)
            Spacer(minLength: 0)
            SplitTotal(value: totalText)
        }
        .padding(.horizontal, FieldTileMetrics.horizontalPadding)
        .fieldTileSurface()
    }

    private var peopleField: some View {
        Button(action: choosePeople) {
            HStack(spacing: 10) {
                Image(systemName: "person.2")
                    .foregroundStyle(HomeTheme.accent)
                    .frame(width: ListMark.size)
                if draft.isSplit {
                    FieldTileLabel(title: "People") { Text(peopleSummary) }
                } else {
                    Text("Choose people").foregroundStyle(HomeTheme.accent)
                    Spacer(minLength: 0)
                }
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HomeTheme.tertiary)
            }
            .padding(.leading, HomeTheme.rowPadding)
            .padding(.trailing, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .buttonStyle(LoamPressStyle())
        .accessibilityIdentifier("split-people")
    }

    private var shortcuts: some View {
        let options = directory
        return options.quickSelection(options.choices.frequent(in: expenseStore.expenses))
    }

    private func choosePeople() {
        Keyboard.dismiss()
        showsPeople = true
    }

    private var peopleSummary: String {
        let people = participants
        guard people.count <= 3 else { return String(localized: "\(people.count) people") }
        let names = ItemParticipant.shortNames(of: people)
        return people.compactMap { names[$0.id] }.formatted(.list(type: .and))
    }

    private var directory: SplitDirectory {
        SplitDirectory(
            choices: SplitPeopleChoices(
                myUserId: userId, available: partners,
                recent: SplitPartnerOption.recent(available: partners, myUserId: userId, seedingFrom: expenseStore.expenses),
                retained: keptPartnerIds.union(retainedPartnerIds).union(draft.partnerIds)
            ),
            allowsAddingFriends: allowsAddingFriends, selected: $draft.partnerIds,
            showsPaywall: $showsPaywall, showsAddFriend: $showsAddFriend
        )
    }

    /// The share fields and item list already explain their own errors.
    private var controlsError: String? {
        if draft.isSplit, draft.mode == .percentages || draft.mode == .amounts { return nil }
        let listsItems = draft.isSplit ? draft.mode == .items : showsSoloItems && !requiresPartner
        if listsItems, totalMinor > 0, draft.unlistedMinor(totalMinor: totalMinor) < 0 { return nil }
        return validationError
    }

}

/// A scan can change the total, merchant and date as well as the split. Stage the whole form
/// in that case, and just the split for a suggestion. Cancel drops the entire edit.
private struct SplitEditor<Value>: View {
    @Binding private var saved: Value
    @State private var working: Value
    private let destination: (Binding<Value>) -> ExpensePeoplePage
    @Environment(\.dismiss) private var dismiss

    init(saved: Binding<Value>, destination: @escaping (Binding<Value>) -> ExpensePeoplePage) {
        _saved = saved
        _working = State(initialValue: saved.wrappedValue)
        self.destination = destination
    }

    var body: some View {
        let page = destination($working)
        page
            .navigationTitle("split-noun")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        LoamFeedback.tap()
                        page.scanTask.wrappedValue?.cancel()
                        dismiss()
                    }
                    .tint(HomeTheme.text)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard page.validationError == nil, !page.isScanning.wrappedValue else { return }
                        LoamFeedback.tap()
                        saved = working
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(page.validationError != nil || page.isScanning.wrappedValue)
                }
            }
    }
}

/// A single way into the editor from Details and Suggest changes, including any problem blocking Save.
struct SplitSummaryLink<Value>: View {
    let draft: ItemSplitDraft
    let userId: UUID
    var creatorId: UUID?
    let totalMinor: Int
    @Binding var editing: Value
    let destination: (Binding<Value>) -> ExpensePeoplePage

    var body: some View {
        NavigationLink {
            SplitEditor(saved: $editing, destination: destination)
        } label: {
            ListRow(Text("split-noun"), mark: ListMark(.icon("arrow.trianglehead.branch")), detail: note, value: summary)
        }
        .accessibilityIdentifier("expense-split")
        .formCardRow(hasMark: true)
    }

    private var summary: String {
        guard draft.isSplit else { return String(localized: "Not split") }
        let people = draft.participants(myUserId: userId, creatorId: creatorId)
        let method = String(localized: draft.mode.title)
        if people.count == 2, let other = people.first(where: { $0 != userId }) {
            return String(localized: "\(SplitPartnerOption.displayName(for: other)) · \(method)")
        }
        let count = String(localized: "\(people.count) people")
        return String(localized: "\(count) · \(method)")
    }

    private var note: Text? {
        guard draft.isSplit || creatorId != nil else { return nil }
        if let error = draft.validationError(totalMinor: totalMinor, requiresPartner: creatorId != nil, myUserId: userId, creatorId: creatorId) {
            return Text(error).foregroundColor(.red)
        }
        if draft.losesItemsOnSave {
            return Text("Your items won't be saved with this split. Switch back to Items to keep them.").foregroundColor(.orange)
        }
        return nil
    }
}
