import SwiftUI

/// Who is in an expense and who paid: search, tick people, then pick the payer. Sections of the host's form; the host owns the
/// paywall and add-friend sheets, since a sheet attached to a list row is torn down when the row reloads.
/// `ExpenseItemsSection` shows how it is split between them.
struct SplitPeopleSections: View {
    let myUserId: UUID
    let availablePartners: [SplitPartnerOption]
    /// Recent split partners for quick-select (must already exclude the current user).
    var recentPartners: [SplitPartnerOption] = []
    /// Participants the expense already has, so someone deselected can be added back on a later visit
    /// even when they aren't in `availablePartners`.
    var keptPartnerIds: Set<UUID> = []
    /// The expense can't be saved without a partner (edit-split / propose-edit flows), so say so while nobody is ticked.
    var requiresPartner: Bool = false
    /// Off on someone else's expense, whose owner can't accept a friend only the viewer has.
    var allowsAddingFriends = true
    @Binding var selectedPartnerUserIds: Set<UUID>
    @Binding var paidByUserId: UUID
    @Binding var showsPaywall: Bool
    @Binding var showsAddFriend: Bool

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var partnerSearchText = ""
    @FocusState private var isSearchFocused: Bool
    /// Existing participants missing from `availablePartners` when the form
    /// opened: connections load asynchronously, and a co-participant may not
    /// be connected to the person editing. They stay listed, even after being
    /// deselected, so they can be removed and added back.
    @State private var retainedPartnerIds: Set<UUID> = []

    private var isSplit: Bool { !selectedPartnerUserIds.isEmpty }

    /// Current user is never selectable in the picker UI.
    private var selectablePartners: [SplitPartnerOption] {
        availablePartners.filter { $0.userId != myUserId } + unlistedPartners
    }

    /// Selected or retained people without a row in `availablePartners`. Dropping them
    /// would reset the payer and the prefilled shares. Named here rather than when
    /// retained, since names can load after the form opens.
    private var unlistedPartners: [SplitPartnerOption] {
        let availableIds = Set(availablePartners.map(\.userId))
        return selectedPartnerUserIds.union(retainedPartnerIds).union(keptPartnerIds)
            .filter { $0 != myUserId && !availableIds.contains($0) }
            .map { SplitPartnerOption(userId: $0, displayName: SplitPartnerOption.displayName(for: $0)) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private var normalizedSearch: String {
        partnerSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !normalizedSearch.isEmpty }

    private func matchesSearch(_ partner: SplitPartnerOption) -> Bool {
        !isSearching || partner.displayName.localizedCaseInsensitiveContains(normalizedSearch)
    }

    /// Searching only filters these two lists, so nothing swaps places under the field.
    private var recent: [SplitPartnerOption] {
        let selectableIds = Set(selectablePartners.map(\.userId))
        return recentPartners.filter { selectableIds.contains($0.userId) }
    }

    private var others: [SplitPartnerOption] {
        let recentIds = Set(recent.map(\.userId))
        return selectablePartners.filter { !recentIds.contains($0.userId) }
    }

    private var selectedPartners: [SplitPartnerOption] {
        selectablePartners.filter { selectedPartnerUserIds.contains($0.userId) }
    }

    private var splitParticipants: [UUID] {
        [myUserId] + selectedPartners.map(\.userId)
    }

    /// Paid by may only be someone currently in the split (you + checked Split with partners).
    private var paidBySelection: Binding<UUID> {
        Binding(
            get: {
                let allowed = Set(splitParticipants)
                return allowed.contains(paidByUserId) ? paidByUserId : myUserId
            },
            set: { newValue in
                let allowed = Set(splitParticipants)
                let selection = allowed.contains(newValue) ? newValue : myUserId
                if selection != paidByUserId { LoamFeedback.selection() }
                paidByUserId = selection
            }
        )
    }

    private var paidByOptionsID: String {
        splitParticipants.map(\.uuidString).sorted().joined(separator: ",")
    }

    var body: some View {
        Group {
            if selectablePartners.isEmpty {
                emptyState
            } else {
                Section {
                    FieldTileStack {
                        searchField
                    }
                    .onAppear {
                        if retainedPartnerIds.isEmpty {
                            retainedPartnerIds = Set(unlistedPartners.map(\.userId))
                        }
                        clampPaidByToSplitParticipants()
                    }
                    .onChange(of: paidByOptionsID) { _, _ in
                        clampPaidByToSplitParticipants()
                    }
                }

                peopleSections

                // Once someone is ticked: under the people, above how the expense is split.
                if isSplit {
                    Section {
                        // Avoid `.menu` — it often fails to present inside nested sheets
                        // (e.g. Suggest changes opened from Pending expenses).
                        Picker("Paid by", selection: paidBySelection) {
                            ForEach(splitParticipants, id: \.self) { userId in
                                Text(displayName(for: userId)).tag(userId)
                            }
                        }
                        .id(paidByOptionsID)
                        .formCardRow()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var peopleSections: some View {
        let shownRecent = recent.filter(matchesSearch)
        let shownOthers = others.filter(matchesSearch)

        if !shownRecent.isEmpty {
            Section {
                partnerRows(shownRecent)
            } header: {
                Text("Recent")
            } footer: {
                if shownOthers.isEmpty {
                    peopleFooter
                }
            }
        }

        if !shownOthers.isEmpty {
            Section {
                partnerRows(shownOthers)
            } header: {
                // Without a "Recent" group the screen's title already says who these are.
                if !recent.isEmpty {
                    Text("Others")
                }
            } footer: {
                peopleFooter
            }
        }

        if shownRecent.isEmpty, shownOthers.isEmpty {
            Section {
                Text("No people match “\(normalizedSearch)”.")
                    .foregroundStyle(.secondary)
                    .formCardRow()
            }
        }
    }

    private func partnerRows(_ partners: [SplitPartnerOption]) -> some View {
        ForEach(partners) { partner in
            partnerRow(partner)
                .dividerStartsAfterLeading(width: Self.avatarSize)
                .formCardRow(fillsHeight: true)
        }
    }

    private var emptyState: some View {
        Section {
            VStack(spacing: 16) {
                Text(allowsAddingFriends
                    ? "Add a friend to split this expense with."
                    : "You can suggest friends you share with the expense owner.")
                    .foregroundStyle(HomeTheme.secondary)
                    .multilineTextAlignment(.center)
                if allowsAddingFriends {
                    Button(action: addFriend) {
                        Label("Add a friend", systemImage: "person.badge.plus")
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .tint(HomeTheme.accentFill)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 32)
            .listRowBackground(Color.clear)
        }
    }

    private func addFriend() {
        LoamFeedback.tap()
        Keyboard.dismiss()
        showsAddFriend = true
    }

    @ViewBuilder
    private var peopleFooter: some View {
        if requiresPartner, !isSplit {
            Text("Select at least one person to share this expense with.")
        }
        if !allowsAddingFriends {
            Text("You can suggest friends you share with the expense owner.")
        }
    }

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(HomeTheme.secondary)
                .accessibilityHidden(true)

            TextField("Search people", text: $partnerSearchText)
                .focused($isSearchFocused)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !partnerSearchText.isEmpty {
                Button {
                    partnerSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, FieldTileMetrics.horizontalPadding)
        .fieldTileSurface(isFocused: isSearchFocused)
        .onTapGesture { isSearchFocused = true }
    }

    private func partnerRow(_ partner: SplitPartnerOption) -> some View {
        let isSelected = selectedPartnerUserIds.contains(partner.userId)
        return Button {
            togglePartner(partner.userId)
        } label: {
            HStack(spacing: 12) {
                AvatarView(userId: partner.userId, size: Self.avatarSize, name: partner.displayName)

                Text(partner.displayName)
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                // Same marker as Friends. Picking one on Free opens the paywall (see `togglePartner`).
                if partner.isPlaceholder {
                    Text("No account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? HomeTheme.accentFill : HomeTheme.tertiary)
                    .accessibilityHidden(true)
            }
            .fieldTileHeight()
            .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .sensoryFeedback(.selection, trigger: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(partner.displayName)
        .accessibilityHint(isSelected ? "Selected for split" : "Select to split")
    }

    private static let avatarSize: CGFloat = 32

    /// People without an account are a Loam Pro feature. On Free they stay listed (and stay in
    /// splits they're already part of) but can't be added to one.
    private func needsPro(_ partner: SplitPartnerOption) -> Bool {
        partner.isPlaceholder && !subscriptions.isPro && !selectedPartnerUserIds.contains(partner.userId)
    }

    private func togglePartner(_ userId: UUID) {
        guard userId != myUserId else { return }
        if selectedPartnerUserIds.contains(userId) {
            LoamMotion.animate {
                selectedPartnerUserIds.remove(userId)
                clampPaidByToSplitParticipants()
            }
        } else if let partner = availablePartners.first(where: { $0.userId == userId }), needsPro(partner) {
            showsPaywall = true
        } else {
            LoamMotion.animate { _ = selectedPartnerUserIds.insert(userId) }
        }
    }

    private func clampPaidByToSplitParticipants() {
        let allowed = Set(splitParticipants)
        if !allowed.contains(paidByUserId) {
            paidByUserId = myUserId
        }
    }

    private func displayName(for userId: UUID) -> String {
        if userId == myUserId { return String(localized: "You") }
        return selectedPartners.first(where: { $0.userId == userId })?.displayName ?? String(localized: "Someone")
    }
}

/// The sheets `SplitPeopleSections` asks for, attached to the host's form, and the button that adds a friend.
private struct SplitPeopleSheets: ViewModifier {
    let allowsAddingFriends: Bool
    @Binding var selectedPartnerUserIds: Set<UUID>
    @Binding var showsPaywall: Bool
    @Binding var showsAddFriend: Bool

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if allowsAddingFriends {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            LoamFeedback.tap()
                            Keyboard.dismiss()
                            showsAddFriend = true
                        } label: {
                            Label("Add a friend", systemImage: "person.badge.plus")
                        }
                        .tint(HomeTheme.text)
                    }
                }
            }
            .proPaywall(isPresented: $showsPaywall, source: "split_expense")
            .addFriendSheet(isPresented: $showsAddFriend, offersFollowUps: false) { friend in
                selectedPartnerUserIds.insert(friend.userId)
            }
    }
}

extension View {
    func splitPeopleSheets(
        allowsAddingFriends: Bool = true,
        selectedPartnerUserIds: Binding<Set<UUID>>,
        showsPaywall: Binding<Bool>,
        showsAddFriend: Binding<Bool>
    ) -> some View {
        modifier(SplitPeopleSheets(
            allowsAddingFriends: allowsAddingFriends,
            selectedPartnerUserIds: selectedPartnerUserIds,
            showsPaywall: showsPaywall,
            showsAddFriend: showsAddFriend
        ))
    }
}
