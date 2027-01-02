import SwiftUI

/// What one edit changed, field by field, opened from an entry in an expense's history.
struct ExpenseChangesSheet: View {
    let event: ActivityEvent
    let viewerId: UUID?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ActivityRow(
                        event: event,
                        headline: event.headline(viewerId: viewerId ?? event.actorId),
                        caption: event.occurredAt.formattedInAppTimeZone(.init(date: .abbreviated, time: .shortened)),
                        isRequest: false
                    )
                    .listRowInsets(HomeTheme.rowInsets)
                    .listRowBackground(Color.clear)
                }
                .listSectionSpacing(12)

                ForEach(event.changes, id: \.field) { change in
                    Section {
                        if change.field == .split {
                            splitComparison(change)
                        } else {
                            comparison(change)
                        }
                    } header: {
                        Text(change.field.label).textCase(nil)
                    }
                    .listCardRow()
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 4, for: .scrollContent)
            .monospacedDigit()
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func comparison(_ change: ActivityChange) -> some View {
        let before = change.fromText
        let after = change.toText
        let stacked = VStack(alignment: .leading, spacing: 12) {
            valueGroup("Before") { Text(before) }
            valueGroup("After") { Text(after).fontWeight(.semibold) }
        }
        return Group {
            if before.contains("\n") || after.contains("\n") {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(before)
                            .foregroundStyle(HomeTheme.secondary)
                        Image(systemName: "arrow.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(HomeTheme.secondary)
                        Text(after)
                            .fontWeight(.semibold)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    stacked
                }
            }
        }
        .font(.system(.body, design: .rounded))
        .accessibilityRepresentation {
            LabeledContent("Before", value: before)
            LabeledContent("After", value: after)
        }
    }

    /// The history supplies names, not IDs. Separate snapshots keep two people with the same name distinct.
    @ViewBuilder
    private func splitComparison(_ change: ActivityChange) -> some View {
        // Resolving names on the server can drop the split's currencies. A currency edit records both on Amount.
        let amount = event.changes.first { $0.field == .amount }
        valueGroup("Before") {
            shares(change.fromPeople, currency: change.fromCurrency ?? amount?.fromCurrency ?? event.currency)
        }
        valueGroup("After") {
            shares(change.toPeople, currency: change.toCurrency ?? amount?.toCurrency ?? event.currency)
        }
    }

    @ViewBuilder
    private func shares(_ people: [ActivityChange.Person], currency: String) -> some View {
        if people.isEmpty {
            Text("Not shared")
        }
        ForEach(people.indices, id: \.self) { index in
            let person = people[index]
            let money = Money(amountMinor: person.amountMinor, currencyCode: currency)
            LabeledContent {
                Text(MoneyFormatter.string(from: money))
                    .fontWeight(.semibold)
                    .foregroundStyle(HomeTheme.text)
                    .layoutPriority(1)
            } label: {
                Text(ServerName.localized(person.name))
            }
            .font(.system(.body, design: .rounded))
        }
    }

    private func valueGroup(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(.footnote, design: .rounded).weight(.medium))
                .foregroundStyle(HomeTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.vertical, 4)
    }
}

extension ActivityEvent {
    /// The names of what an edit changed, e.g. "Title, Amount", for the history to show under the sentence.
    var changeSummary: String? {
        guard !changes.isEmpty else { return nil }
        return changes.map(\.field.label).formatted(.list(type: .and, width: .narrow))
    }
}
