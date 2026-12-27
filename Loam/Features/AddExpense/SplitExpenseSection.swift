import SwiftUI

struct SplitExpenseSection: View {
    let totalMinor: Int
    let myUserId: UUID
    let myDisplayName: String
    let availablePartners: [SplitPartnerOption]
    let currencyCode: String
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
    @Binding var splitMode: SplitExpenseMode
    @Binding var paidByUserId: UUID
    @Binding var participantPercentages: [UUID: Int]
    @Binding var participantAmountTexts: [UUID: String]

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var partnerSearchText = ""
    /// The share field being edited, so a tap anywhere on its row focuses it.
    @FocusState private var focusedShare: UUID?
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

    /// The picker's name for a mode. "All on…" names the person it puts the expense on.
    private func modeTitle(_ mode: SplitExpenseMode) -> String {
        guard mode == .allOnOne, let other = allOnTarget else { return mode.displayName }
        return String(localized: "All on \(displayName(for: other))")
    }

    /// The person who didn't pay: the only one "All on…" can put the expense on.
    private var allOnTarget: UUID? {
        let payerId = paidBySelection.wrappedValue
        return splitParticipants.first { $0.userId != payerId }?.userId
    }

    /// "All on…" only makes sense between two people: the payer puts the whole expense on the other one.
    private var availableSplitModes: [SplitExpenseMode] {
        SplitExpenseMode.allCases.filter { $0 != .allOnOne || splitParticipants.count == 2 }
    }

    /// The rows in the Shares section. "All on…" skips whoever paid, since the payer taking the whole
    /// expense would leave nobody owing them anything.
    private var shareRows: [SplitParticipantOption] {
        guard effectiveSplitMode == .allOnOne else { return splitParticipants }
        let payerId = paidBySelection.wrappedValue
        return splitParticipants.filter { $0.userId != payerId }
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
        .listRowBackground(HomeTheme.surface)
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
            .listRowBackground(HomeTheme.surface)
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
                .listRowBackground(HomeTheme.surface)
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
                .listRowBackground(HomeTheme.surface)
            } else if displayedRecent.isEmpty {
                Section {
                    EmptyView()
                } header: {
                    Text("Split with")
                } footer: {
                    peopleFooter
                }
                .listRowBackground(HomeTheme.surface)
            }
        }

        if isSplit {
            Section("Split method") {
                // Avoid `.menu` — it often fails to present inside nested sheets
                // (e.g. Suggest changes opened from Pending expenses).
                Picker("Method", selection: $splitMode) {
                    ForEach(availableSplitModes) { mode in
                        Text(modeTitle(mode)).tag(mode)
                    }
                }
                Picker("Paid by", selection: paidBySelection) {
                    ForEach(splitParticipants) { participant in
                        Text(displayName(for: participant.userId)).tag(participant.userId)
                    }
                }
                .id(paidByOptionsID)
            }
            .listRowBackground(HomeTheme.surface)
            .sensoryFeedback(.selection, trigger: splitMode)
            .onAppear(perform: clampPaidByToSplitParticipants)
            .onChange(of: paidByOptionsID) { _, _ in
                clampPaidByToSplitParticipants()
                if splitMode == .allOnOne, splitParticipants.count != 2 { splitMode = .equal }
                resetShareInputs()
            }
            .onChange(of: splitMode) { _, _ in
                prepareShareInputsIfNeeded()
            }
            .onChange(of: paidByUserId) { _, _ in
                if splitMode == .allOnOne { applyFullAmount() }
            }
            .onChange(of: totalMinor) { _, _ in
                if splitMode == .exactAmount || splitMode == .allOnOne {
                    resetShareInputs()
                }
            }

            // "All on…" has nothing to enter: the person who didn't pay takes the whole amount.
            if !splitParticipants.isEmpty, effectiveSplitMode != .allOnOne {
                Section(content: {
                    ForEach(shareRows) { participant in
                        shareEditor(participant)
                    }
                }, header: {
                    Text("Shares")
                }, footer: {
                    sharesFooter
                })
                .listRowBackground(HomeTheme.surface)
            }
        }
    }

    @ViewBuilder
    private func shareEditor(_ participant: SplitParticipantOption) -> some View {
        switch effectiveSplitMode {
        case .equal:
            HStack {
                participantLabel(participant)
                Spacer()
                if let share = computedShare(for: participant.userId) {
                    Text(formattedAmount(share.amountMinor))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        case .percentage:
            HStack {
                participantLabel(participant)
                Spacer()
                TextField("0", text: percentageBinding(for: participant.userId))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 72)
                    .focused($focusedShare, equals: participant.userId)
                    .selectsAllOnFocus()
                Text("%")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedShare = participant.userId }
        case .allOnOne:
            EmptyView()
        case .exactAmount:
            HStack {
                participantLabel(participant)
                Spacer()
                TextField("0,00", text: amountBinding(for: participant.userId))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 120)
                    .focused($focusedShare, equals: participant.userId)
                    .selectsAllOnFocus()
                Text(currencyCode)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedShare = participant.userId }
        }
    }

    private func participantLabel(_ participant: SplitParticipantOption) -> some View {
        HStack(spacing: 10) {
            AvatarView(userId: participant.userId, size: 26, name: participant.displayName)
            Text(displayName(for: participant.userId))
        }
    }

    private func percentageBinding(for userId: UUID) -> Binding<String> {
        Binding(
            get: { participantPercentages[userId].map(String.init) ?? "" },
            set: { newValue in
                setPercentage(newValue, for: userId)
            }
        )
    }

    /// Stores what was typed. With two people the other person's share is whatever is left of 100, so
    /// changing one share changes the other with it. That is written straight into the dictionary, not
    /// through the other field's binding, so the two can't trigger each other. Three or more people
    /// keep their own values and the footer shows what is left to assign.
    private func setPercentage(_ text: String, for userId: UUID) {
        let digits = text.filter(\.isNumber)
        // Three digits are enough for 0...100, and a longer run would overflow `Int`.
        let value = digits.isEmpty ? nil : min(Int(digits.prefix(3)) ?? 0, 100)
        participantPercentages[userId] = value
        guard participantIds.count == 2, let other = participantIds.first(where: { $0 != userId }) else { return }
        participantPercentages[other] = 100 - (value ?? 0)
    }

    private func amountBinding(for userId: UUID) -> Binding<String> {
        Binding(
            get: { participantAmountTexts[userId] ?? "" },
            set: { participantAmountTexts[userId] = Money.sanitizeTypingInput($0) }
        )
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

    private var effectiveSplitMode: SplitExpenseMode {
        splitMode
    }

    @ViewBuilder
    private var sharesFooter: some View {
        switch effectiveSplitMode {
        case .equal:
            if selectedPartnerUserIds.count == 1 {
                Text("Split 50/50 automatically.")
            } else {
                Text("Split equally among \(splitParticipants.count) people.")
            }
        case .percentage:
            if remainingPercentage == 0 {
                Text("All 100% of this expense is distributed across \(peopleCount(selectedPercentages.values.filter { $0 > 0 }.count)).")
            } else if remainingPercentage > 0 {
                Text("\(remainingPercentage)% of this expense is still unassigned. Add it to one or more shares before continuing.")
            } else {
                Text("Shares are \(-remainingPercentage)% over 100%. Reduce one or more shares before continuing.")
            }
        case .allOnOne:
            EmptyView()
        case .exactAmount:
            if totalMinor <= 0 {
                Text("Enter the expense amount to split it.")
            } else if remainingAmountMinor == 0 {
                Text("The full expense amount of \(formattedAmount(totalMinor)) is distributed across \(peopleCount(selectedAmountMinors.values.filter { $0 > 0 }.count)).")
            } else if remainingAmountMinor > 0 {
                Text("\(formattedAmount(remainingAmountMinor)) of this expense is still unassigned. Add it to one or more shares before continuing.")
            } else {
                Text("Shares exceed the expense total by \(formattedAmount(-remainingAmountMinor)). Reduce one or more shares before continuing.")
            }
        }
    }

    /// Only people with a share count; someone at 0% takes no part of the expense.
    private func peopleCount(_ count: Int) -> String {
        String(localized: "\(count) people")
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

    private var participantIds: [UUID] {
        splitParticipants.map(\.userId)
    }

    private var selectedPercentages: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: participantIds.compactMap { userId in
            participantPercentages[userId].map { (userId, $0) }
        })
    }

    private var selectedAmountMinors: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: participantIds.compactMap { userId in
            guard let text = participantAmountTexts[userId],
                  let amount = Money(majorString: text)?.amountMinor else { return nil }
            return (userId, amount)
        })
    }

    private var remainingPercentage: Int {
        100 - selectedPercentages.values.reduce(0, +)
    }

    private var remainingAmountMinor: Int {
        totalMinor - selectedAmountMinors.values.reduce(0, +)
    }

    private func formattedAmount(_ amountMinor: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: amountMinor, currencyCode: currencyCode))
    }

    private func computedShare(for userId: UUID) -> SplitCalculator.Share? {
        computedShares?.first(where: { $0.userId == userId })
    }

    private var computedShares: [SplitCalculator.Share]? {
        guard isSplit, totalMinor > 0, validationError == nil else { return nil }

        switch effectiveSplitMode {
        case .equal:
            return SplitCalculator.split(
                totalMinor: totalMinor,
                mode: .equal,
                myUserId: myUserId,
                partnerUserIds: Array(selectedPartnerUserIds),
                paidByUserId: paidByUserId
            )
        case .percentage:
            return SplitCalculator.split(
                totalMinor: totalMinor,
                mode: .percentage,
                myUserId: myUserId,
                partnerUserIds: Array(selectedPartnerUserIds),
                paidByUserId: paidByUserId,
                participantPercentages: participantPercentages
            )
        case .exactAmount, .allOnOne:
            return SplitCalculator.split(
                totalMinor: totalMinor,
                mode: .exactAmount,
                myUserId: myUserId,
                partnerUserIds: Array(selectedPartnerUserIds),
                paidByUserId: paidByUserId,
                participantExactAmountMinors: selectedAmountMinors
            )
        }
    }

    private func prepareShareInputsIfNeeded() {
        let ids = Set(participantIds)
        participantPercentages = participantPercentages.filter { ids.contains($0.key) }
        participantAmountTexts = participantAmountTexts.filter { ids.contains($0.key) }

        switch effectiveSplitMode {
        case .equal:
            break
        case .percentage:
            // Initialize only when participant fields are missing. An entered total
            // above or below 100% is valid editing state and must not be replaced.
            if participantPercentages.count != ids.count {
                setEqualPercentages()
            }
        case .exactAmount:
            // Preserve incomplete and over-allocated values while the user edits.
            if participantAmountTexts.count != ids.count {
                setEqualAmounts()
            }
        case .allOnOne:
            applyFullAmount()
        }
    }

    private func resetShareInputs() {
        switch effectiveSplitMode {
        case .equal:
            break
        case .percentage:
            setEqualPercentages()
        case .exactAmount:
            setEqualAmounts()
        case .allOnOne:
            applyFullAmount()
        }
    }

    /// Puts the whole amount on the person who didn't pay and 0 on the payer.
    private func applyFullAmount() {
        guard totalMinor > 0, !participantIds.isEmpty else {
            participantAmountTexts = [:]
            return
        }
        let target = allOnTarget ?? participantIds[0]
        participantAmountTexts = Dictionary(uniqueKeysWithValues: participantIds.map { id in
            (id, MoneyFormatter.editableAmount(from: Money(
                amountMinor: id == target ? totalMinor : 0, currencyCode: currencyCode
            )))
        })
    }

    private func setEqualPercentages() {
        guard !participantIds.isEmpty else {
            participantPercentages = [:]
            return
        }
        let base = 100 / participantIds.count
        participantPercentages = Dictionary(uniqueKeysWithValues: participantIds.map { ($0, base) })
        let remainderRecipient = participantIds.contains(paidByUserId) ? paidByUserId : participantIds[0]
        participantPercentages[remainderRecipient, default: 0] += 100 - (base * participantIds.count)
    }

    private func setEqualAmounts() {
        guard totalMinor > 0, !participantIds.isEmpty else {
            participantAmountTexts = [:]
            return
        }
        let shares = SplitCalculator.equal(
            totalMinor: totalMinor,
            participants: participantIds,
            paidByUserId: paidByUserId
        )
        participantAmountTexts = Dictionary(uniqueKeysWithValues: shares.map {
            ($0.userId, MoneyFormatter.editableAmount(from: Money(amountMinor: $0.amountMinor, currencyCode: currencyCode)))
        })
    }

    var validationError: String? {
        Self.validationError(
            totalMinor: totalMinor,
            selectedPartnerCount: selectedPartnerUserIds.count,
            requiresPartner: requiresPartner,
            splitMode: effectiveSplitMode,
            participantUserIds: participantIds,
            participantPercentages: participantPercentages,
            participantAmountTexts: participantAmountTexts
        )
    }

    static func validationError(
        totalMinor: Int,
        selectedPartnerCount: Int,
        requiresPartner: Bool = false,
        splitMode: SplitExpenseMode,
        participantUserIds: [UUID],
        participantPercentages: [UUID: Int],
        participantAmountTexts: [UUID: String]
    ) -> String? {
        if selectedPartnerCount == 0 {
            return requiresPartner ? String(localized: "Select at least one person to split with.") : nil
        }
        guard totalMinor > 0 else { return String(localized: "Enter a valid amount.") }

        switch splitMode {
        case .equal:
            return nil
        case .percentage:
            let percentages = participantUserIds.compactMap { participantPercentages[$0] }
            guard percentages.count == participantUserIds.count,
                  percentages.allSatisfy({ $0 >= 0 }) else {
                return String(localized: "Enter a percentage for every person.")
            }
            guard percentages.reduce(0, +) == 100 else {
                return String(localized: "Percentage shares must total 100%.")
            }
            return nil
        case .exactAmount, .allOnOne:
            let amounts = participantUserIds.compactMap { userId in
                participantAmountTexts[userId].flatMap { Money(majorString: $0)?.amountMinor }
            }
            guard amounts.count == participantUserIds.count else {
                return String(localized: "Enter an amount for every person.")
            }
            guard amounts.reduce(0, +) == totalMinor else {
                return String(localized: "Exact shares must total the expense amount.")
            }
            return nil
        }
    }
}

private struct SplitParticipantOption: Identifiable {
    let userId: UUID
    let displayName: String

    var id: UUID { userId }
}
