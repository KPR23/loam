import SwiftUI

/// Profile's way into everything the plan limits.
struct PlanLimitsRow: View {
    var body: some View {
        NavigationLink {
            PlanLimitsView()
        } label: {
            ListRow("Plan limits", symbol: "chart.bar")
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
    @State private var showsPaywall = false

    var body: some View {
        List {
            Section {
                InfoRow("People", value: usage(connectionStore.connections.count, of: FreePlan.people))
                InfoRow("Repeating expenses", value: recurringCount.map { usage($0, of: FreePlan.recurringExpenses) } ?? "–")
                if let scans {
                    InfoRow(
                        scans.monthly ? "AI receipt scans this month" : "AI receipt scans today",
                        value: String(localized: "\(scans.used) of \(scans.allowed)", comment: "How much of a plan limit is used, e.g. 1 of 2")
                    )
                }
            } footer: {
                Text(subscriptions.isPro
                    ? "One expense counts as one scan, however many photos it takes. Scans reset every day."
                    : "Entering a friend’s code is always free. One expense counts as one scan, however many photos it takes, and scans reset on the 1st of the month.")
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

    /// "1 of 2" on Free, "5 of ∞" on Pro. Joining codes can take a free account past a limit, which then shows the count alone.
    private func usage(_ used: Int, of limit: Int) -> String {
        if subscriptions.isPro { return String(localized: "\(used) of ∞", comment: "How much is used of a feature the plan doesn't limit") }
        guard used <= limit else { return "\(used)" }
        return String(localized: "\(used) of \(limit)", comment: "How much of a plan limit is used, e.g. 1 of 2")
    }
}
