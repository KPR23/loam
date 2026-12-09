import SwiftUI

/// A list of expenses to pick one from: to send into the conversation, or to answer.
struct ExpenseListView: View {
    let load: Load<[SharedExpenseSummary]>
    let emptyText: LocalizedStringKey
    let emptyImage: String
    /// The symbol at the end of each row, which says what picking it does.
    let rowImage: String
    let pick: (SharedExpenseSummary) -> Void
    let retry: () -> Void

    var body: some View {
        switch load {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            StatusMessage(text: "Couldn't load your expenses.", systemImage: "wifi.exclamationmark") {
                Button("Try again", action: retry)
            }
        case .loaded(let expenses) where expenses.isEmpty:
            StatusMessage(text: emptyText, systemImage: emptyImage) { EmptyView() }
        case .loaded(let expenses):
            List(expenses) { expense in
                Button { pick(expense) } label: { ExpenseRow(expense: expense, image: rowImage) }
                    .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }
}

private struct ExpenseRow: View {
    let expense: SharedExpenseSummary
    let image: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.displayTitle ?? String(localized: "Expense"))
                    .font(.headline)
                    .lineLimit(1)
                if let date = expense.date {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(MoneyFormatter.string(from: Money(amountMinor: expense.amountMinor, currencyCode: expense.currency)))
                .font(.headline)
                .monospacedDigit()
            Image(systemName: image)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

extension SharedExpenseSummary {
    /// The day the expense was made, when the database's text reads as one.
    var date: Date? {
        try? Date(spentAt, strategy: .iso8601.year().month().day())
    }
}

/// An icon with a sentence below it, and an action if there is one.
struct StatusMessage<Action: View>: View {
    let text: LocalizedStringKey
    let systemImage: String
    @ViewBuilder let action: Action

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                action
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
    }
}
