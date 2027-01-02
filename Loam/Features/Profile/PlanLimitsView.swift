import SwiftUI

/// Profile's way into everything the plan limits.
struct PlanLimitsRow: View {
    var body: some View {
        NavigationLink {
            PlanLimitsView()
        } label: {
            ListRow("Plan limits", symbol: "gauge.with.dots.needle.67percent")
        }
    }
}

/// What the account has used of each limited feature.
private struct PlanLimitsView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var expenseStore: ExpenseStore
    @State private var recurringCount: Int?
    @State private var scans: ReceiptRemoteReader.Allowance?
    @State private var isScanAllowanceStale = false
    @State private var showsPaywall = false

    var body: some View {
        List {
            Section {
                limitRow("People", count: connectionStore.connections.count, limit: FreePlan.people)
                limitRow("Repeating expenses", count: recurringCount, limit: FreePlan.recurringExpenses)
                if let scans {
                    scanLimitRow(scans)
                }
            }
            .listRowCard()

            if !subscriptions.isPro {
                Section {
                    Button { showsPaywall = true } label: {
                        ListRow("Upgrade to Loam Pro", symbol: "arrow.up.circle")
                    }
                    .proPaywall(isPresented: $showsPaywall, source: "plan_limits")
                }
                .listRowCard()
            }
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background)
        .navigationTitle("Plan limits")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: subscriptions.isPro) {
            guard let userId = authSession.userId else { return }
            await connectionStore.refresh(userId: userId)
            recurringCount = await expenseStore.activeRecurringCount(userId: userId)
            scans = await ReceiptRemoteReader.allowance()
        }
    }

    private func scanLimitRow(_ allowance: ReceiptRemoteReader.Allowance) -> some View {
        TimelineView(.everyMinute) { context in
            let reset = ScanRenewal.nextReset(after: context.date, monthly: allowance.monthly)
            VStack(alignment: .leading, spacing: 6) {
                PlanLimitUsage(
                    label: allowance.monthly ? "AI receipt scans this month" : "AI receipt scans today",
                    value: usage(allowance.used, of: allowance.allowed),
                    fraction: fractionUsed(allowance.used, of: allowance.allowed)
                )
                Text(ScanRenewal.message(until: reset, from: context.date, monthly: allowance.monthly))
                    .font(.footnote)
                    .foregroundStyle(HomeTheme.secondary)
            }
            .onChange(of: reset) { previousReset, _ in
                if previousReset <= context.date {
                    isScanAllowanceStale = true
                }
            }
        }
        // A request that fails keeps the row and tries again, for as long as the page is open.
        .task(id: isScanAllowanceStale) {
            while isScanAllowanceStale, !Task.isCancelled {
                if let fresh = await ReceiptRemoteReader.allowance() {
                    scans = fresh
                    isScanAllowanceStale = false
                } else {
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }

    private func limitRow(_ label: LocalizedStringKey, count: Int?, limit: Int) -> some View {
        PlanLimitUsage(
            label: label,
            value: usage(count, of: subscriptions.isPro ? nil : limit),
            fraction: subscriptions.isPro ? nil : count.flatMap { fractionUsed($0, of: limit) }
        )
    }

    private func fractionUsed(_ used: Int, of limit: Int) -> Double? {
        guard limit > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(limit)))
    }

    private func usage(_ used: Int?, of limit: Int?) -> String {
        let count = used?.formatted() ?? "–"
        let capacity = limit?.formatted() ?? "∞"
        return String(localized: "\(count)/\(capacity)", comment: "Plan usage as used/limit, e.g. 1/2 or 5/∞ when unlimited")
    }
}

private struct PlanLimitUsage: View {
    let label: LocalizedStringKey
    let value: String
    let fraction: Double?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InfoRow(label, value: value)
            if let fraction {
                GeometryReader { proxy in
                    Capsule().fill(HomeTheme.text.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(fillColor(for: fraction))
                                .frame(width: proxy.size.width * fraction)
                        }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
        }
    }

    private func fillColor(for fraction: Double) -> Color {
        guard fraction >= 0.9 else { return HomeTheme.secondary }
        return Color(uiColor: UIColor(hex: colorScheme == .dark ? 0xFF805C : 0xD84924))
    }
}

enum ScanRenewal {
    /// The server counts calendar days and months in UTC, independent of the member's time zone.
    static func nextReset(after date: Date, monthly: Bool) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.dateInterval(of: monthly ? .month : .day, for: date)?.end ?? date
    }

    static func message(until reset: Date, from date: Date, monthly: Bool) -> LocalizedStringKey {
        let seconds = reset.timeIntervalSince(date)
        if monthly && seconds >= 86_400 {
            return "Scans reset in \(Int(ceil(seconds / 86_400))) days"
        }
        if seconds >= 3_600 {
            return "Scans reset in \(Int(ceil(seconds / 3_600))) hours"
        }
        return "Scans reset in \(max(1, Int(ceil(seconds / 60)))) minutes"
    }
}
