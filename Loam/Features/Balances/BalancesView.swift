import SwiftUI

struct BalancesView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var balanceStore: BalanceStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var exchangeRates = ExchangeRateStore.shared
    @AppStorage(AppPreferences.defaultCurrencyKey) private var defaultCurrency = AppPreferences.fallbackCurrencyCode
    @State private var showAddFriend = false

    private var snapshot: BalanceSnapshot { balanceStore.snapshot }
    private var netBalances: [NetBalance] { snapshot.netBalances(in: defaultCurrency, rates: exchangeRates.rates) }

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
            && SupabaseConfig.isConfigured
    }

    @State private var listHeight: CGFloat = 0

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
                        SkeletonRows(count: 3, showsCaption: false)
                    }
                    .listRowCard()
                } else if isEmpty {
                    Section { emptyState.centeredEmptyState(listHeight: listHeight) }
                    .emptyStateRow()
                } else {
                    Section {
                        BalancesHero(balances: netBalances, hasManaged: snapshot.managed?.isEmpty == false)
                            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: !snapshot.awaiting.isEmpty ? 10 : snapshot.balances.isEmpty ? 8 : 18, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        if !snapshot.awaiting.isEmpty {
                            awaitingSummary
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: snapshot.balances.isEmpty ? 8 : 14, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    peopleSection(String(localized: "Owed to you"), balances: netBalances.filter { $0.balance.amountMinor > 0 })
                    peopleSection(String(localized: "You owe"), balances: netBalances.filter { $0.balance.amountMinor < 0 })
                    managedSection

                    if !settledPeople.isEmpty {
                        Section {
                            ForEach(settledPeople) { person in
                                NavigationLink(value: BalancePerson(personId: person.userId, displayName: person.displayName)) {
                                    BalancePersonRow(
                                        personId: person.userId,
                                        name: person.displayName,
                                        standing: String(localized: "Settled up"),
                                        awaiting: awaiting(from: person.userId)
                                    )
                                }
                            }
                        } header: {
                            sectionHeader(String(localized: "Settled up"))
                        }
                        .listRowCard()
                    }
                }
            }
            .readableContentWidth()
            .listStyle(.insetGrouped)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsSkeleton)
            .contentMargins(.top, 2, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .readsVisibleHeight($listHeight)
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
            .task(id: [authSession.userId?.uuidString, String(balanceStore.staleEpoch)]) { await balanceStore.loadIfNeeded(userId: authSession.userId) }
            .refreshable { await balanceStore.refresh(userId: authSession.userId) }
            // Others accept shares and record repayments while the app is in the background.
            .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await balanceStore.refresh(userId: authSession.userId) } } }
        }
        .addFriendSheet(isPresented: $showAddFriend)
    }

    @ViewBuilder
    private func peopleSection(_ title: String, balances: [NetBalance]) -> some View {
        if !balances.isEmpty {
            Section {
                ForEach(balances) { net in
                    let balance = net.balance
                    NavigationLink(value: BalancePerson(personId: balance.personId, displayName: balance.displayName)) {
                        BalancePersonRow(
                            personId: balance.personId,
                            name: balance.displayName,
                            standing: balance.direction,
                            money: balance.money,
                            isConverted: net.isConverted,
                            color: BalanceTone.color(for: balance.amountMinor),
                            awaiting: awaiting(from: balance.personId, currencyCode: net.isConverted ? nil : balance.currencyCode)
                        )
                    }
                }
            } header: {
                sectionHeader(title)
            }
            .listRowCard()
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
                        standing: String(localized: "Owes \(balance.toName)"),
                        showsStanding: true,
                        money: balance.money,
                        opensHistory: false
                    )
                }
            } header: {
                sectionHeader(String(localized: "People without an account"))
            } footer: {
                Text("What people you added and others owe each other. The other person records repayments.")
            }
            .listRowCard()
        }
    }

    /// Expenses you paid still count toward balances only once the other person accepts them. Several currencies,
    /// or an amount too long for one line, give way to how many friends still have to accept.
    private var awaitingSummary: some View {
        let friends = Set(snapshot.awaiting.map(\.personId)).count
        return HStack(spacing: IconAndTextLabelStyle.spacing) {
            Image(systemName: "hourglass")
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                if snapshot.awaitingTotals.count == 1, let total = snapshot.awaitingTotals.first {
                    Text("\(MoneyFormatter.string(from: total)) waiting for friends to accept")
                }
                Text("\(friends) friends still to accept")
                    .minimumScaleFactor(0.6)
            }
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
        }
        .font(.system(.subheadline, design: .rounded).weight(.semibold))
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity)
        .accessibilityHint("Not counted in balances until accepted")
    }

    /// A person has a balance row per currency, so each row shows its own currency, and the
    /// person's first row also takes currencies with nothing accepted yet. Settled and converted rows show them all.
    private func awaiting(from personId: UUID, currencyCode: String? = nil) -> [Money] {
        let rows = snapshot.balances.filter { $0.personId == personId }
        let balanceCurrencies = Set(rows.map { $0.currencyCode.uppercased() })
        let isFirstRow = rows.first?.currencyCode.uppercased() == currencyCode?.uppercased()
        return snapshot.awaiting(from: personId).filter { pending in
            guard let currencyCode else { return true }
            let pendingCurrency = pending.currencyCode.uppercased()
            return pendingCurrency == currencyCode.uppercased() || (isFirstRow && !balanceCurrencies.contains(pendingCurrency))
        }
        .map(\.money)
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
            illustration: .emptyBalances
        ) {
            Button {
                showAddFriend = true
            } label: {
                Label("Add a friend", systemImage: "person.fill.badge.plus")
                    .labelStyle(.iconAndText)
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

/// The net position across everyone, adding up the same lines as the list below it.
private struct BalancesHero: View {
    let balances: [NetBalance]
    let hasManaged: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct CurrencyPosition: Identifiable {
        let currencyCode: String
        let netMinor: Int
        /// Part of it was converted from another currency.
        let isConverted: Bool
        var id: String { currencyCode }
    }

    /// The default currency first, so the hero leads with the one people use.
    private var positions: [CurrencyPosition] {
        let byCurrency = Dictionary(grouping: balances) { $0.balance.currencyCode.uppercased() }
        let preferred = AppPreferences.defaultCurrencyCode
        return byCurrency.sorted { ($0.key == preferred ? 0 : 1, $0.key) < ($1.key == preferred ? 0 : 1, $1.key) }.map { code, rows in
            CurrencyPosition(
                currencyCode: code,
                netMinor: rows.reduce(0) { $0 + $1.balance.amountMinor },
                isConverted: rows.contains(where: \.isConverted)
            )
        }
    }

    var body: some View {
        if let primary = positions.first {
            VStack(spacing: 8) {
                net(primary)
                if positions.count > 1 {
                    otherCurrencies(Array(positions.dropFirst()))
                }
            }
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: balances)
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
                Text(ConvertedAmount.marked(MoneyFormatter.heroAmount(from: money), isConverted: position.isConverted))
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
        .accessibilityLabel("\(netTitle(position.netMinor)), \(ConvertedAmount.spoken(MoneyFormatter.string(from: money), isConverted: position.isConverted))")
    }

    private func netTitle(_ netMinor: Int) -> String {
        if netMinor > 0 { return String(localized: "You’re owed overall") }
        if netMinor < 0 { return String(localized: "You owe overall") }
        return String(localized: "You’re even overall")
    }

    private func otherCurrencies(_ others: [CurrencyPosition]) -> some View {
        Text(others.enumerated().reduce(into: AttributedString()) { line, other in
            if other.offset > 0 { line += AttributedString(" · ") }
            line += standing(other.element)
        })
        .font(.system(.subheadline, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(HomeTheme.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
    }

    /// "Owed 42 €", with only the amount in the color of its direction.
    private func standing(_ position: CurrencyPosition) -> AttributedString {
        let money = Money(amountMinor: abs(position.netMinor), currencyCode: position.currencyCode)
        let amount = ConvertedAmount.marked(MoneyFormatter.string(from: money), isConverted: position.isConverted)
        var text = AttributedString(position.netMinor < 0 ? String(localized: "You owe \(amount)") : String(localized: "Owed \(amount)"))
        if let range = text.range(of: amount) {
            text[range].foregroundColor = BalanceTone.color(for: position.netMinor)
            text[range].font = .system(.subheadline, design: .rounded).weight(.semibold)
        }
        return text
    }

    private var settled: some View {
        VStack(spacing: 10) {
            CategoryIconTile(systemImage: "checkmark.seal.fill", color: .green, size: 64)
            Text("All settled up")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(HomeTheme.text)
            Text(hasManaged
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

/// A person and what's between you. The section says who owes whom and the amount's color repeats it, so only
/// VoiceOver hears it on the row, unless the section can't say it (`showsStanding`).
private struct BalancePersonRow: View {
    let personId: UUID
    let name: String
    let standing: String
    var showsStanding = false
    var money: Money?
    /// The amount offsets debts in different currencies, so it's marked as approximate.
    var isConverted = false
    var color: Color = HomeTheme.text
    /// Shares this person hasn't accepted yet, which the balance leaves out.
    var awaiting: [Money] = []
    var opensHistory = true

    var body: some View {
        ListRowLayout {
            ListMark(.person(personId, name: name))
        } content: {
            Text(name)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(HomeTheme.text)
                .lineLimit(2)
            if showsStanding {
                Text(standing)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(HomeTheme.secondary)
            }
        } trailing: {
            // Amounts never wrap; the name takes a second line instead.
            VStack(alignment: .trailing, spacing: 2) {
                if let money {
                    Text(ConvertedAmount.marked(MoneyFormatter.string(from: money), isConverted: isConverted))
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .foregroundStyle(color)
                }
                if isConverted {
                    Text("Converted")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(HomeTheme.secondary)
                }
                ForEach(awaiting, id: \.currencyCode) { pending in
                    Text("+ \(MoneyFormatter.string(from: pending)) pending")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(HomeTheme.secondary)
                }
            }
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(opensHistory ? Text("Shows your history with \(name)") : Text(verbatim: ""))
    }

    private var accessibilityText: String {
        var parts = [name, standing]
        if let money { parts.append(ConvertedAmount.spoken(MoneyFormatter.string(from: money), isConverted: isConverted)) }
        if isConverted { parts.append(String(localized: "Converted")) }
        if !awaiting.isEmpty {
            let amounts = awaiting.map { MoneyFormatter.string(from: $0) }.joined(separator: " + ")
            parts.append(String(localized: "\(amounts) awaiting acceptance"))
        }
        return parts.joined(separator: ", ")
    }
}

#Preview {
    BalancesView().environmentObject(AuthSession()).environmentObject(BalanceStore()).environmentObject(ConnectionStore())
}
