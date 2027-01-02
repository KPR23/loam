import SwiftUI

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
    @State private var showsPaywall = false
    @State private var showsAddFriend = false
    @State private var expandsPeople = false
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
            controls
            ExpenseItemsSection(
                totalMinor: totalMinor, currencyCode: currencyCode, myUserId: userId, creatorId: creatorId,
                participants: participants, draft: $draft, editedItem: $editedItem,
                onScanned: onScanned, onScanFailure: onScanFailure, scanId: scanId,
                isScanning: isScanning, scanTask: scanTask, scanNote: scanNote,
                showsItemsWithoutPeople: showsSoloItems
            )
        }
        .listSectionSpacing(FieldTileMetrics.spacing)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .keepsFieldsClearOfKeyboardButton()
        .scrollDismissesKeyboard(.interactively)
        .proPaywall(isPresented: $showsPaywall, source: "split_expense")
        .addFriendSheet(isPresented: $showsAddFriend, offersFollowUps: false) { friend in
            draft.partnerIds.insert(friend.userId)
            expandsPeople = false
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
                Text(MoneyFormatter.string(from: Money(amountMinor: totalMinor, currencyCode: currencyCode)))
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.bottom, FieldTileMetrics.spacing)
                if let error = controlsError {
                    fields.fieldNote(Text(error).foregroundColor(.red))
                } else {
                    fields
                }
                if expandsPeople {
                    SplitPeopleDropdown(
                        myUserId: userId, availablePartners: partners,
                        recentPartners: SplitPartnerOption.recent(available: partners, myUserId: userId, seedingFrom: expenseStore.expenses),
                        keptPartnerIds: keptPartnerIds.union(retainedPartnerIds), allowsAddingFriends: allowsAddingFriends,
                        selectedPartnerUserIds: $draft.partnerIds, showsPaywall: $showsPaywall, showsAddFriend: $showsAddFriend
                    )
                }
            }
        }
    }

    /// The share fields and item list already explain their own errors.
    private var controlsError: String? {
        if draft.isSplit, draft.mode == .percentages || draft.mode == .amounts { return nil }
        let listsItems = draft.isSplit ? draft.mode == .items : showsSoloItems && !requiresPartner
        if listsItems, totalMinor > 0, draft.unlistedMinor(totalMinor: totalMinor) < 0 { return nil }
        return validationError
    }

    private var fields: some View {
        let names = peopleValue
        return FieldTilePair {
            Button {
                LoamFeedback.selection()
                Keyboard.dismiss()
                LoamMotion.animate { expandsPeople.toggle() }
            } label: {
                HStack(spacing: 8) {
                    FieldTileLabel(title: "People") {
                        if !draft.isSplit {
                            Text("Choose")
                        } else if participants.count == 2 {
                            Text(names)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                Text(names)
                                Text("\(participants.count) people")
                            }
                        }
                    }
                    Image(systemName: expandsPeople ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HomeTheme.secondary)
                }
                .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                .fieldTileSurface(isFocused: expandsPeople)
            }
            .buttonStyle(LoamPressStyle())
            .accessibilityLabel("People")
            .accessibilityValue(names)
            .accessibilityHint(expandsPeople ? "Hide people" : "Choose people")

            if draft.isSplit {
                PaidByRow(draft: $draft, myUserId: userId, creatorId: creatorId, partners: partners)
            }
        }
    }

    private var peopleValue: String {
        guard draft.isSplit else { return String(localized: "Not split") }
        let people = participants
        guard people.count <= 4 else { return String(localized: "\(people.count) people") }
        let others = people.filter { $0.userId != userId }
        if others.count == 1, let other = others.first { return other.name }
        let names = ItemParticipant.shortNames(of: others)
        return others.compactMap { names[$0.userId] }.formatted(.list(type: .and))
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
