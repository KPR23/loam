import Foundation
import UserNotifications

/// Local reminders the day before a recurring expense is due.
@MainActor
final class RecurringExpenseNotifier {
    static let shared = RecurringExpenseNotifier()

    enum Category {
        static let due = "loam.recurring.due"
    }

    private enum Key {
        static let userId = "user_id"
        static let recurringId = "recurring_id"
        static let chargeDay = "charge_day"
    }

    nonisolated static let identifierPrefix = "loam.recurring.due."

    private static let defaultHour = 9
    private static let defaultMinute = 0
    /// iOS keeps at most 64 pending local notifications.
    private static let systemPendingLimit = 64
    private static let maxPerRule = 24

    private var center: UNUserNotificationCenter { .current() }
    private var isEnabled: Bool { !LaunchEnvironment.isAutomatedTest }
    private var rescheduleToken: UUID?

    private init() {}

    nonisolated static var categories: Set<UNNotificationCategory> {
        [UNNotificationCategory(identifier: Category.due, actions: [], intentIdentifiers: [])]
    }

    func clearAll() async {
        rescheduleToken = nil
        guard isEnabled else { return }
        await removePendingRecurringRequests()
    }

    func reschedule(rules: [RecurringRuleRecord], userId: UUID) async {
        let token = UUID()
        // Signing out or a newer call stops this one wherever it is.
        func isCurrent() -> Bool { isSignedIn(as: userId) && rescheduleToken == token }
        // A reminder would outlive the demo, which ends when Loam is closed.
        guard isEnabled, isSignedIn(as: userId), userId != DemoAccount.userId else { return }
        rescheduleToken = token
        let pending = await center.pendingNotificationRequests()
        guard isCurrent() else { return }
        let otherPending = pending.filter { !$0.identifier.hasPrefix(Self.identifierPrefix) }.count
        await removePendingRecurringRequests()
        guard isCurrent(), await canNotify() else { return }
        for request in requests(for: rules.filter(\.isActive), userId: userId, limit: Self.systemPendingLimit - otherPending) {
            guard isCurrent() else { return }
            try? await center.add(request)
        }
    }

    /// At most `limit` reminders, shared out so that no rule takes them all.
    private func requests(for rules: [RecurringRuleRecord], userId: UUID, limit: Int) -> [UNNotificationRequest] {
        let calendar = AppPreferences.calendar
        var requests: [UNNotificationRequest] = []
        for (index, rule) in rules.enumerated() {
            let remaining = limit - requests.count
            guard remaining > 0 else { break }
            let perRule = min(Self.maxPerRule, max(1, remaining / (rules.count - index)))
            requests += RecurringMaterializer.upcomingReminders(for: rule, limit: perRule, calendar: calendar).map { schedule in
                UNNotificationRequest(
                    identifier: Self.identifierPrefix + rule.id.uuidString + "." + CalendarDateCodec.string(from: schedule.chargeDay),
                    content: makeContent(rule: rule, chargeDay: schedule.chargeDay, userId: userId),
                    trigger: calendarTrigger(on: schedule.reminderDay, calendar: calendar)
                )
            }
        }
        return requests
    }

    private func removePendingRecurringRequests() async {
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    private func isSignedIn(as userId: UUID) -> Bool {
        AppServices.shared.authSession.userId == userId
    }

    private func makeContent(rule: RecurringRuleRecord, chargeDay: Date, userId: UUID) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Recurring expense tomorrow")
        content.body = String(localized: "\(rule.displayTitle) is due tomorrow.")
        content.categoryIdentifier = Category.due
        content.interruptionLevel = .active
        content.userInfo = [
            Key.userId: userId.uuidString,
            Key.recurringId: rule.id.uuidString,
            Key.chargeDay: CalendarDateCodec.string(from: chargeDay),
        ]
        return content
    }

    private func calendarTrigger(on day: Date, calendar: Calendar) -> UNCalendarNotificationTrigger {
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        components.hour = Self.defaultHour
        components.minute = Self.defaultMinute
        components.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    private func canNotify() async -> Bool {
        guard isEnabled else { return false }
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }
}
