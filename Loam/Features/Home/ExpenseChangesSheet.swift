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
                    Text(event.sentence(viewerId: viewerId ?? event.actorId))
                        .font(.system(.subheadline, design: .rounded))
                    Text(event.occurredAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(HomeTheme.surface)

                ForEach(event.changes, id: \.self) { change in
                    Section(change.field.label) {
                        valueRow("Before", change.fromText)
                        valueRow("After", change.toText)
                    }
                    .listRowBackground(HomeTheme.surface)
                }
            }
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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func valueRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.primary)
        }
    }
}

extension ActivityEvent {
    /// The names of what an edit changed, e.g. "Title, Amount", for the history to show under the sentence.
    var changeSummary: String? {
        guard !changes.isEmpty else { return nil }
        return changes.map(\.field.label).formatted(.list(type: .and, width: .narrow))
    }
}
