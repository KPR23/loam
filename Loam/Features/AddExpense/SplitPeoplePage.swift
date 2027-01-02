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

enum SplitPeopleStyle: String {
    static let key = "splitPeopleStyle"
    case list
    case avatars
    case screen
}

/// Selected people already have a row with their share. Keep the rest in the same Form.
struct SplitDirectory: View {
    let choices: SplitPeopleChoices
    let allowsAddingFriends: Bool
    @Binding var selected: Set<UUID>
    @Binding var showsPaywall: Bool
    @Binding var showsAddFriend: Bool
    private(set) var showsSelected = false
    private(set) var usesAvatars = false
    private(set) var openAllPeople: (() -> Void)?
    var standalone = false
    var pinnedAdd: (() -> Void)?
    var secondaryAdd: (() -> Void)?

    func quickSelection(openAll: @escaping () -> Void) -> Self {
        var copy = includingSelected
        copy.openAllPeople = openAll
        return copy
    }

    var avatarStrip: Self {
        var copy = includingSelected
        copy.usesAvatars = true
        return copy
    }

    func isPlaceholder(_ id: UUID) -> Bool {
        choices.partners.first { $0.id == id }?.isPlaceholder == true
    }

    var includingSelected: Self {
        var copy = self
        copy.showsSelected = true
        return copy
    }

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var partnerSearchText = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let matches = choices.matching(partnerSearchText).filter { showsSelected || !selected.contains($0.id) }
        if let openAllPeople {
            shortcuts(openAllPeople)
        } else if standalone {
            VStack(spacing: 0) {
                pinnedControls
                List { rows(matches) }
                    .contentMargins(.top, 4, for: .scrollContent)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
            }
            .onChange(of: showsAddFriend) { _, shown in
                if shown { partnerSearchText = "" }
            }
        } else if usesAvatars {
            avatars(matches)
        } else {
            rows(matches)
        }
    }

    private var pinnedControls: some View {
        VStack(spacing: 8) {
            if choices.showsSearch || !partnerSearchText.isEmpty { searchField }
            if let secondaryAdd {
                Button("Add person", systemImage: "plus", action: secondaryAdd)
                    .buttonStyle(.loamSecondary)
            } else if let pinnedAdd {
                Button(action: pinnedAdd) {
                    HStack(spacing: ListMark.spacing) {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .frame(width: ListMark.size, height: ListMark.size)
                            .background(HomeTheme.accent.opacity(0.12), in: Circle())
                        Text("Add person")
                    }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, HomeTheme.rowPadding)
                    .background(HomeTheme.surface, in: HomeTheme.cardShape)
                }
                .buttonStyle(LoamPressStyle())
                .foregroundStyle(HomeTheme.accent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        // The list supplies the other half of the gap until it scrolls.
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func rows(_ matches: [SplitPartnerOption]) -> some View {
        if !standalone && (choices.showsSearch || !partnerSearchText.isEmpty) {
            searchField.formCardRow(fillsHeight: true)
        }
        if matches.isEmpty && !partnerSearchText.isEmpty {
            Text("No people match “\(partnerSearchText.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                .foregroundStyle(HomeTheme.secondary)
                .formCardRow()
        }
        ForEach(matches) { partner in
            partnerRow(partner)
                .dividerStartsAfterLeading()
                .formCardRow(fillsHeight: true, hasMark: true)
        }
        if !standalone && allowsAddingFriends {
            addButton.labelStyle(.iconAndText).formCardRow(fillsHeight: true)
        } else if !allowsAddingFriends {
            Text("You can suggest friends you share with the expense owner.")
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
                .formCardRow()
        }
    }

    @ViewBuilder
    private func avatars(_ matches: [SplitPartnerOption]) -> some View {
        if choices.showsSearch || !partnerSearchText.isEmpty { searchField }
        HStack(spacing: 8) {
            if allowsAddingFriends {
                addButton.labelStyle(.iconOnly)
                    .frame(width: 48, height: 48)
                    .background(HomeTheme.surface, in: Circle())
            }
            if matches.isEmpty {
                Group {
                    if partnerSearchText.isEmpty {
                        Text("Add a friend to split this expense with.")
                    } else {
                        Text("No people match “\(partnerSearchText.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 8) {
                        ForEach(matches) { avatar($0) }
                    }
                }
                .id(partnerSearchText)
                .scrollIndicators(.hidden)
            }
        }
        if !allowsAddingFriends {
            Text("You can suggest friends you share with the expense owner.")
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
        }
    }

    /// Keep the full picker in reach while scrolling recent contacts and existing participants.
    private func shortcuts(_ openAll: @escaping () -> Void) -> some View {
        let recent = choices.partners.prefix(5)
        let others = choices.partners.dropFirst(5).filter { selected.contains($0.id) }
        return HStack(alignment: .top, spacing: 8) {
            if !recent.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(recent) + others) { avatar($0) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            Button(action: openAll) {
                VStack(spacing: 5) {
                    Image(systemName: "person.2.fill")
                        .frame(width: 44, height: 44)
                        .background(HomeTheme.accent.opacity(0.12), in: Circle())
                    Text("All people")
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                }
                .frame(width: 88)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .foregroundStyle(HomeTheme.accent)
            .buttonStyle(LoamPressStyle())
            .accessibilityIdentifier("split-people")
        }
    }

    private func avatar(_ partner: SplitPartnerOption) -> some View {
        let picked = selected.contains(partner.id)
        return Button {
            togglePartner(partner)
        } label: {
            VStack(spacing: 5) {
                SelectableAvatar(userId: partner.id, name: partner.displayName, isSelected: picked, size: 44)
                Text(partner.displayName)
                    .font(.footnote.weight(picked ? .semibold : .regular))
                    .foregroundStyle(picked ? HomeTheme.accent : HomeTheme.text)
                    .lineLimit(partner.isPlaceholder ? 1 : 2)
                if partner.isPlaceholder {
                    HStack(spacing: 5) {
                        if needsPro(partner) { Image(systemName: "lock.fill") }
                        Text("No account")
                    }
                    .lineLimit(1)
                    .font(.caption2)
                    .foregroundStyle(HomeTheme.secondary)
                }
            }
            .frame(width: 88)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .accessibilityAddTraits(picked ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: picked)
    }

    private var addButton: some View {
        Button {
            LoamFeedback.tap()
            Keyboard.dismiss()
            showsAddFriend = true
        } label: {
            Label("Add person", systemImage: "person.badge.plus")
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
        let isSelected = selected.contains(partner.userId)
        return Button {
            togglePartner(partner)
        } label: {
            HStack(spacing: 12) {
                SelectableAvatar(userId: partner.id, name: partner.displayName, isSelected: isSelected, isDimmed: !isSelected)

                VStack(alignment: .leading, spacing: 2) {
                    Text(partner.displayName).foregroundStyle(.primary)
                        .lineLimit(partner.isPlaceholder ? 1 : 2)
                    if partner.isPlaceholder {
                        Text("No account").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                if needsPro(partner) { Image(systemName: "lock.fill").foregroundStyle(HomeTheme.secondary) }
            }
            .padding(.vertical, 6)
            .frame(minHeight: 48)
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
            && !selected.contains(partner.userId)
    }

    private func togglePartner(_ partner: SplitPartnerOption) {
        Keyboard.dismiss()
        let userId = partner.userId
        if selected.contains(userId) {
            LoamMotion.animate { _ = selected.remove(userId) }
        } else if needsPro(partner) {
            showsPaywall = true
        } else {
            partnerSearchText = ""
            LoamMotion.animate { _ = selected.insert(userId) }
        }
    }
}

enum AddPersonPlacement: String {
    static let key = "splitAddPersonPlacement"
    case secondary
    case toolbar
    case row
    case bottom
}

/// Keep membership local until Save so cancelling never resets a payer or a typed share.
struct SplitPeopleSelection: View {
    let choices: SplitPeopleChoices
    let allowsAddingFriends: Bool
    @Binding var saved: Set<UUID>
    @State private var selected: Set<UUID>
    @State private var showsPaywall = false
    @State private var showsAddFriend = false
    @Environment(\.dismiss) private var dismiss

    init(choices: SplitPeopleChoices, allowsAddingFriends: Bool, saved: Binding<Set<UUID>>) {
        self.choices = choices
        self.allowsAddingFriends = allowsAddingFriends
        _saved = saved
        _selected = State(initialValue: saved.wrappedValue)
    }

    #if DEBUG
    @AppStorage(AddPersonPlacement.key) private var placement = AddPersonPlacement.secondary
    #else
    private let placement = AddPersonPlacement.secondary
    #endif

    private func addPerson() {
        LoamFeedback.tap()
        Keyboard.dismiss()
        showsAddFriend = true
    }

    private var usesBottomBar: Bool { allowsAddingFriends && placement == .bottom }

    private func save() {
        saved = selected
        dismiss()
    }

    private var bottomBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { actions.fixedSize(horizontal: true, vertical: false) }
            VStack(spacing: 8) { actions }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder
    private var actions: some View {
        Button(action: addPerson) {
            Label("Add person", systemImage: "plus").labelStyle(.iconAndText)
        }
        .buttonStyle(.bordered)
        Button(action: save) { Text("Save") }
            .fontWeight(.semibold)
            .buttonStyle(.borderedProminent)
    }

    var body: some View {
        SplitDirectory(
            choices: choices, allowsAddingFriends: allowsAddingFriends, selected: $selected,
            showsPaywall: $showsPaywall, showsAddFriend: $showsAddFriend, standalone: true,
            pinnedAdd: allowsAddingFriends && placement == .row ? addPerson : nil,
            secondaryAdd: allowsAddingFriends && placement == .secondary ? addPerson : nil
        )
        .includingSelected
        .background(HomeTheme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { if usesBottomBar { bottomBar } }
        .navigationTitle("Choose people")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            if allowsAddingFriends && placement == .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add person", systemImage: "person.badge.plus", action: addPerson)
                        .labelStyle(.iconOnly)
                }
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
            if !usesBottomBar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: save) { Text("Save") }.fontWeight(.semibold)
                }
            }
        }
        .proPaywall(isPresented: $showsPaywall, source: "split_expense")
        .addFriendSheet(isPresented: $showsAddFriend, offersFollowUps: false) { friend in
            selected.insert(friend.userId)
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
                ForEach(options, id: \.userId) { Text($0.name).lineLimit(2).tag($0.userId) }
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
