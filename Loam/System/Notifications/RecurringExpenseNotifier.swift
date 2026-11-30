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

    private var center: UNUserNotificationCenter { .current() }
    private var isEnabled: Bool { !LaunchEnvironment.isAutomatedTest }

    private init() {}

    nonisolated static var categories: Set<UNNotificationCategory> {
        [UNNotificationCategory(identifier: Category.due, actions: [], intentIdentifiers: [])]
    }

    func clearAll() async {
        guard isEnabled else { return }
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func reschedule(rules: [RecurringRuleRecord], userId: UUID) async {
        guard isEnabled else { return }
        await clearAll()
        guard await canNotify() else { return }

        let calendar = AppPreferences.calendar
        for rule in rules where rule.isActive {
            guard let schedule = RecurringMaterializer.nextReminder(for: rule, calendar: calendar) else { continue }
            let content = makeContent(rule: rule, chargeDay: schedule.chargeDay, userId: userId)
            let trigger = calendarTrigger(on: schedule.reminderDay, calendar: calendar)
            let identifier = Self.identifierPrefix + rule.id.uuidString
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        }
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
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    private func canNotify() async -> Bool {
        guard isEnabled else { return false }
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }
}
