import SwiftUI

/// How often a new expense repeats, on a tile that sits next to its date. Without Pro it opens the paywall.
struct RepeatFieldTile: View {
    @Binding var schedule: RepeatSchedule
    let isPro: Bool
    /// The demo unlocks the field and still marks it.
    let isDemo: Bool
    let onRequiresPro: () -> Void

    var body: some View {
        // A schedule picked before Pro lapsed can still be turned off.
        if isPro || schedule.isRepeating {
            MenuFieldTile(
                title: "Repeat",
                value: schedule.preset?.displayName ?? String(localized: "Never"),
                showsProBadge: isDemo && !schedule.isRepeating
            ) {
                Picker("Repeat", selection: Binding(get: { schedule.preset }, set: { preset in LoamMotion.animate { schedule.select(preset) } })) {
                    Text("Never").tag(RecurringPreset?.none)
                    ForEach(RecurringPreset.allCases) { Text($0.displayName).tag(Optional($0)) }
                }
            }
        } else {
            ProFieldTile(title: "Repeat", onTap: onRequiresPro)
        }
    }
}

/// What a repeating expense needs besides its schedule: the interval of a custom one, and when it ends.
struct RepeatOptionFields: View {
    @Binding var schedule: RepeatSchedule
    let startDate: Date

    var body: some View {
        if schedule.preset == .custom {
            Stepper(value: $schedule.count, in: 1...365) {
                Text(schedule.unit.scheduleDescription(intervalCount: schedule.count))
                    .font(.system(.body, design: .rounded))
            }
            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
            .padding(.vertical, FieldTileMetrics.verticalPadding)
            .fieldTileSurface()

            FieldTilePair {
                MenuFieldTile(title: "Unit", value: schedule.unit.pickerName) {
                    Picker("Unit", selection: $schedule.unit) {
                        ForEach(RecurringIntervalUnit.allCases) { Text($0.pickerName).tag($0) }
                    }
                }
                EndDateFieldTile(endDate: $schedule.endDate, startDate: startDate)
            }
        } else {
            EndDateFieldTile(endDate: $schedule.endDate, startDate: startDate)
        }
    }
}

/// "Never", or the last day of a repeating expense.
private struct EndDateFieldTile: View {
    @Binding var endDate: Date?
    let startDate: Date
    @State private var showsPicker = false

    var body: some View {
        MenuFieldTile(title: "Ends", value: endDate?.formatted(date: .abbreviated, time: .omitted) ?? String(localized: "Never")) {
            Button("Never") { endDate = nil }
            Button("Choose a date…") {
                if endDate == nil { endDate = max(Date(), startDate) }
                showsPicker = true
            }
        }
        .datePickerPopover("End date", isPresented: $showsPicker, date: Binding(get: { endDate ?? startDate }, set: { endDate = $0 }), in: startDate...Date.distantFuture)
    }
}

/// The expense's note. Without Pro it opens the paywall, but an existing note stays editable after Pro lapses.
struct NoteFieldTile: View {
    @Binding var note: String
    let onRequiresPro: () -> Void

    @EnvironmentObject private var subscriptions: SubscriptionStore
    @EnvironmentObject private var authSession: AuthSession

    var body: some View {
        if subscriptions.isPro || !note.isEmpty {
            FloatingLabelField(title: "Note", label: "Note (optional)", text: $note, axis: .vertical, showsProBadge: authSession.isTryingDemo)
                .lineLimit(1...3)
                .demoProNote()
        } else {
            ProFieldTile(title: "Note", onTap: onRequiresPro)
        }
    }
}
