import SwiftUI

/// The people the signed-in person owes, to pick one to settle up with.
struct DebtListView: View {
    let load: Load<[Debt]>
    let pick: (Debt) -> Void
    let retry: () -> Void

    var body: some View {
        switch load {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            StatusMessage(text: "Couldn't load your balances.", systemImage: "wifi.exclamationmark") {
                Button("Try again", action: retry)
            }
        case .loaded(let debts) where debts.isEmpty:
            StatusMessage(text: "You don't owe anyone right now.", systemImage: "checkmark.circle") { EmptyView() }
        case .loaded(let debts):
            List(debts) { debt in
                Button { pick(debt) } label: {
                    HStack(spacing: 12) {
                        Text(debt.name)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(MoneyFormatter.string(from: debt.money))
                            .font(.headline)
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }
}

/// Confirms recording a debt as paid, which tells the other person in the conversation.
struct SettleView: View {
    let card: MessagesModel.SettleCard
    let confirm: () -> Void
    let back: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            Text(MoneyFormatter.string(from: card.debt.money))
                .font(.largeTitle.bold())
                .monospacedDigit()
            Text("You owe \(card.debt.name). Record it as paid and let them know in this conversation.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if card.failed {
                Text("Couldn't record the payment. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            Button(action: confirm) {
                Text("Mark as paid").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(card.isSaving)
            .overlay { if card.isSaving { ProgressView() } }
            Button("Back", action: back)
                .disabled(card.isSaving)
        }
        .padding()
    }
}

/// A repayment someone sent in the conversation.
struct RepaymentCardView: View {
    let card: MessagesModel.RepaymentCard
    let retry: () -> Void

    var body: some View {
        switch card.content {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            StatusMessage(text: "Couldn't load this payment.", systemImage: "wifi.exclamationmark") {
                Button("Try again", action: retry)
            }
        case .loaded(let content):
            loaded(content)
        }
    }

    @ViewBuilder
    private func loaded(_ content: MessagesModel.RepaymentCard.Content) -> some View {
        let name = content.otherName ?? String(localized: "Someone")
        switch (content.state, content.summary) {
        case (.notForYou, _), (_, nil):
            StatusMessage(text: "This payment isn't for you.", systemImage: "lock") { EmptyView() }
        case (let state, let summary?):
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                Image(systemName: state == .reversed ? "arrow.uturn.backward.circle" : "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(state == .reversed ? Color.secondary : Color.green)
                    .accessibilityHidden(true)
                Text(MoneyFormatter.string(from: Money(amountMinor: summary.amountMinor, currencyCode: summary.currency)))
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                Group {
                    switch state {
                    case .paidToYou: Text("\(name) paid you back.")
                    case .paidByYou: Text("You paid \(name) back.")
                    case .reversed: Text("This payment was taken back.")
                    case .notForYou: EmptyView()
                    }
                }
                .font(.headline)
                .multilineTextAlignment(.center)
                if let date = summary.date {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
    }
}

extension RepaymentSummary {
    /// The day it was paid, when the database's text reads as one.
    var date: Date? {
        var style = Date.ISO8601FormatStyle().year().month().day()
        style.timeZone = .current
        return try? Date(paidAt, strategy: style)
    }
}
