import SwiftUI

/// Someone the viewer shares expenses with, opened from Balances.
struct BalancePerson: Hashable {
    let personId: UUID
    let displayName: String
}

/// One person's profile: where the two of you stand, and every shared
/// expense and repayment between you.
struct PersonBalanceView: View {
    let person: BalancePerson

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var balanceStore: BalanceStore
    @EnvironmentObject private var expenseStore: ExpenseStore
    @ObservedObject private var exchangeRates = ExchangeRateStore.shared
    @AppStorage(AppPreferences.defaultCurrencyKey) private var defaultCurrency = AppPreferences.fallbackCurrencyCode
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedHistory: [BalanceHistoryEntry]?
    @State private var hasLoaded = false
    /// Bumped by every load; only the newest may update the screen.
    @State private var historyRequest = 0
    @State private var loadError: String?
    @State private var showsRepayment = false
    @State private var openingExpenseId: UUID?
    @State private var selectedExpense: ExpenseRecord?
    @State private var hasStarted = false
    @State private var listHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0

    private struct LoadTrigger: Equatable {
        let snapshot: BalanceSnapshot
        let staleEpoch: Int
    }

    /// What this screen loaded, or the last copy from an earlier visit until a load succeeds.
    private var history: [BalanceHistoryEntry] {
        loadedHistory ?? balanceStore.cachedHistory(with: person.personId) ?? []
    }

    private var hasHistory: Bool {
        hasLoaded || balanceStore.cachedHistory(with: person.personId) != nil
    }

    private var balances: [PersonBalance] {
        balanceStore.snapshot.balances.filter { $0.personId == person.personId }
    }

    private var netBalances: [NetBalance] {
        balanceStore.snapshot.netBalances(in: defaultCurrency, rates: exchangeRates.rates).filter { $0.balance.personId == person.personId }
    }

    /// What this person hasn't accepted yet. Balances leave it out, so it can't be repaid until they accept.
    private var awaitingText: String? {
        let awaiting = balanceStore.snapshot.awaiting(from: person.personId)
        guard !awaiting.isEmpty else { return nil }
        let amounts = awaiting.map { MoneyFormatter.string(from: $0.money) }.joined(separator: " + ")
        return String(localized: "\(amounts) awaiting acceptance")
    }

    var body: some View {
        List {
            Section {
                header
                    .readsHeight($headerHeight)
                    .listRowInsets(EdgeInsets(top: 20, leading: 0, bottom: 16, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            historySections
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .contentMargins(.top, 2, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .readsVisibleHeight($listHeight)
        .navigationTitle(person.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The name and face appear once, up here, so the page below can lead with the balance.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AvatarView(userId: person.personId, size: 28, name: person.displayName)
                        .accessibilityHidden(true)
                    Text(person.displayName)
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(HomeTheme.text)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
        }
        // Reload whenever balances change, e.g. after a repayment or a pull to refresh.
        // An earlier visit's history shows at once; it loads again only when balances change or on a pull.
        .task(id: LoadTrigger(snapshot: balanceStore.snapshot, staleEpoch: balanceStore.staleEpoch)) {
            let isFirstRun = !hasStarted
            hasStarted = true
            // This page can stay open while an expense changes in another tab. The list underneath doesn't load
            // while it's covered, so without this the old balance stays and a repayment starts from it.
            await balanceStore.loadIfNeeded(userId: authSession.userId)
            // New balances start this task again, and that run loads the history.
            guard !Task.isCancelled else { return }
            if isFirstRun, hasHistory, !balanceStore.isHistoryStale(for: person.personId) { return }
            await loadHistory()
        }
        // A friend can accept or decline while the app is away without changing any balance.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await loadHistory() } }
        }
        .refreshable {
            await balanceStore.refresh(userId: authSession.userId)
            await loadHistory()
        }
        .sheet(isPresented: $showsRepayment) {
            RepaymentSheet(balances: balances, defaultCurrency: defaultCurrency, rates: exchangeRates.rates)
        }
        .expenseActionsHost(selectedExpense: $selectedExpense)
        .task(id: openingExpenseId) {
            guard let id = openingExpenseId, let userId = authSession.userId else { return }
            // A purchase may predate the month loaded on Expenses. A later tap wins the lookup.
            let expense = await expenseStore.fetchExpense(id: id, userId: userId)
            guard !Task.isCancelled, openingExpenseId == id, authSession.userId == userId else { return }
            openingExpenseId = nil
            if let expense {
                selectedExpense = expense
            } else {
                ToastCenter.shared.show(.warning(String(localized: "This expense was deleted or you no longer have access to it.")))
            }
        }
        .onDisappear { openingExpenseId = nil }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 24) {
            standing
                .padding(.horizontal, 20)

            if !balances.isEmpty {
                Button {
                    LoamFeedback.tap()
                    openingExpenseId = nil
                    showsRepayment = true
                } label: {
                    Text("Record repayment")
                }
                .buttonStyle(.loamPrimaryLarge)
                .accessibilityHint("Records money exchanged with \(person.displayName) outside Loam")
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var standing: some View {
        if balances.isEmpty, let awaitingText {
            awaitingNote(awaitingText)
        } else if balances.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityHidden(true)
                Text("All settled up")
                    .font(.system(.body, design: .rounded).weight(.semibold))
            }
            .foregroundStyle(.green)
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 10) {
                ForEach(netBalances) { net in
                    let balance = net.balance
                    VStack(spacing: 2) {
                        Text(balance.amountMinor > 0 ? "Owes you" : "You owe")
                            .font(.system(.subheadline, design: .rounded).weight(.medium))
                            .foregroundStyle(BalanceTone.color(for: balance.amountMinor))
                        Text(HeroAmount(balance.money, detailSize: 26, isConverted: net.isConverted).inline)
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(HomeTheme.text)
                            .contentTransition(.numericText(value: Double(balance.money.amountMinor)))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(balance.direction) \(ConvertedAmount.spoken(MoneyFormatter.string(from: balance.money), isConverted: net.isConverted))")
                    if net.isConverted {
                        conversionNote(net)
                    }
                }
                if let awaitingText {
                    awaitingNote(awaitingText)
                }
            }
            .animation(.smooth, value: netBalances)
        }
    }

    /// The debts behind a converted amount as the sum they make, like "100 € − 50 zł".
    private func conversionNote(_ net: NetBalance) -> some View {
        let adding = net.parts.filter { ($0.amountMinor > 0) == (net.balance.amountMinor > 0) }
        let subtracting = net.parts.filter { ($0.amountMinor > 0) != (net.balance.amountMinor > 0) }
        let amounts = { (parts: [PersonBalance]) in parts.map { MoneyFormatter.string(from: $0.money) } }
        return Text(verbatim: ([amounts(adding).joined(separator: " + ")] + amounts(subtracting)).joined(separator: " − "))
            .font(.system(.subheadline, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(HomeTheme.secondary)
            .multilineTextAlignment(.center)
            .accessibilityLabel(Text(verbatim: net.parts.map { "\($0.direction) \(MoneyFormatter.string(from: $0.money))" }.joined(separator: ", ")))
    }

    private func awaitingNote(_ text: String) -> some View {
        Text(text)
            .font(.system(.subheadline, design: .rounded))
            .foregroundStyle(HomeTheme.secondary)
            .multilineTextAlignment(.center)
            .accessibilityHint("Not counted in balances until accepted")
    }

    // MARK: - History

    @ViewBuilder
    private var historySections: some View {
        if !hasHistory {
            Section {
                SkeletonRows(count: 4)
            }
            .listCardRow()
        } else if let loadError, history.isEmpty {
            Section {
                LoamEmptyState(title: String(localized: "Couldn’t load history"), message: loadError, systemImage: "exclamationmark.triangle") {
                    Button {
                        Task { await loadHistory() }
                    } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                            .labelStyle(.iconAndText)
                            .fontWeight(.semibold)
                    }
                }
                .centeredEmptyState(listHeight: listHeight, above: heightAboveHistory)
            }
            .emptyStateRow()
        } else if history.isEmpty {
            Section {
                LoamEmptyState(
                    title: String(localized: "Nothing shared yet"),
                    message: String(localized: "Expenses you split with \(person.displayName) and repayments between you will show up here."),
                    illustration: .emptyHistory
                )
                .centeredEmptyState(listHeight: listHeight, above: heightAboveHistory)
            }
            .emptyStateRow()
        } else {
            ForEach(monthGroups, id: \.month) { group in
                Section {
                    ForEach(group.entries) { entry in
                        if entry.kind == .purchase {
                            Button {
                                LoamFeedback.tap()
                                openingExpenseId = entry.id
                            } label: {
                                BalanceHistoryRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .accessibilityHint("Opens the expense")
                        } else {
                            BalanceHistoryRow(entry: entry)
                        }
                    }
                } header: {
                    Text(DatePeriod.monthTitle(for: group.month))
                        .font(.subheadline.weight(.semibold))
                        .textCase(nil)
                }
                .listRowCard()
            }
        }
    }

    /// The header with its insets and the gap under it.
    private var heightAboveHistory: CGFloat { headerHeight + 71 }

    private var monthGroups: [(month: Date, entries: [BalanceHistoryEntry])] {
        let calendar = AppPreferences.calendar
        let grouped = Dictionary(grouping: history) { entry in
            calendar.dateInterval(of: .month, for: entry.occurredAt)?.start ?? entry.occurredAt
        }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }

    /// Loads overlap (foreground, balance changes, pull to refresh), so a slower earlier
    /// request must not replace rows a newer one already showed, such as a new repayment.
    private func loadHistory() async {
        guard let userId = authSession.userId else { return }
        historyRequest += 1
        let request = historyRequest
        do {
            let loaded = try await balanceStore.history(with: person.personId, userId: userId)
            guard request == historyRequest else { return }
            loadedHistory = loaded
            loadError = nil
        } catch {
            // Leaving the screen cancels the load; that is not a failure.
            guard request == historyRequest,
                  !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            loadError = UserFacingError.message(for: error)
        }
        hasLoaded = true
    }
}

/// Green when money comes back to the viewer, orange when the viewer owes.
enum BalanceTone {
    static func color(for amountMinor: Int) -> Color {
        amountMinor > 0 ? .green : .orange
    }
}

/// Marks an amount that was converted between currencies, so it doesn't read as the exact debt.
enum ConvertedAmount {
    static func marked(_ amount: String, isConverted: Bool) -> String {
        isConverted ? "≈\(amount)" : amount
    }

    /// For VoiceOver, which may skip the symbol.
    static func spoken(_ amount: String, isConverted: Bool) -> String {
        isConverted ? String(localized: "about \(amount)") : amount
    }
}

private struct BalanceHistoryRow: View {
    let entry: BalanceHistoryEntry

    /// Pending, declined and refunded purchases, and reversed repayments, don't move the balance.
    private var counts: Bool { entry.countsTowardBalance }

    private var amountText: String {
        MoneyFormatter.string(from: Money(amountMinor: abs(entry.amountMinor), currencyCode: entry.currencyCode))
    }

    var body: some View {
        ListRowLayout {
            mark
        } content: {
            Text(entry.displayTitle)
                .multilineTextAlignment(.leading)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(HomeTheme.text)
                .lineLimit(2)
            Text(entry.occurredAt.formattedInAppTimeZone(.dateTime.day().month(.abbreviated)))
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(HomeTheme.secondary)
        } trailing: {
            VStack(alignment: .trailing, spacing: 2) {
                Text(amountText)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .strikethrough(!counts)
                    .foregroundStyle(counts ? HomeTheme.text : HomeTheme.tertiary)
                Text(status)
                    .font(.system(.caption, design: .rounded).weight(.medium))
                    .foregroundStyle(statusColor)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var mark: ListMark {
        if entry.kind == .purchase {
            let category = entry.category ?? .other
            return ListMark(.icon(category.systemImage, color: category.color))
        }
        return ListMark(.icon(
            entry.kind == .reversal ? "arrow.uturn.backward" : RepaymentRecord.symbolName,
            color: entry.kind == .reversal ? HomeTheme.tertiary : BalanceTone.color(for: -entry.amountMinor)
        ))
    }

    /// Short enough to sit under the amount; the page title already names the person.
    private var status: String {
        switch entry.kind {
        case .purchase:
            if entry.isRefunded { return String(localized: "Refunded") }
            switch entry.purchaseStatus {
            case .pending: return String(localized: "Awaiting")
            case .rejected: return String(localized: "Declined")
            default: return entry.amountMinor > 0 ? String(localized: "You lent") : String(localized: "You borrowed")
            }
        case .repayment:
            return entry.amountMinor > 0 ? String(localized: "You paid") : String(localized: "Paid you")
        case .reversal:
            return String(localized: "Reversed")
        }
    }

    private var statusColor: Color {
        switch entry.kind {
        case .purchase:
            if entry.isRefunded { return HomeTheme.tertiary }
            switch entry.purchaseStatus {
            case .pending: return .orange
            case .rejected: return HomeTheme.tertiary
            default: return BalanceTone.color(for: entry.amountMinor)
            }
        case .repayment, .reversal:
            return HomeTheme.secondary
        }
    }
}
