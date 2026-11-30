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
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func reschedule(rules: [RecurringRuleRecord], userId: UUID) async {
        guard isEnabled, isSignedIn(as: userId) else { return }
        let token = UUID()
        rescheduleToken = token
        let pending = await center.pendingNotificationRequests()
        guard isSignedIn(as: userId), rescheduleToken == token else { return }
        let otherPending = pending.filter { !$0.identifier.hasPrefix(Self.identifierPrefix) }.count
        let reminderBudget = max(0, Self.systemPendingLimit - otherPending)
        await removePendingRecurringRequests()
        guard isSignedIn(as: userId), rescheduleToken == token else { return }
        guard await canNotify() else { return }
        guard isSignedIn(as: userId), rescheduleToken == token else { return }

        let calendar = AppPreferences.calendar
        let activeRules = rules.filter(\.isActive)
        guard !activeRules.isEmpty, reminderBudget > 0 else { return }

        var scheduled = 0
        let ruleCount = activeRules.count
        for (index, rule) in activeRules.enumerated() {
            guard isSignedIn(as: userId), rescheduleToken == token else { return }
            let rulesLeft = ruleCount - index
            let remaining = reminderBudget - scheduled
            guard remaining > 0 else { break }
            let perRule = min(Self.maxPerRule, max(1, remaining / rulesLeft))
            let schedules = RecurringMaterializer.upcomingReminders(for: rule, limit: perRule, calendar: calendar)
            for schedule in schedules {
                guard isSignedIn(as: userId), rescheduleToken == token else { return }
                guard scheduled < reminderBudget else { return }
                let content = makeContent(rule: rule, chargeDay: schedule.chargeDay, userId: userId)
                let trigger = calendarTrigger(on: schedule.reminderDay, calendar: calendar)
                let dayKey = CalendarDateCodec.string(from: schedule.chargeDay)
                let identifier = Self.identifierPrefix + rule.id.uuidString + "." + dayKey
                try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                guard isSignedIn(as: userId), rescheduleToken == token else { return }
                scheduled += 1
            }
        }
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
