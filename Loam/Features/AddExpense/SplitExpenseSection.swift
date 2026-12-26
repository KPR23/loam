import SwiftUI

/// Who is in an expense and who paid: search, add a friend or someone without an account, and pick the payer.
/// What each person owes comes from the items, which `ExpenseItemsSection` shows.
struct SplitExpenseSection: View {
    let myUserId: UUID
    let myDisplayName: String
    let availablePartners: [SplitPartnerOption]
    /// Recent split partners for quick-select (must already exclude the current user).
    var recentPartners: [SplitPartnerOption] = []
    /// When false, at least one partner must stay selected (edit-split / propose-edit flows).
    var requiresPartner: Bool = false
    var onFriendConnected: ((SplitPartnerOption) -> Void)?
    /// Called instead of selecting someone without an account on the free plan, so the host
    /// can show the paywall from outside the list.
    var onRequiresPro: (() -> Void)?

    /// Owned by the host, which presents the sheet from outside the list: a sheet attached to a
    /// list row is torn down whenever the row reloads, for example when the keyboard appears.
    /// Nil on someone else's expense, whose owner can't accept a friend only the viewer has.
    var showsPlaceholderPrompt: Binding<Bool>?
    @Binding var selectedPartnerUserIds: Set<UUID>
    @Binding var paidByUserId: UUID

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var partnerSearchText = ""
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
        return selectedPartnerUserIds.union(retainedPartnerIds)
            .filter { $0 != myUserId && !availableIds.contains($0) }
            .map { SplitPartnerOption(userId: $0, displayName: SplitPartnerOption.displayName(for: $0)) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private var normalizedSearch: String {
        partnerSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !normalizedSearch.isEmpty }

    private var searchResults: [SplitPartnerOption] {
        selectablePartners.filter {
            $0.displayName.localizedCaseInsensitiveContains(normalizedSearch)
        }
    }

    private var displayedRecent: [SplitPartnerOption] {
        guard !isSearching else { return [] }
        let selectableIds = Set(selectablePartners.map(\.userId))
        return recentPartners.filter { selectableIds.contains($0.userId) }
    }

    private var displayedPeople: [SplitPartnerOption] {
        if isSearching {
            return searchResults
        }
        let recentIds = Set(displayedRecent.map(\.userId))
        return selectablePartners.filter { !recentIds.contains($0.userId) }
    }

    private var selectedPartners: [SplitPartnerOption] {
        selectablePartners.filter { selectedPartnerUserIds.contains($0.userId) }
    }

    private var splitParticipants: [SplitParticipantOption] {
        [SplitParticipantOption(userId: myUserId, displayName: myDisplayName)]
            + selectedPartners.map { SplitParticipantOption(userId: $0.userId, displayName: $0.displayName) }
    }

    /// Paid by may only be someone currently in the split (you + checked Split with partners).
    private var paidBySelection: Binding<UUID> {
        Binding(
            get: {
                let allowed = Set(splitParticipants.map(\.userId))
                return allowed.contains(paidByUserId) ? paidByUserId : myUserId
            },
            set: { newValue in
                let allowed = Set(splitParticipants.map(\.userId))
                let selection = allowed.contains(newValue) ? newValue : myUserId
                if selection != paidByUserId { LoamFeedback.selection() }
                paidByUserId = selection
            }
        )
    }

    private var paidByOptionsID: String {
        splitParticipants.map(\.userId.uuidString).sorted().joined(separator: ",")
    }

    var body: some View {
        Section {
            partnerSearchField
            if let showsPlaceholderPrompt {
                NavigationLink {
                    AddFriendView { friend in
                        selectedPartnerUserIds.insert(friend.userId)
                        onFriendConnected?(friend)
                    }
                } label: {
                    ProfileRow("Add friend", symbol: "person.badge.plus", color: .blue)
                }
                if SupabaseConfig.isConfigured {
                    Button { showsPlaceholderPrompt.wrappedValue = true } label: {
                        AddWithoutAccountRow(showsProBadge: !subscriptions.isPro)
                    }
                }
            }
        } header: {
            Text("People")
        } footer: {
            if showsPlaceholderPrompt == nil {
                Text("You can suggest friends you share with the expense owner.")
            } else {
                Text("Search for people to include in this expense.")
            }
        }
        .onAppear {
            if retainedPartnerIds.isEmpty {
                retainedPartnerIds = Set(unlistedPartners.map(\.userId))
            }
        }

        if isSearching {
            Section {
                if searchResults.isEmpty {
                    Text("No people match “\(normalizedSearch)”.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(searchResults) { partner in
                        partnerRow(partner)
                    }
                }
            } header: {
                Text("Results")
            } footer: {
                peopleFooter
            }
        } else {
            if !displayedRecent.isEmpty {
                Section {
                    ForEach(displayedRecent) { partner in
                        partnerRow(partner)
                    }
                } header: {
                    Text("Recent")
                } footer: {
                    if displayedPeople.isEmpty {
                        peopleFooter
                    }
                }
            }

            if !displayedPeople.isEmpty {
                Section {
                    ForEach(displayedPeople) { partner in
                        partnerRow(partner)
                    }
                } header: {
                    Text(displayedRecent.isEmpty ? "Split with" : "People")
                } footer: {
                    peopleFooter
                }
            } else if displayedRecent.isEmpty {
                Section {
                    EmptyView()
                } header: {
                    Text("Split with")
                } footer: {
                    peopleFooter
                }
            }
        }

        if isSplit {
            Section("Paid by") {
                // Avoid `.menu` — it often fails to present inside nested sheets
                // (e.g. Suggest changes opened from Pending expenses).
                Picker("Paid by", selection: paidBySelection) {
                    ForEach(splitParticipants) { participant in
                        Text(displayName(for: participant.userId)).tag(participant.userId)
                    }
                }
                .id(paidByOptionsID)
            }
            .onAppear(perform: clampPaidByToSplitParticipants)
            .onChange(of: paidByOptionsID) { _, _ in
                clampPaidByToSplitParticipants()
            }
        }
    }

    @ViewBuilder
    private var peopleFooter: some View {
        if requiresPartner {
            Text("Select at least one person to share this expense with.")
        }
    }

    private var partnerSearchField: some View {
        HStack(spacing: Self.searchIconSpacing) {
            CategoryIconTile(systemImage: "magnifyingglass", color: .gray, size: Self.searchIconSize)

            TextField("Search people", text: $partnerSearchText)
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
        // A TextField doesn't count as the row's text, so the separator would start under the icon.
        // Start it after the icon and spacing instead, where it starts under Add friend.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + Self.searchIconSize + Self.searchIconSpacing }
    }

    private static let searchIconSize: CGFloat = 30
    private static let searchIconSpacing: CGFloat = 12

    private func partnerRow(_ partner: SplitPartnerOption) -> some View {
        let isSelected = selectedPartnerUserIds.contains(partner.userId)
        return Button {
            togglePartner(partner.userId)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.55))
                    .symbolRenderingMode(.hierarchical)

                AvatarView(userId: partner.userId, size: 30, name: partner.displayName)

                Text(partner.displayName)
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                // Same marker as Friends. Picking one on Free opens the paywall (see `togglePartner`).
                if partner.isPlaceholder {
                    Text("No account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .sensoryFeedback(.selection, trigger: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(partner.displayName)
        .accessibilityHint(isSelected ? "Selected for split" : "Select to split")
    }

    /// People without an account are a Loam Pro feature. On Free they stay listed (and stay in
    /// splits they're already part of) but can't be added to one.
    private func needsPro(_ partner: SplitPartnerOption) -> Bool {
        partner.isPlaceholder && !subscriptions.isPro && !selectedPartnerUserIds.contains(partner.userId)
    }

    private func togglePartner(_ userId: UUID) {
        guard userId != myUserId else { return }
        if selectedPartnerUserIds.contains(userId) {
            if requiresPartner, selectedPartnerUserIds.count == 1 { return }
            selectedPartnerUserIds.remove(userId)
            clampPaidByToSplitParticipants()
        } else if let partner = availablePartners.first(where: { $0.userId == userId }), needsPro(partner) {
            onRequiresPro?()
        } else {
            selectedPartnerUserIds.insert(userId)
        }
    }

    private func clampPaidByToSplitParticipants() {
        let allowed = Set(splitParticipants.map(\.userId))
        if !allowed.contains(paidByUserId) {
            paidByUserId = myUserId
        }
    }

    private func displayName(for userId: UUID) -> String {
        if userId == myUserId { return String(localized: "You") }
        return selectedPartners.first(where: { $0.userId == userId })?.displayName ?? String(localized: "Someone")
    }
}

private struct SplitParticipantOption: Identifiable {
    let userId: UUID
    let displayName: String

    var id: UUID { userId }
}
