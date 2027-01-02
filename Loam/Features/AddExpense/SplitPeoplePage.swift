import SwiftUI

/// Keep the order stable as people are ticked. Existing participants who aren't connections
/// can still be removed and reselected, even while the directory is loading.
struct SplitPeopleChoices {
    let partners: [SplitPartnerOption]

    init(myUserId: UUID, available: [SplitPartnerOption], recent: [SplitPartnerOption], retained: Set<UUID>) {
        let availableIds = Set(available.map(\.userId))
        let missing = retained.subtracting(availableIds).subtracting([myUserId])
            .map { SplitPartnerOption(userId: $0, displayName: SplitPartnerOption.displayName(for: $0)) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        var seen: Set<UUID> = [myUserId]
        partners = (recent.filter { availableIds.contains($0.userId) } + available + missing)
            .filter { seen.insert($0.userId).inserted }
    }

    static let inlineLimit = 5
    var showsSearch: Bool { partners.count > Self.inlineLimit }

    func matching(_ query: String) -> [SplitPartnerOption] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return partners }
        return partners.filter { $0.displayName.localizedStandardContains(term) }
    }
}

/// A short list fits under the field. Longer lists scroll below a stationary search field.
/// The host owns the paywall and add-friend sheets so a row reload can't tear them down.
struct SplitPeopleDropdown: View {
    let myUserId: UUID
    let availablePartners: [SplitPartnerOption]
    /// Recent split partners for quick-select (must already exclude the current user).
    var recentPartners: [SplitPartnerOption] = []
    /// Participants the expense already has, so someone deselected can be added back on a later visit
    /// even when they aren't in `availablePartners`.
    var keptPartnerIds: Set<UUID> = []
    /// Off on someone else's expense, whose owner can't accept a friend only the viewer has.
    var allowsAddingFriends = true
    @Binding var selectedPartnerUserIds: Set<UUID>
    @Binding var showsPaywall: Bool
    @Binding var showsAddFriend: Bool

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var partnerSearchText = ""
    @FocusState private var isSearchFocused: Bool
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 48

    var body: some View {
        let choices = SplitPeopleChoices(
            myUserId: myUserId, available: availablePartners, recent: recentPartners,
            retained: keptPartnerIds.union(selectedPartnerUserIds)
        )
        let shown = choices.matching(partnerSearchText)
        let showsSearch = choices.showsSearch || !partnerSearchText.isEmpty
        VStack(spacing: FieldTileMetrics.spacing) {
            if showsSearch {
                HStack(spacing: FieldTileMetrics.spacing) {
                    searchField
                    if allowsAddingFriends {
                        addButton.labelStyle(.iconOnly)
                            .frame(width: FieldTileMetrics.searchHeight, height: FieldTileMetrics.searchHeight)
                            .background(HomeTheme.surface, in: Circle())
                    }
                }
            }

            VStack(spacing: 0) {
                if choices.partners.isEmpty {
                    if allowsAddingFriends {
                        Text("Add a friend to split this expense with.")
                            .foregroundStyle(HomeTheme.secondary)
                            .padding(.top, FieldTileMetrics.verticalPadding)
                    }
                } else if shown.isEmpty {
                    Text("No people match “\(partnerSearchText.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                        .foregroundStyle(HomeTheme.secondary)
                        .padding(.vertical, FieldTileMetrics.verticalPadding)
                } else if shown.count > SplitPeopleChoices.inlineLimit {
                    ScrollView {
                        LazyVStack(spacing: 0) { partnerRows(shown) }
                    }
                    .frame(height: min(320, max(48, rowHeight) * 4.5))
                    .scrollDismissesKeyboard(.interactively)
                    .id(partnerSearchText)
                } else {
                    partnerRows(shown)
                }
                if !showsSearch, allowsAddingFriends {
                    if !shown.isEmpty { Divider() }
                    addButton.labelStyle(.iconAndText)
                }
            }
            .padding(.horizontal, HomeTheme.rowPadding)
            .frame(maxWidth: .infinity)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
            .clipShape(HomeTheme.cardShape)

            if !allowsAddingFriends {
                Text("You can suggest friends you share with the expense owner.")
                    .font(.footnote)
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
    }

    private func partnerRows(_ partners: [SplitPartnerOption]) -> some View {
        ForEach(partners) { partner in
            if partner.id != partners.first?.id {
                Divider().padding(.leading, ListMark.size + ListMark.spacing)
            }
            partnerRow(partner)
        }
    }

    private var addButton: some View {
        Button {
            LoamFeedback.tap()
            Keyboard.dismiss()
            showsAddFriend = true
        } label: {
            Label("Add a friend", systemImage: "person.badge.plus")
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .foregroundStyle(HomeTheme.accent)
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
                    ClearFieldIcon()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, FieldTileMetrics.horizontalPadding)
        .padding(.vertical, FieldTileMetrics.verticalPadding)
        .frame(minHeight: FieldTileMetrics.searchHeight)
        .background(HomeTheme.surface, in: HomeTheme.cardShape)
        .overlay { HomeTheme.cardShape.strokeBorder(HomeTheme.accent, lineWidth: isSearchFocused ? 2 : 0) }
        .contentShape(HomeTheme.cardShape)
        .onTapGesture { isSearchFocused = true }
    }

    private func partnerRow(_ partner: SplitPartnerOption) -> some View {
        let isSelected = selectedPartnerUserIds.contains(partner.userId)
        return Button {
            togglePartner(partner)
        } label: {
            HStack(spacing: 12) {
                ListMark(.person(partner.userId, name: partner.displayName))

                VStack(alignment: .leading, spacing: 2) {
                    Text(partner.displayName).foregroundStyle(.primary)
                    if partner.isPlaceholder {
                        Text("No account").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                SelectionCircle(isSelected: isSelected)
            }
            .padding(.vertical, 6)
            .frame(minHeight: max(48, rowHeight))
            .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .sensoryFeedback(.selection, trigger: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(partner.displayName)
        .accessibilityHint(isSelected ? "Selected for split" : "Select to split")
    }

    /// Free includes the first person without an account. Others stay listed (and stay in splits
    /// they're already part of) but can't be added to one.
    private func needsPro(_ partner: SplitPartnerOption) -> Bool {
        partner.isPlaceholder && partner.isFreePlaceholder != true && !subscriptions.isPro
            && !selectedPartnerUserIds.contains(partner.userId)
    }

    private func togglePartner(_ partner: SplitPartnerOption) {
        let userId = partner.userId
        if selectedPartnerUserIds.contains(userId) {
            LoamMotion.animate { _ = selectedPartnerUserIds.remove(userId) }
        } else if needsPro(partner) {
            showsPaywall = true
        } else {
            LoamMotion.animate { _ = selectedPartnerUserIds.insert(userId) }
        }
    }
}

struct SelectionCircle: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isSelected ? HomeTheme.accentFill : HomeTheme.tertiary)
            .accessibilityHidden(true)
    }
}

/// The payer picker beside the people field.
struct PaidByRow: View {
    @Binding var draft: ItemSplitDraft
    let myUserId: UUID
    /// The expense's creator, when it is someone else.
    var creatorId: UUID?
    let partners: [SplitPartnerOption]

    private var payer: Binding<UUID> {
        Binding(get: { draft.payer(myUserId: myUserId) }, set: { draft.paidBy = $0 })
    }

    private var options: [ItemParticipant] {
        let people = draft.participants(myUserId: myUserId, creatorId: creatorId)
        // Whoever paid may have no share of their own.
        let all = people.contains(payer.wrappedValue) ? people : people + [payer.wrappedValue]
        return ItemParticipant.list(all, myUserId: myUserId, partners: partners)
    }

    var body: some View {
        let name = options.first { $0.userId == payer.wrappedValue }?.name ?? String(localized: "Someone")
        Menu {
            Picker("Paid by", selection: payer) {
                ForEach(options, id: \.userId) { Text($0.name).tag($0.userId) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 8) {
                FieldTileLabel(title: "Paid by") { Text(name) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HomeTheme.tertiary)
            }
            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Paid by")
        .accessibilityValue(name)
        .sensoryFeedback(.selection, trigger: payer.wrappedValue)
    }
}
