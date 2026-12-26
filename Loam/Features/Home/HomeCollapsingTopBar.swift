import SwiftUI

/// The center of Home's top bar: the month as a plain title at the top of the list, the amount once
/// the list scrolls. Choosing a month lives in the calendar button on the trailing side.
struct HomeCollapsingTopBar: View {
    let period: DatePeriod
    let amount: Money
    let isCollapsed: Bool
    var isLoading = false
    /// The width of the screen Home fills, measured on the list.
    var containerWidth: CGFloat?
    /// Where that list starts in the window. Past 0 when a sidebar or another app sits on its leading side.
    var containerMinX: CGFloat = 0

    /// What the trailing calendar and search buttons, with the bar's edge margin, take (about 117pt, and
    /// 130pt at accessibility text sizes), mirrored on the leading side so the text stays centered.
    private static let trailingReserve: CGFloat = 132
    /// Used before the list is measured: what's left on a 393pt-wide iPhone.
    private static let fallbackWidth: CGFloat = 130
    private static let minWidth: CGFloat = 80
    /// A month or an amount never needs more; a wider slot on iPad would only crowd the bar's own items.
    private static let maxWidth: CGFloat = 320

    /// The widest the text can be and still sit centered on the screen, clear of the buttons.
    private var centeredWidth: CGFloat {
        guard let containerWidth, containerWidth > 0 else { return Self.fallbackWidth }
        return min(Self.maxWidth, max(Self.minWidth, containerWidth - 2 * Self.trailingReserve))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where the slot's center is in the window, as last measured.
    @State private var slotMidX: CGFloat?

    /// How far to move the text so its center meets the screen's. Before iOS 26 the bar centers the
    /// item on the screen and this stays 0; from iOS 26 the bar starts it at its leading margin.
    /// Derived from the last measured slot, so it follows the container as the window resizes even when
    /// the slot itself doesn't move.
    private var centeringOffset: CGFloat {
        guard let slotMidX, let containerWidth, containerWidth > 0 else { return 0 }
        let offset = containerMinX + containerWidth / 2 - slotMidX
        // Ignore mid-transition frames that would push the text off the bar.
        return abs(offset) <= containerWidth / 2 ? offset : 0
    }

    var body: some View {
        // The item is a fixed-width slot the bar places; the text moves inside it. Only the slot is
        // measured, and moving the text doesn't move the slot, so measuring can't feed back into layout.
        // (Measuring the item and then moving that same item retriggered layout and hung launch, see
        // APPLE-IOS-M.)
        Color.clear
            .frame(width: centeredWidth, height: 44)
            .overlay {
                content
                    .frame(width: centeredWidth)
                    .offset(x: centeringOffset)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { slotMidX = $0 }
    }

    private var content: some View {
        ZStack {
            monthTitle
                .opacity(isCollapsed ? 0 : 1)
                .scaleEffect(isCollapsed ? 0.94 : 1)
                .blur(radius: isCollapsed ? 2 : 0)
                .accessibilityHidden(isCollapsed)

            Group {
                if isLoading {
                    Capsule()
                        .fill(HomeTheme.tileEmpty)
                        .frame(width: 76, height: 14)
                        .skeletonPulse()
                        .accessibilityLabel("Loading")
                } else {
                    collapsedAmount
                }
            }
            .opacity(isCollapsed ? 1 : 0)
            .scaleEffect(isCollapsed ? 1 : 0.94)
            .offset(y: isCollapsed ? 0 : 6)
            .accessibilityHidden(!isCollapsed)
        }
        // The slot is exactly as wide as the space between the trailing calendar and search buttons and
        // its mirror on the leading side, whatever the text, so the text never has to move aside: it
        // scales down to fit and, past that, ends in an ellipsis in place.
        // Navigation bar titles stop growing at the largest standard size; long-press shows them bigger.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityShowsLargeContentViewer()
    }

    private var monthTitle: some View {
        Text(period.headerTitle())
            .font(.headline)
            .fontWeight(.semibold)
            .foregroundStyle(HomeTheme.text)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .contentTransition(.opacity)
            .animation(HomeMonthChange.animation(reduceMotion: reduceMotion), value: period)
            .accessibilityLabel(period.displayTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private var collapsedAmount: some View {
        let amountValue = Double(amount.amountMinor) / 100.0

        return HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text(MoneyFormatter.heroAmount(from: amount))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(HomeTheme.text)
                .contentTransition(.numericText(value: amountValue))
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            Text(amount.currencyCode)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(HomeTheme.secondary)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: amountValue)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You spent \(MoneyFormatter.string(from: amount)) this month")
    }
}

/// Shared timing for Home's month title / hero change (picker, reveal after save).
enum HomeMonthChange {
    static let duration: TimeInterval = 0.32
    static let reduceMotionDuration: TimeInterval = 0.2

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: reduceMotionDuration) : .smooth(duration: duration)
    }
}

/// One scroll point where Home hands the amount from the arc to the top bar. The arc's amount, the bar's
/// amount and the top bar's month control all flip here together, with the same animation.
enum HomeTopBarCollapse {
    /// Collapse once the arc is mostly dissolved; expand a little earlier on the way back so a list
    /// resting near the threshold doesn't flicker between the two.
    static let collapseAt: CGFloat = 0.6
    static let expandAt: CGFloat = 0.45

    static func isCollapsed(after progress: CGFloat, was wasCollapsed: Bool) -> Bool {
        wasCollapsed ? progress > expandAt : progress >= collapseAt
    }

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)
    }
}

struct HomeTopBarCalendarButton: View {
    let period: DatePeriod
    let onPickMonth: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: { LoamFeedback.tap(); onPickMonth() }) {
                Image(systemName: "calendar")
            }
            .accessibilityLabel("Selected month, \(period.displayTitle)")
            .accessibilityHint("Opens month picker")
        } else {
            Button(action: { LoamFeedback.tap(); onPickMonth() }) {
                Image(systemName: "calendar")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Selected month, \(period.displayTitle)")
            .accessibilityHint("Opens month picker")
        }
    }
}

/// Opens search on Home. Styled like the calendar button so the two sit together in the top bar.
struct HomeTopBarSearchButton: View {
    let onSearch: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: { LoamFeedback.tap(); onSearch() }) {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("Search expenses")
        } else {
            Button(action: { LoamFeedback.tap(); onSearch() }) {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Search expenses")
        }
    }
}

struct MonthPickerSheet: View {
    let period: DatePeriod
    let onSelect: (DatePeriod) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedMonth: Int
    @State private var selectedYear: Int

    private let years: [Int]
    private let monthNames: [String]

    init(period: DatePeriod, onSelect: @escaping (DatePeriod) -> Void) {
        self.period = period
        self.onSelect = onSelect

        // Gregorian like DatePeriod, whatever calendar the phone uses, with month names in its language.
        var calendar = AppPreferences.calendar
        calendar.locale = .current
        let currentYear = calendar.component(.year, from: Date())
        years = Array((currentYear - 20)...currentYear)
        // Standalone names, which some languages inflect differently than in a date
        // ("listopad", not "listopada"), capitalized because they start a wheel row.
        monthNames = calendar.standaloneMonthSymbols.map { $0.prefix(1).uppercased() + $0.dropFirst() }

        switch period {
        case let .month(year, month):
            _selectedYear = State(initialValue: year)
            _selectedMonth = State(initialValue: month)
        }
    }

    private var selectedPeriod: DatePeriod {
        .month(year: selectedYear, month: selectedMonth)
    }

    private var isCurrentMonthSelected: Bool {
        selectedPeriod == .currentMonth
    }

    private func selectCurrentMonth() {
        let calendar = AppPreferences.calendar
        let now = Date()
        selectedYear = calendar.component(.year, from: now)
        selectedMonth = calendar.component(.month, from: now)
    }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                Picker("Month", selection: $selectedMonth) {
                    ForEach(1...12, id: \.self) { month in
                        Text(monthNames[month - 1]).tag(month)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)

                Picker("Year", selection: $selectedYear) {
                    ForEach(years, id: \.self) { year in
                        Text(String(year)).tag(year)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
            }
            .labelsHidden()
            .padding(.horizontal)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Selected month, \(selectedPeriod.displayTitle)")
            .navigationTitle("Choose month")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("This month") {
                        selectCurrentMonth()
                    }
                    .disabled(isCurrentMonthSelected)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if #available(iOS 26, *) {
                        // No title: a titled `.confirm` button renders the text ("Done"/"Gotowe"),
                        // only the title-less initializer shows the system checkmark.
                        Button(role: .confirm, action: confirm)
                    } else {
                        Button("Done", action: confirm)
                            .fontWeight(.semibold)
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selectedMonth)
        .sensoryFeedback(.selection, trigger: selectedYear)
        .presentationDetents([.height(320)])
        .presentationDragIndicator(.visible)
    }

    private func confirm() {
        onSelect(selectedPeriod)
        dismiss()
    }
}

private struct HomeHeroScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat?

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

struct HomeScrollCollapseModifier: ViewModifier {
    @Binding var collapseProgress: CGFloat

    @State private var baselineOffset: CGFloat?

    private let collapseDistance: CGFloat = 150

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(HomeHeroScrollOffsetKey.self) { minY in
                guard let minY else { return }

                if baselineOffset == nil {
                    baselineOffset = minY
                }

                guard let baselineOffset else { return }

                let scrolled = baselineOffset - minY
                collapseProgress = min(max(scrolled / collapseDistance, 0), 1)
            }
    }
}

extension View {
    func trackHomeScrollCollapse(_ collapseProgress: Binding<CGFloat>) -> some View {
        modifier(HomeScrollCollapseModifier(collapseProgress: collapseProgress))
    }

    func reportHomeHeroScrollOffset() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: HomeHeroScrollOffsetKey.self,
                    value: geometry.frame(in: .named("homeScroll")).minY
                )
            }
        }
    }
}

#Preview("Expanded") {
    HomeCollapsingTopBar(
        period: .currentMonth,
        amount: Money(amountMinor: 250_00, currencyCode: "PLN"),
        isCollapsed: false
    )
    .padding()
    .background(HomeTheme.background)
}

#Preview("Collapsed") {
    HomeCollapsingTopBar(
        period: .currentMonth,
        amount: Money(amountMinor: 250_00, currencyCode: "PLN"),
        isCollapsed: true
    )
    .padding()
    .background(HomeTheme.background)
}

#Preview("Month picker") {
    MonthPickerSheet(period: .currentMonth) { _ in }
}
