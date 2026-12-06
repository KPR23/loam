import Foundation

enum MoneyFormatter {
    /// Amount with its currency symbol where that currency usually puts it, e.g. `$12.50`,
    /// `12.50 €` or `12.50 zł`. Only the digits follow `locale`: its own currency format would
    /// read `12,50 US$` or `12,50 USD` in Poland.
    static func string(from money: Money, locale: Locale = .current) -> String {
        let amount = decimalAmount(
            from: Money(amountMinor: abs(money.amountMinor), currencyCode: money.currencyCode),
            locale: locale,
            minimumFractionDigits: nil
        )
        let sign = money.amountMinor < 0 ? "-" : ""
        switch money.currencyCode {
        case "USD": return "\(sign)$\(amount)"
        case "EUR": return "\(sign)\(amount) €"
        case "PLN": return "\(sign)\(amount) zł"
        default: return "\(sign)\(amount) \(money.currencyCode)"
        }
    }

    /// Hero amount without a currency suffix, e.g. `250` or `250,40`.
    static func heroAmount(from money: Money, locale: Locale = .current) -> String {
        decimalAmount(from: money, locale: locale, minimumFractionDigits: nil)
    }

    /// Live typing display — no trailing zeros, e.g. `25,8` instead of `25,80`.
    static func typingAmount(from money: Money, locale: Locale = .current) -> String {
        decimalAmount(from: money, locale: locale, minimumFractionDigits: 0)
    }

    /// Seed for editable amount fields, in the exact form `Money.sanitizeTypingInput`
    /// produces, e.g. `1234,5`. Never grouped, so it parses back to the same amount.
    static func editableAmount(from money: Money) -> String {
        let major = money.amountMinor / 100
        let fraction = money.amountMinor % 100
        switch fraction {
        case 0: return "\(major)"
        case let tens where tens % 10 == 0: return "\(major),\(tens / 10)"
        default: return "\(major),\(String(format: "%02d", fraction))"
        }
    }

    private static func decimalAmount(
        from money: Money,
        locale: Locale,
        minimumFractionDigits: Int?
    ) -> String {
        let major = NSDecimalNumber(value: money.amountMinor).dividing(by: NSDecimalNumber(value: 100))
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.usesGroupingSeparator = true
        let fractionDigits = fractionDigits(for: money.amountMinor)
        if let minimumFractionDigits {
            formatter.minimumFractionDigits = minimumFractionDigits
            formatter.maximumFractionDigits = 2
        } else {
            formatter.minimumFractionDigits = fractionDigits.min
            formatter.maximumFractionDigits = fractionDigits.max
        }
        return formatter.string(from: major) ?? "0"
    }

    private static func fractionDigits(for amountMinor: Int) -> (min: Int, max: Int) {
        amountMinor % 100 == 0 ? (0, 0) : (2, 2)
    }
}

/// A calendar month in the app's selected time zone, matching how `spentAt` days are stored.
enum DatePeriod: Equatable, Hashable {
    case month(year: Int, month: Int)

    static var currentMonth: DatePeriod {
        let calendar = AppPreferences.calendar
        let now = Date()
        let components = calendar.dateComponents([.year, .month], from: now)
        let year = components.year ?? calendar.component(.year, from: now)
        let month = components.month ?? calendar.component(.month, from: now)
        return .month(year: year, month: month)
    }

    init(from date: Date) {
        let calendar = AppPreferences.calendar
        let components = calendar.dateComponents([.year, .month], from: date)
        let year = components.year ?? calendar.component(.year, from: date)
        let month = components.month ?? calendar.component(.month, from: date)
        self = .month(year: year, month: month)
    }

    var anchorDate: Date {
        switch self {
        case let .month(year, month):
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = 1
            return AppPreferences.calendar.date(from: components) ?? Date()
        }
    }

    static func startOfMonth(for date: Date) -> Date {
        DatePeriod(from: date).anchorDate
    }

    var displayTitle: String {
        Self.monthTitle(for: anchorDate)
    }

    /// The month alone while it's in the current year ("September", "Październik"), with the year
    /// otherwise ("September 2025"). Keeps Home's top bar short enough to stay centered.
    func headerTitle(now: Date = Date()) -> String {
        switch self {
        case let .month(year, _):
            guard year == AppPreferences.calendar.component(.year, from: now) else { return displayTitle }
            let formatter = DateFormatter()
            formatter.timeZone = AppPreferences.timeZone
            // Standalone month name ("Październik", not "października").
            formatter.dateFormat = "LLLL"
            let title = formatter.string(from: anchorDate)
            return title.prefix(1).uppercased(with: .current) + title.dropFirst()
        }
    }

    /// A month and year as a title, such as "November 2026" or "Listopad 2026".
    static func monthTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = AppPreferences.timeZone
        // A template, not a fixed format, so each language gets its own order and its
        // standalone month name ("listopad 2026", not "listopada 2026"). Languages that write
        // month names in lowercase still start the title with a capital: "Listopad 2026".
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        let title = formatter.string(from: date)
        return title.prefix(1).uppercased(with: .current) + title.dropFirst()
    }

    /// Inclusive start / exclusive end as calendar dates (YYYY-MM-DD semantics).
    var dateRange: (start: Date, endExclusive: Date) {
        switch self {
        case let .month(year, month):
            var startComponents = DateComponents()
            startComponents.year = year
            startComponents.month = month
            startComponents.day = 1
            let calendar = AppPreferences.calendar
            let start = calendar.date(from: startComponents)!
            let endExclusive = calendar.date(byAdding: .month, value: 1, to: start)!
            return (start, endExclusive)
        }
    }
}

/// The days of a month compared with the same days of the month before it, for Home's
/// "spent more or less than last month" line. Both ranges are inclusive start / exclusive end.
struct SpendComparisonWindow: Equatable {
    var current: Range<Date>
    var previous: Range<Date>
    var previousPeriod: DatePeriod
}

extension DatePeriod {
    /// How this month compares with the one before, as of `now`:
    /// - A month that has ended compares in full with the whole month before it.
    /// - The month in progress compares its 1st through today with the same days of the month before.
    ///   Today past the previous month's length (31 March vs 28 February) compares with all of it,
    ///   and so does the last day of a month (28 February vs all of January): both mean "the whole month".
    /// - A month that hasn't started has nothing to compare, so nil.
    func comparisonWindow(now: Date = Date(), calendar: Calendar = AppPreferences.calendar) -> SpendComparisonWindow? {
        guard case let .month(year, month) = self,
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let next = calendar.date(byAdding: .month, value: 1, to: start),
              let previousStart = calendar.date(byAdding: .month, value: -1, to: start),
              now >= start
        else { return nil }
        let previousComponents = calendar.dateComponents([.year, .month], from: previousStart)
        guard let previousYear = previousComponents.year, let previousMonth = previousComponents.month else { return nil }
        let previousPeriod = DatePeriod.month(year: previousYear, month: previousMonth)

        guard now < next else {
            return SpendComparisonWindow(current: start..<next, previous: previousStart..<start, previousPeriod: previousPeriod)
        }

        let day = calendar.component(.day, from: now)
        let daysInMonth = calendar.range(of: .day, in: .month, for: start)?.count ?? day
        let daysInPrevious = calendar.range(of: .day, in: .month, for: previousStart)?.count ?? day
        let previousDays = day >= daysInMonth ? daysInPrevious : min(day, daysInPrevious)
        guard let currentEnd = calendar.date(byAdding: .day, value: day, to: start),
              let previousEnd = calendar.date(byAdding: .day, value: previousDays, to: previousStart)
        else { return nil }
        return SpendComparisonWindow(current: start..<currentEnd, previous: previousStart..<previousEnd, previousPeriod: previousPeriod)
    }
}

/// Day section titles: "Today, 16 Nov", "Monday, 9 Nov". Lists that can span years add the year
/// to days outside the current one.
enum DaySectionTitle {
    static func string(for date: Date, showsYearOutsideCurrent: Bool = false) -> String {
        let calendar = AppPreferences.calendar
        let style = Date.FormatStyle(timeZone: calendar.timeZone)
        var dayMonthStyle = style.day().month(.abbreviated)
        if showsYearOutsideCurrent, !calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            dayMonthStyle = dayMonthStyle.year()
        }
        let dayMonth = date.formatted(dayMonthStyle)

        let prefix: String
        if calendar.isDateInToday(date) {
            prefix = String(localized: "Today")
        } else if calendar.isDateInYesterday(date) {
            prefix = String(localized: "Yesterday")
        } else {
            // Some languages write weekdays in lowercase; this one starts a title.
            let weekday = date.formatted(style.weekday(.wide))
            prefix = weekday.prefix(1).uppercased() + weekday.dropFirst()
        }
        return String(localized: "\(prefix), \(dayMonth)", comment: "Day section title: a day name, then the date")
    }
}
