import SwiftUI

struct BalancesView: View {
    /// Off while a person's balance covers the list.
    var showsMainScreen: Binding<Bool> = .constant(true)

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var balanceStore: BalanceStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAddFriend = false

    private var snapshot: BalanceSnapshot { balanceStore.snapshot }
    private var debts: [PersonBalance] { snapshot.balances.filter { $0.amountMinor < 0 } }
    private var credits: [PersonBalance] { snapshot.balances.filter { $0.amountMinor > 0 } }

    /// Connections with nothing outstanding, so their history stays one tap away.
    private var settledPeople: [SplitPartnerOption] {
        let open = Set(snapshot.balances.map(\.personId))
        return connectionStore.connections.filter { !open.contains($0.userId) }
    }

    private var isEmpty: Bool {
        snapshot.balances.isEmpty && (snapshot.managed ?? []).isEmpty && connectionStore.connections.isEmpty
    }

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
                    Section {
                        BalancesHero(snapshot: snapshot)
                            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: snapshot.balances.isEmpty ? 8 : 18, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        if !snapshot.awaiting.isEmpty {
                            awaitingSummary
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: snapshot.balances.isEmpty ? 8 : 14, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    peopleSection(String(localized: "Owed to you"), balances: credits)
                    peopleSection(String(localized: "You owe"), balances: debts)
                    managedSection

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
            .onAppear { showsMainScreen.wrappedValue = true }
            .onDisappear { showsMainScreen.wrappedValue = false }
            .navigationTitle("Balances")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: BalancePerson.self) { person in
                PersonBalanceView(person: person)
            }
            .toolbar {
                if !isEmpty && !showsSkeleton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            LoamFeedback.tap()
                            showAddFriend = true
                        } label: {
                            Label("Add a friend", systemImage: "person.badge.plus")
                        }
                        .tint(HomeTheme.text)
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
                                .tint(HomeTheme.text)
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func peopleSection(_ title: String, balances: [PersonBalance]) -> some View {
        if !balances.isEmpty {
            Section {
                ForEach(balances) { balance in
                    NavigationLink(value: BalancePerson(personId: balance.personId, displayName: balance.displayName)) {
                        BalancePersonRow(
                            personId: balance.personId,
                            name: balance.displayName,
                            caption: balance.direction,
                            captionColor: BalanceTone.color(for: balance.amountMinor),
                            awaitingNote: awaitingNote(for: balance.personId, currencyCode: balance.currencyCode)
                        ) {
                            amount(balance.money)
                        }
                    }
                }
            } header: {
                sectionHeader(title)
            }
            .listRowBackground(HomeTheme.surface)
        }
    }

    /// Debts of people without an account whom the viewer added. They belong to others, so there is nothing to open or settle.
    @ViewBuilder
    private var managedSection: some View {
        if let managed = snapshot.managed, !managed.isEmpty {
            Section {
                ForEach(managed) { balance in
                    BalancePersonRow(
                        personId: balance.fromUserId,
                        name: balance.fromName,
                        caption: String(localized: "Owes \(balance.toName)"),
                        captionColor: HomeTheme.secondary,
                        opensHistory: false
                    ) {
                        amount(balance.money)
                    }
                }
            } header: {
                sectionHeader(String(localized: "People without an account"))
            } footer: {
                Text("What people you added and others owe each other. The other person records repayments.")
            }
            .listRowBackground(HomeTheme.surface)
        }
    }

    private func amount(_ money: Money) -> some View {
        Text(MoneyFormatter.string(from: money))
            .font(.system(.body, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(HomeTheme.text)
    }

    /// Expenses you paid still count toward balances only once the other person accepts them.
    private var awaitingSummary: some View {
        let amounts = snapshot.awaitingTotals.map { MoneyFormatter.string(from: $0) }.joined(separator: " + ")
        return HStack(spacing: 6) {
            Image(systemName: "hourglass")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityHidden(true)
            Text("\(amounts) waiting for friends to accept")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity)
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

/// The net position across everyone.
private struct BalancesHero: View {
    let snapshot: BalanceSnapshot

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct CurrencyPosition: Identifiable {
        let currencyCode: String
        let owedMinor: Int
        let oweMinor: Int
        var id: String { currencyCode }
        var netMinor: Int { owedMinor - oweMinor }
    }

    /// The default currency first, so the hero leads with the one people use.
    private var positions: [CurrencyPosition] {
        let codes = Set(snapshot.owedToYou.map(\.currencyCode) + snapshot.youOwe.map(\.currencyCode))
        let preferred = AppPreferences.defaultCurrencyCode
        return codes.sorted { ($0 == preferred ? 0 : 1, $0) < ($1 == preferred ? 0 : 1, $1) }.map { code in
            CurrencyPosition(
                currencyCode: code,
                owedMinor: snapshot.owedToYou.first { $0.currencyCode == code }?.amountMinor ?? 0,
                oweMinor: snapshot.youOwe.first { $0.currencyCode == code }?.amountMinor ?? 0
            )
        }
    }

    var body: some View {
        if let primary = positions.first {
            VStack(spacing: 18) {
                net(primary)
                if positions.count > 1 {
                    otherCurrencies(Array(positions.dropFirst()))
                }
            }
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: snapshot)
        } else {
            settled
        }
    }

    private func net(_ position: CurrencyPosition) -> some View {
        let money = Money(amountMinor: abs(position.netMinor), currencyCode: position.currencyCode)
        return VStack(spacing: 4) {
            Text(netTitle(position.netMinor))
                .font(.system(.subheadline, design: .rounded).weight(.medium))
                .foregroundStyle(HomeTheme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(MoneyFormatter.heroAmount(from: money))
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.text)
                    .contentTransition(.numericText(value: Double(money.amountMinor)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(position.currencyCode)
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(HomeTheme.secondary)
            }
            .padding(.horizontal, 28)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(netTitle(position.netMinor)), \(MoneyFormatter.string(from: money))")
    }

    private func netTitle(_ netMinor: Int) -> String {
        if netMinor > 0 { return String(localized: "You’re owed overall") }
        if netMinor < 0 { return String(localized: "You owe overall") }
        return String(localized: "You’re even overall")
    }

    private func otherCurrencies(_ others: [CurrencyPosition]) -> some View {
        HStack(spacing: 8) {
            ForEach(others) { position in
                let money = Money(amountMinor: abs(position.netMinor), currencyCode: position.currencyCode)
                let amount = MoneyFormatter.string(from: money)
                Text(position.netMinor < 0 ? "You owe \(amount)" : "Owed \(amount)")
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(BalanceTone.color(for: position.netMinor))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(BalanceTone.color(for: position.netMinor).opacity(0.12), in: Capsule())
            }
        }
    }

    private var settled: some View {
        VStack(spacing: 10) {
            CategoryIconTile(systemImage: "checkmark.seal.fill", color: .green, size: 64)
            Text("All settled up")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(HomeTheme.text)
            Text(snapshot.managed?.isEmpty == false
                ? "You don’t owe anyone, and nobody owes you."
                : "Nobody owes anything right now. Open a friend to see what you’ve shared.")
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
    var opensHistory = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                AvatarView(userId: personId, size: 40, name: name)

                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(.body, design: .rounded).weight(.medium))
                        .foregroundStyle(HomeTheme.text)
                        .lineLimit(2)
                    Text(caption)
                        .font(.system(.caption, design: .rounded).weight(.medium))
                        .foregroundStyle(captionColor)
                }

                Spacer(minLength: 8)

                // The amount never wraps; the name takes a second line instead.
                trailing
                    .fixedSize(horizontal: true, vertical: false)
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
        .accessibilityHint(opensHistory ? Text("Shows your history with \(name)") : Text(verbatim: ""))
    }
}

#Preview {
    BalancesView().environmentObject(AuthSession()).environmentObject(BalanceStore()).environmentObject(ConnectionStore())
}
