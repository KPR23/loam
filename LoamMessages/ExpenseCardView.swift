import SwiftUI

/// An expense someone sent in the conversation, with the buttons that answer it.
struct ExpenseCardView: View {
    let card: MessagesModel.ExpenseCard
    let answer: (ExpenseShareResponseAction) -> Void
    let retry: () -> Void

    var body: some View {
        switch card.content {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            StatusMessage(text: "Couldn't load this expense.", systemImage: "wifi.exclamationmark") {
                Button("Try again", action: retry)
            }
        case .loaded(let content):
            loaded(content)
        }
    }

    @ViewBuilder
    private func loaded(_ content: MessagesModel.ExpenseCard.Content) -> some View {
        switch content.state {
        case .notForYou:
            StatusMessage(text: "This expense isn't for you.", systemImage: "lock") { EmptyView() }
        case .refunded:
            StatusMessage(text: "This expense was refunded.", systemImage: "arrow.uturn.backward.circle") { EmptyView() }
        case .yours:
            StatusMessage(text: "This is your expense.", systemImage: "person.crop.circle") { EmptyView() }
        case .awaitingAnswer, .accepted, .rejected:
            if let summary = content.summary {
                details(summary, content: content)
            }
        }
    }

    private func details(_ summary: SharedExpenseSummary, content: MessagesModel.ExpenseCard.Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.displayTitle ?? String(localized: "Expense"))
                        .font(.title2.bold())
                    if let payer = content.payerName {
                        Text("Paid by: \(payer)")
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(spacing: 8) {
                    amountRow("Total", amountMinor: summary.amountMinor, currency: summary.currency)
                    if let ownShare = content.ownShareMinor {
                        amountRow("Your share", amountMinor: ownShare, currency: summary.currency, emphasized: true)
                    }
                }
                .padding()
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))

                switch content.state {
                case .accepted:
                    Label("You accepted this expense.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .rejected:
                    Label("You rejected this expense.", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                default:
                    buttons
                }

                if card.answerFailed {
                    Text("Couldn't send your answer. Try again.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding()
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button { answer(.reject) } label: {
                Text("Reject").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button { answer(.accept) } label: {
                Text("Accept").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
        .disabled(card.isAnswering)
        .overlay { if card.isAnswering { ProgressView() } }
    }

    private func amountRow(_ label: LocalizedStringKey, amountMinor: Int, currency: String, emphasized: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(MoneyFormatter.string(from: Money(amountMinor: amountMinor, currencyCode: currency)))
                .monospacedDigit()
        }
        .font(emphasized ? .headline : .body)
    }
}
