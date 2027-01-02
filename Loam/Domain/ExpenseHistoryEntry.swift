import Foundation

/// A row of an expense's history. The server records no event when a share is accepted through trust
/// (a friend who accepts the creator's expenses, or one without an account), so the app derives that row
/// from the share itself.
enum ExpenseHistoryEntry: Identifiable, Hashable {
    case event(ActivityEvent)
    case automaticAccept(shareId: UUID, userId: UUID, at: Date)

    var id: UUID {
        switch self {
        case let .event(event): event.id
        case let .automaticAccept(shareId, _, _): shareId
        }
    }

    /// The history with the derived rows, oldest first like `events`. A derived row shares its moment with
    /// the save that caused it and follows it, so a newest-first list shows it just above.
    static func entries(events: [ActivityEvent], expense: ExpenseRecord) -> [ExpenseHistoryEntry] {
        var result: [ExpenseHistoryEntry] = []
        var accepts = automaticAccepts(events: events, expense: expense)[...]
        for event in events {
            while let accept = accepts.first, accept.at < event.occurredAt {
                result.append(.automaticAccept(shareId: accept.shareId, userId: accept.userId, at: accept.at))
                accepts.removeFirst()
            }
            result.append(.event(event))
        }
        return result + accepts.map { .automaticAccept(shareId: $0.shareId, userId: $0.userId, at: $0.at) }
    }

    private static func automaticAccepts(
        events: [ActivityEvent], expense: ExpenseRecord
    ) -> [(shareId: UUID, userId: UUID, at: Date)] {
        // Without a loaded history there is nothing to place a row in, and an accept from before the
        // first event this person sees (they joined later) would dangle below it.
        guard let start = events.map(\.occurredAt).min() else { return [] }
        let tolerance: TimeInterval = 1
        return expense.shares.compactMap { share in
            guard share.status == .accepted, share.acceptedViaTrust, share.userId != expense.createdBy,
                  let date = share.respondedAt, date >= start.addingTimeInterval(-tolerance)
            else { return nil }
            // Turning auto-accept on for waiting requests does record an event.
            let isRecorded = events.contains { event in
                let isTheirs = (event.kind == .accepted && event.actorId == share.userId)
                    || (event.kind == .autoAccepted && event.recipientId == share.userId)
                return isTheirs && event.occurredAt >= date.addingTimeInterval(-tolerance)
            }
            return isRecorded ? nil : (share.id, share.userId, date)
        }
        .sorted { $0.at < $1.at }
    }
}
