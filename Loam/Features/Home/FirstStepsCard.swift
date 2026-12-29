import SwiftUI

/// The first-run path on Home: add an expense, invite a friend, see who owes whom. Steps tick off
/// as they happen, and the card goes away once they all have or when it is dismissed. It is a list
/// section, so it belongs inside Home's list.
struct FirstStepsCard: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore

    var onAddExpense: () -> Void
    var onInviteFriend: () -> Void
    var onSeeBalances: () -> Void
    /// The card's content height, 0 while it is hidden.
    @Binding var height: CGFloat

    @State private var progress = FirstStepsProgress()
    /// False until this account's saved progress is read, so a finished card never flashes.
    @State private var hasLoadedProgress = false

    private var accountId: UUID? { authSession.userId }

    /// Waits for the friends list so a step doesn't show as open and then tick itself off.
    private var isVisible: Bool {
        accountId != nil && hasLoadedProgress && connectionStore.hasLoadedConnections && expenseStore.hasLoadedPeriod
            && !progress.isDismissed && !progress.isComplete
    }

    var body: some View {
        Group {
            if isVisible {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        VStack(spacing: 4) {
                            row("Add an expense", symbol: "plus.circle", step: .addExpense, action: onAddExpense)
                            row("Invite a friend", symbol: "person.badge.plus", step: .inviteFriend, action: onInviteFriend)
                            row("See who owes whom", symbol: "arrow.left.arrow.right", step: .seeBalances, action: onSeeBalances)
                        }
                    }
                    .padding(.vertical, 6)
                    .readsHeight($height)
                    .onDisappear { height = 0 }
                }
                .listCardRow()
            }
        }
        .task(id: accountId) { load() }
        .onChange(of: hasExpense) { _, done in if done { complete(.addExpense) } }
        .onChange(of: hasFriend) { _, done in if done { complete(.inviteFriend) } }
        // Someone who already splits with a friend has seen where balances live.
        .onChange(of: hasExpense && hasFriend) { _, both in if both { complete(.seeBalances) } }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("First steps")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(HomeTheme.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Three quick steps to get started.")
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
            }
            Spacer(minLength: 8)
            Button {
                LoamFeedback.tap()
                if let accountId { progress.dismiss(for: accountId) }
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HomeTheme.secondary)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide first steps")
        }
    }

    private func row(_ title: LocalizedStringKey, symbol: String, step: FirstStepsProgress.Step, action: @escaping () -> Void) -> some View {
        let isDone = progress.isDone(step)
        return Button {
            LoamFeedback.tap()
            action()
            if step == .seeBalances { complete(.seeBalances) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isDone ? "checkmark.circle.fill" : symbol)
                    .font(.title3)
                    .foregroundStyle(isDone ? HomeTheme.accent : HomeTheme.secondary)
                    .frame(width: 28)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(isDone ? HomeTheme.secondary : HomeTheme.text)
                    .strikethrough(isDone)
                Spacer(minLength: 8)
                if !isDone {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HomeTheme.tertiary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDone)
        .accessibilityValue(isDone ? Text("Done") : Text(verbatim: ""))
    }

    private var hasExpense: Bool { !expenseStore.expenses.isEmpty }
    private var hasFriend: Bool { connectionStore.connections.contains { !$0.isPlaceholder } }

    private func load() {
        guard let accountId else { return }
        progress = FirstStepsProgress(accountId: accountId)
        if hasExpense { complete(.addExpense) }
        if hasFriend { complete(.inviteFriend) }
        if hasExpense && hasFriend { complete(.seeBalances) }
        hasLoadedProgress = true
    }

    private func complete(_ step: FirstStepsProgress.Step) {
        guard let accountId else { return }
        progress.complete(step, for: accountId)
    }
}

/// Which first steps an account has finished, kept on the device per account.
struct FirstStepsProgress {
    enum Step: String, CaseIterable {
        case addExpense, inviteFriend, seeBalances
    }

    private var done: Set<Step> = []
    private(set) var isDismissed = false

    init() {}

    init(accountId: UUID, defaults: UserDefaults = .standard) {
        let raw = defaults.stringArray(forKey: Self.doneKey(accountId)) ?? []
        done = Set(raw.compactMap(Step.init(rawValue:)))
        isDismissed = defaults.bool(forKey: Self.dismissedKey(accountId))
    }

    var isComplete: Bool { done.count == Step.allCases.count }

    func isDone(_ step: Step) -> Bool { done.contains(step) }

    mutating func complete(_ step: Step, for accountId: UUID, defaults: UserDefaults = .standard) {
        guard done.insert(step).inserted else { return }
        defaults.set(done.map(\.rawValue).sorted(), forKey: Self.doneKey(accountId))
    }

    mutating func dismiss(for accountId: UUID, defaults: UserDefaults = .standard) {
        isDismissed = true
        defaults.set(true, forKey: Self.dismissedKey(accountId))
    }

    private static func doneKey(_ id: UUID) -> String { "loam.firstSteps.done.\(id.uuidString.lowercased())" }
    private static func dismissedKey(_ id: UUID) -> String { "loam.firstSteps.dismissed.\(id.uuidString.lowercased())" }
}
