import Foundation

actor LocalActivityRepository: ActivityRepository {
    private let key = "loam.local.activity.v1"
    private struct Stored: Codable {
        let event: ActivityEvent
        let audience: [UUID]
        var readBy: [UUID]
        var seenBy: [UUID]

        init(event: ActivityEvent, audience: [UUID], readBy: [UUID]) {
            self.event = event; self.audience = audience; self.readBy = readBy; self.seenBy = readBy
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            event = try values.decode(ActivityEvent.self, forKey: .event)
            audience = try values.decode([UUID].self, forKey: .audience)
            // History recorded before the inbox existed starts out read.
            readBy = try values.decodeIfPresent([UUID].self, forKey: .readBy) ?? audience
            seenBy = try values.decodeIfPresent([UUID].self, forKey: .seenBy) ?? readBy
        }

        func countsTowardBadge(for userId: UUID) -> Bool {
            audience.contains(userId) && !readBy.contains(userId) && !seenBy.contains(userId)
        }

        /// Only people who can see the event can read it.
        mutating func markRead(by users: [UUID]) {
            for userId in users where audience.contains(userId) && !readBy.contains(userId) {
                readBy.append(userId)
            }
        }

        /// Same rule as the server: a newer event about the same expense or repayment replaces this one.
        func isReplaced(by newer: ActivityEvent) -> Bool {
            if let id = event.expenseId, id == newer.expenseId { return true }
            if let id = event.repaymentId, id == newer.repaymentId { return true }
            return false
        }
    }

    func fetchUnreadEvents(for userId: UUID, before cursor: UUID?) async throws -> ActivityPage {
        let visible: [Stored] = load().filter { $0.audience.contains(userId) }
        let unread: Set<UUID> = Set(visible.filter { !$0.readBy.contains(userId) }.map { $0.event.id })
        let all: [ActivityEvent] = visible.map { $0.event }.sorted(by: Self.newestFirst)
        let older: ArraySlice<ActivityEvent>
        if let cursor {
            // The cursor row may have been read since; its position still counts.
            guard let index = all.firstIndex(where: { $0.id == cursor }) else { return ActivityPage(events: [], hasMore: false, nextCursor: nil) }
            older = all[(index + 1)...]
        } else { older = all[...] }
        let filtered = older.filter { unread.contains($0.id) }
        let page = Array(filtered.prefix(50))
        return ActivityPage(events: page, hasMore: filtered.count > 50, nextCursor: page.last?.id)
    }

    func fetchExpenseEvents(expenseId: UUID, userId: UUID) async throws -> [ActivityEvent] {
        var events = load()
            .filter { $0.audience.contains(userId) && $0.event.expenseId == expenseId }
            .map(\.event)
        if let expense = try await ExpenseRepositoryFactory.localRepository.fetchExpenses(ids: [expenseId]).first,
           expense.createdBy == userId, let correction = expense.walletTitleCorrection {
            events.append(ActivityEvent(
                id: expense.id, occurredAt: correction.occurredAt, kind: .walletMerchantCorrected,
                actorId: userId, actorName: "", expenseId: expense.id,
                expenseTitle: correction.correctedTitle, previousExpenseTitle: correction.previousTitle,
                usedAppleIntelligence: correction.usedAppleIntelligence,
                category: expense.category, affectedShareMinor: expense.amountMinor,
                expenseTotalMinor: expense.amountMinor, currency: expense.currency
            ))
        }
        if let expense = try await ExpenseRepositoryFactory.localRepository.fetchExpenses(ids: [expenseId]).first,
           expense.createdBy == userId, let correction = expense.walletCategoryCorrection {
            events.append(ActivityEvent(
                id: correction.eventId, occurredAt: correction.occurredAt, kind: .walletCategoryCorrected,
                actorId: userId, actorName: "", expenseId: expense.id,
                expenseTitle: expense.displayTitle, usedAppleIntelligence: correction.usedAppleIntelligence,
                previousCategoryLabel: correction.previousLabel, categoryLabel: correction.correctedLabel,
                category: expense.category, affectedShareMinor: expense.amountMinor,
                expenseTotalMinor: expense.amountMinor, currency: expense.currency
            ))
        }
        if let expense = try await ExpenseRepositoryFactory.localRepository.fetchExpenses(ids: [expenseId]).first,
           expense.createdBy == userId {
            if let correction = expense.walletTitleCorrection, let revertedAt = correction.revertedAt {
                events.append(ActivityEvent(
                    id: Self.derivedId(from: expense.id, salt: 1), occurredAt: revertedAt,
                    kind: .walletMerchantReverted, actorId: userId, actorName: "", expenseId: expense.id,
                    expenseTitle: correction.previousTitle, previousExpenseTitle: correction.correctedTitle,
                    category: expense.category, affectedShareMinor: expense.amountMinor,
                    expenseTotalMinor: expense.amountMinor, currency: expense.currency
                ))
            }
            if let correction = expense.walletCategoryCorrection, let revertedAt = correction.revertedAt {
                events.append(ActivityEvent(
                    id: Self.derivedId(from: expense.id, salt: 2), occurredAt: revertedAt,
                    kind: .walletCategoryReverted, actorId: userId, actorName: "", expenseId: expense.id,
                    expenseTitle: expense.displayTitle,
                    previousCategoryLabel: correction.correctedLabel, categoryLabel: correction.previousLabel,
                    category: expense.category, affectedShareMinor: expense.amountMinor,
                    expenseTotalMinor: expense.amountMinor, currency: expense.currency
                ))
            }
        }
        return events.sorted { Self.newestFirst($1, $0) }
    }

    /// A stable id for an event the repository builds from an expense, so the list doesn't redraw it on every load.
    private static func derivedId(from id: UUID, salt: UInt8) -> UUID {
        var bytes = id.uuid
        bytes.15 ^= salt
        return UUID(uuid: bytes)
    }

    func record(_ event: ActivityEvent, audience: [UUID]) async throws {
        guard !audience.isEmpty else { return }
        let audience = Array(Set(audience))
        var values = load()
        for index in values.indices where values[index].isReplaced(by: event) {
            values[index].markRead(by: audience)
        }
        values.append(Stored(event: event, audience: audience, readBy: audience.contains(event.actorId) ? [event.actorId] : []))
        try save(values)
    }

    func unseenCount(for userId: UUID) async throws -> Int {
        min(load().filter { $0.countsTowardBadge(for: userId) }.count, 100)
    }

    func markSeen(_ eventIds: [UUID], userId: UUID) async throws {
        let ids = Set(eventIds)
        var values = load()
        for index in values.indices where values[index].countsTowardBadge(for: userId) && ids.contains(values[index].event.id) {
            values[index].seenBy.append(userId)
        }
        try save(values)
    }

    func markRead(_ eventIds: [UUID], userId: UUID) async throws {
        let ids = Set(eventIds)
        var values = load()
        for index in values.indices where ids.contains(values[index].event.id) {
            values[index].markRead(by: [userId])
        }
        try save(values)
    }

    private static func newestFirst(_ lhs: ActivityEvent, _ rhs: ActivityEvent) -> Bool {
        if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
        return lhs.id.uuidString > rhs.id.uuidString
    }

    private func load() -> [Stored] {
        guard let data = UserDefaults.standard.data(forKey: key), let values = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        return values
    }

    private func save(_ values: [Stored]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(values), forKey: key)
    }
}
