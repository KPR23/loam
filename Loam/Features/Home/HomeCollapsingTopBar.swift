import SwiftUI

/// Shared timing for Home's month title / hero change (picker, reveal after save).
enum HomeMonthChange {
    static let duration: TimeInterval = 0.32
    static let reduceMotionDuration: TimeInterval = 0.2

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: reduceMotionDuration) : .smooth(duration: duration)
    }
}

/// Thresholds for showing the amount in place of the month when scrolling.
enum HomeTopBarCollapse {
    /// Collapse after the total scrolls away. Expand a little earlier on the way back so a list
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

/// Opens the cross-month search from Home.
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

        let calendar = Calendar.current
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

#Preview("Month picker") {
    MonthPickerSheet(period: .currentMonth) { _ in }
}
