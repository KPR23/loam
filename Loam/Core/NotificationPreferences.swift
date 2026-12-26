import SwiftUI

/// The switches behind push notifications. Each governs a group of Activity
/// event kinds; the backend applies the same grouping when it decides what to send.
enum NotificationCategory: String, CaseIterable, Identifiable, Sendable {
    case requests
    case replies
    case changes
    case repayments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .requests: String(localized: "Requests")
        case .replies: String(localized: "Replies")
        case .changes: String(localized: "Changes")
        case .repayments: String(localized: "Repayments")
        }
    }

    var detail: String {
        switch self {
        case .requests: String(localized: "A friend shares an expense with you or suggests changes to one.")
        case .replies: String(localized: "A friend accepts or declines your expense or your suggested changes.")
        case .changes: String(localized: "A shared expense is edited or deleted, or you're removed from it.")
        case .repayments: String(localized: "A friend records or reverses a repayment to you.")
        }
    }

    /// Outline glyphs, like the rows in Profile.
    var symbolName: String {
        switch self {
        case .requests: "tray.and.arrow.down"
        case .replies: "arrowshape.turn.up.left"
        case .changes: "pencil"
        case .repayments: RepaymentRecord.symbolName
        }
    }

    /// Matches the Activity badges of the events in this category.
    var tint: Color {
        switch self {
        case .requests: .blue
        case .replies: .green
        case .changes: .orange
        case .repayments: .teal
        }
    }

    init(kind: ActivityEventKind) {
        switch kind {
        case .shared, .proposalCreated: self = .requests
        case .accepted, .rejected, .proposalAccepted, .proposalRejected, .autoAccepted: self = .replies
        case .edited, .walletTitleCorrected, .walletMerchantCorrected, .walletCategoryCorrected, .participantRemoved, .deleted, .proposalSuperseded, .refunded, .refundUndone, .shareCategoryChanged, .walletMerchantReverted, .walletCategoryReverted: self = .changes
        case .repaymentRecorded, .repaymentReversed, .repaymentReceived, .managedRepaymentRecorded, .managedRepaymentReceived: self = .repayments
        }
    }
}

struct NotificationPreferences: Equatable, Codable, Sendable {
    var requests = true
    var replies = true
    var changes = true
    var repayments = true

    subscript(category: NotificationCategory) -> Bool {
        get {
            switch category {
            case .requests: requests
            case .replies: replies
            case .changes: changes
            case .repayments: repayments
            }
        }
        set {
            switch category {
            case .requests: requests = newValue
            case .replies: replies = newValue
            case .changes: changes = newValue
            case .repayments: repayments = newValue
            }
        }
    }
}

/// Where tapping a notification should land.
struct NotificationRoute: Equatable, Sendable {
    struct RecurringReminder: Equatable, Sendable {
        let ruleId: UUID
        let chargeDay: Date
    }

    let userId: UUID?
    let eventId: UUID?
    let expenseId: UUID?
    let recurringReminder: RecurringReminder?

    init?(userInfo: [AnyHashable: Any]) {
        func uuid(_ key: String) -> UUID? { (userInfo[key] as? String).flatMap(UUID.init(uuidString:)) }
        let userId = uuid("user_id")
        if userInfo["event_id"] != nil {
            self.init(userId: userId, eventId: uuid("event_id"), expenseId: uuid("expense_id"))
        } else {
            guard let userId, let ruleId = uuid("recurring_id"),
                  let day = userInfo["charge_day"] as? String,
                  let chargeDay = CalendarDateCodec.date(from: day) else { return nil }
            self.init(userId: userId, eventId: nil, expenseId: nil,
                      recurringReminder: RecurringReminder(ruleId: ruleId, chargeDay: chargeDay))
        }
    }

    init(userId: UUID?, eventId: UUID?, expenseId: UUID?, recurringReminder: RecurringReminder? = nil) {
        self.userId = userId
        self.eventId = eventId
        self.expenseId = expenseId
        self.recurringReminder = recurringReminder
    }
}
