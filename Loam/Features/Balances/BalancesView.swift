import SwiftUI

struct BalancesView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var balanceStore: BalanceStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showAddFriend = false

    private var snapshot: BalanceSnapshot { balanceStore.snapshot }
    private var debts: [PersonBalance] { snapshot.balances.filter { $0.amountMinor < 0 } }
    private var credits: [PersonBalance] { snapshot.balances.filter { $0.amountMinor > 0 } }

    /// Connections with nothing outstanding, so their history stays one tap away.
    private var settledPeople: [SplitPartnerOption] {
        let open = Set(snapshot.balances.map(\.personId))
        return connectionStore.connections.filter { !open.contains($0.userId) }
    }

    private var isEmpty: Bool { snapshot.balances.isEmpty && connectionStore.connections.isEmpty }

    /// True from the first frame until the first load ends, so neither the empty state nor a
    /// half-filled list shows before the balances arrive.
    private var showsSkeleton: Bool {
        guard snapshot.balances.isEmpty else { return false }
        return !balanceStore.hasLoaded || waitsForFriends
    }

    /// With no balances, the empty state depends on friends too, so wait for their first load.
    /// A failed request or demo mode (no backend) stops the wait.
    private var waitsForFriends: Bool {
        !connectionStore.hasLoadedConnections
            && connectionStore.lastError == nil
            && SupabaseClientProvider.shared != nil
    }

    var body: some View {
        NavigationStack {
            List {
                if showsSkeleton {
                    Section {
                        BalancesHeroSkeleton()
                            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 18, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    Section {
                        SkeletonRows(count: 3, leading: .avatar(40))
                    }
                    .listRowBackground(HomeTheme.surface)
                } else if isEmpty {
                    Section { emptyState }
                    .listRowBackground(HomeTheme.surface)
                } else {
                    if snapshot.balances.isEmpty {
                        Section { settled }.listRowBackground(Color.clear)
                    }
                    if !snapshot.awaiting.isEmpty {
                        Section {
                            awaitingSummary
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    peopleSection(String(localized: "To receive"), balances: credits, totals: snapshot.owedToYou, symbol: "arrow.down.left")
                    peopleSection(String(localized: "To repay"), balances: debts, totals: snapshot.youOwe, symbol: "arrow.up.right")

                    if !snapshot.balances.isEmpty {
                        Text("Tap a person to record a repayment. Repayments don’t change your spending.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }

                    if !settledPeople.isEmpty {
                        Section {
                            ForEach(settledPeople) { person in
                                NavigationLink(value: BalancePerson(personId: person.userId, displayName: person.displayName)) {
                                    BalancePersonRow(
                                        personId: person.userId,
                                        name: person.displayName,
                                        caption: String(localized: "Settled up"),
                                        captionColor: HomeTheme.tertiary,
                                        awaitingNote: awaitingNote(for: person.userId)
                                    ) {
                                        EmptyView()
                                    }
                                }
                            }
                        } header: {
                            sectionHeader(String(localized: "Settled up"))
                        }
                        .listRowBackground(HomeTheme.surface)
                    }
                }
            }
            .readableContentWidth()
            .listStyle(.insetGrouped)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsSkeleton)
            .contentMargins(.top, 2, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Balances")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: BalancePerson.self) { person in
                PersonBalanceView(person: person)
            }
            .toolbar {
                MainTools()
                if !isEmpty && !showsSkeleton {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            LoamFeedback.tap()
                            showAddFriend = true
                        } label: {
                            Label("Add a friend", systemImage: "person.badge.plus")
                        }
                    }
                }
            }
            .task(id: authSession.userId) { await balanceStore.loadIfNeeded(userId: authSession.userId) }
            .refreshable { await balanceStore.refresh(userId: authSession.userId) }
            // Others accept shares and record repayments while the app is in the background.
            .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await balanceStore.refresh(userId: authSession.userId) } } }
        }
        .sheet(isPresented: $showAddFriend) {
            NavigationStack {
                AddFriendView { _ in }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAddFriend = false }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func peopleSection(_ title: String, balances: [PersonBalance], totals: [Money], symbol: String) -> some View {
        if !balances.isEmpty {
            Section {
                ForEach(balances) { balance in
                    NavigationLink(value: BalancePerson(personId: balance.personId, displayName: balance.displayName)) {
                        BalancePersonRow(
                            personId: balance.personId,
                            name: balance.displayName,
                            caption: balance.direction,
                            captionColor: HomeTheme.secondary,
                            awaitingNote: awaitingNote(for: balance.personId, currencyCode: balance.currencyCode)
                        ) {
                            Text(MoneyFormatter.string(from: balance.money))
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(HomeTheme.text)
                        }
                    }
                }
            } header: {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout())
                layout {
                    Label(title, systemImage: symbol)
                        .font(.system(.headline, design: .rounded))
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing) {
                        ForEach(totals, id: \.currencyCode) { money in
                            Text(MoneyFormatter.string(from: money))
                                .font(.system(.title, design: .rounded).bold())
                                .foregroundStyle(HomeTheme.text)
                        }
                    }
                }
                .textCase(nil)
                .listRowInsets(EdgeInsets())
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
        }
    }

    /// Expenses you paid still count toward balances only once the other person accepts them.
    private var awaitingSummary: some View {
        let amounts = snapshot.awaitingTotals.map { MoneyFormatter.string(from: $0) }.joined(separator: " + ")
        return HStack(spacing: 6) {
            Image(systemName: "hourglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.accent)
                .accessibilityHidden(true)
            Text("\(amounts) waiting for friends to accept")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(HomeTheme.secondary)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint("Not counted in balances until accepted")
    }

    /// A person has a balance row per currency, so each row shows its own currency, and the
    /// person's first row also takes currencies with nothing accepted yet. The settled row shows them all.
    private func awaitingNote(for personId: UUID, currencyCode: String? = nil) -> String? {
        let rows = snapshot.balances.filter { $0.personId == personId }
        let balanceCurrencies = Set(rows.map { $0.currencyCode.uppercased() })
        let isFirstRow = rows.first?.currencyCode.uppercased() == currencyCode?.uppercased()
        let awaiting = snapshot.awaiting(from: personId).filter { pending in
            guard let currencyCode else { return true }
            let pendingCurrency = pending.currencyCode.uppercased()
            return pendingCurrency == currencyCode.uppercased() || (isFirstRow && !balanceCurrencies.contains(pendingCurrency))
        }
        guard !awaiting.isEmpty else { return nil }
        let amounts = awaiting.map { MoneyFormatter.string(from: $0.money) }.joined(separator: " + ")
        return String(localized: "\(amounts) awaiting acceptance")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
    }

    private var emptyState: some View {
        LoamEmptyState(
            title: String(localized: "No balances yet"),
            message: String(localized: "Connect with a friend using a code, then split an expense with them. Once they accept it, who owes whom shows up here."),
            systemImage: "person.2"
        ) {
            Button {
                showAddFriend = true
            } label: {
                Label("Add a friend", systemImage: "person.badge.plus")
                    .fontWeight(.semibold)
            }
        }
    }
}

// MARK: - Hero

/// Stands in for the hero while balances load, matching its caption and amount layout.
private struct BalancesHeroSkeleton: View {
    var body: some View {
        VStack(spacing: 14) {
            Capsule().frame(width: 130, height: 13)
            Capsule().frame(width: 190, height: 42)
        }
        .foregroundStyle(HomeTheme.tileEmpty)
        .frame(maxWidth: .infinity)
        .skeletonPulse()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading balances")
    }
}

private extension BalancesView {
    var settled: some View {
        VStack(spacing: 10) {
            CategoryIconTile(systemImage: "checkmark.seal.fill", color: .green, size: 64)
            Text("All settled up")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(HomeTheme.text)
            Text("Nobody owes anything right now. Open a friend to see what you’ve shared.")
                .font(.subheadline)
                .foregroundStyle(HomeTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows

private struct BalancePersonRow<Trailing: View>: View {
    let personId: UUID
    let name: String
    let caption: String
    let captionColor: Color
    /// Shares this person hasn't accepted yet, which the balance leaves out.
    var awaitingNote: String? = nil
    @ViewBuilder var trailing: Trailing

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                AvatarView(userId: personId, size: 40, name: name)
                    .accessibilityHidden(true)

                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(.system(.body, design: .rounded).weight(.medium))
                            .foregroundStyle(HomeTheme.text)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        Text(caption)
                            .font(.system(.caption, design: .rounded).weight(.medium))
                            .foregroundStyle(captionColor)
                    }

                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    trailing.fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                }
            }

            // Full width under the name, so the note isn't squeezed beside the amount.
            if let awaitingNote {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "hourglass")
                        .imageScale(.small)
                    Text(awaitingNote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundStyle(.orange)
                .padding(.leading, 52)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your history with \(name)")
    }
}

#Preview {
    BalancesView().environmentObject(AuthSession()).environmentObject(BalanceStore()).environmentObject(ConnectionStore())
}
