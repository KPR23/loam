import SwiftUI

/// Stable across launches and screens. Shape and colour vary independently.
struct PersonFlower: View {
    let id: UUID
    let size: CGFloat

    private static func seed(_ id: UUID) -> UInt64 {
        id.uuidString.utf8.reduce(0) { ($0 &* 31) &+ UInt64($1) }
    }

    static func color(_ id: UUID) -> Color {
        let palette: [UInt32] = [0xCC80E4, 0xFF6538, 0x749CFF, 0x33BD8E, 0xFFB827, 0xE6779C]
        return Color(UIColor(hex: palette[Int(seed(id) % UInt64(palette.count))]))
    }

    var body: some View {
        Canvas { context, canvas in
            let index = Int(Self.seed(id) / 6 % 5)
            let count = [6, 10, 14, 4, 8][index]
            let paint = Self.color(id)
            let width = size * [0.30, 0.205, 0.122, 0.45, 0.245][index]
            let rect = CGRect(x: -width / 2, y: -size * 0.49, width: width, height: size * 0.54)
            let petal = index == 2 ? Path(roundedRect: rect, cornerRadius: width * 0.24) : Path(ellipseIn: rect)
            context.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            for _ in 0..<count {
                context.fill(petal, with: .color(paint))
                context.rotate(by: .degrees(360 / Double(count)))
            }
            let radius = size * 0.113
            let hole = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
            context.fill(Path(ellipseIn: hole), with: .color(index == 2 ? .white : Color(UIColor(hex: 0x39211F))))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Each band keeps its exact share, including subpixel amounts. Endpoint labels
/// keep their own hit targets even when one purchase dominates the month.
struct BranchBand: Shape {
    let source: CGFloat
    let end: CGFloat
    let thickness: CGFloat
    var vertical = false

    func path(in rect: CGRect) -> Path {
        let length = vertical ? rect.height : rect.width
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            vertical ? CGPoint(x: y, y: x) : CGPoint(x: x, y: y)
        }
        var path = Path()
        let mid = length / 2
        path.move(to: point(0, source))
        path.addCurve(to: point(length, end), control1: point(mid, source), control2: point(mid, end))
        path.addLine(to: point(length, end + thickness))
        path.addCurve(to: point(0, source + thickness), control1: point(mid, end + thickness),
                      control2: point(mid, source + thickness))
        path.closeSubpath()
        return path
    }
}

struct BranchDiagram: View {
    let values: [Int]
    let colors: [Color]
    var shared: [Int]? = nil
    var selected: Int? = nil

    var body: some View {
        Canvas { context, size in
            let total = values.reduce(0, +)
            guard total > 0 else { return }
            let row = size.height / CGFloat(values.count)
            let scale = min(row * 0.92 / CGFloat(values.max() ?? 1), size.height * 0.62 / CGFloat(total))
            let gap = shared == nil ? 0 : row * 0.48
            var start = (size.height - CGFloat(total) * scale - gap) / 2
            var second = start + gap + CGFloat(total - (shared?.reduce(0, +) ?? 0)) * scale
            for index in values.indices {
                context.opacity = selected == nil || selected == index ? 1 : 0.25
                let split = CGFloat(shared?[index] ?? 0) * scale
                let width = CGFloat(values[index]) * scale
                let end = row * (CGFloat(index) + 0.5) - width / 2
                let rect = CGRect(origin: .zero, size: size)
                let band = BranchBand(source: start, end: end, thickness: max(0, width - split))
                context.fill(band.path(in: rect), with: .color(shared == nil ? colors[index] : FlowColor.personal))
                start += width - split
                if split > 0 {
                    let part = BranchBand(source: second, end: end + width - split, thickness: split)
                    context.fill(part.path(in: rect), with: .color(FlowColor.shared))
                    second += split
                }
            }
        }
        .accessibilityHidden(true)
    }
}

enum FlowColor {
    static let personal = Color(UIColor(hex: 0xFF673C))
    static let shared = Color(UIColor(hex: 0xB67CE8))
    static let covered = Color(UIColor(hex: 0x36BC90))
}

struct SpendingFilter: Equatable {
    let title: String
    let ids: Set<UUID>
    let amount: Int

    init(_ title: String, _ entries: [SpendingEntry], contribution: (SpendingEntry) -> Int = { $0.mine }) {
        self.title = title
        ids = Set(entries.map(\.id))
        amount = entries.reduce(0) { $0 + contribution($1) }
    }
}

struct SpendingGroup {
    let title: String
    let symbol: String
    let color: Color
    var person: UUID?
    let entries: [SpendingEntry]

    var amount: Int { entries.reduce(0) { $0 + $1.mine } }
    var shared: Int { entries.reduce(0) { $0 + ($1.companions.isEmpty ? 0 : $1.mine) } }

    static func categories(_ summary: MonthSpendSummary) -> [Self] {
        let groups = Dictionary(grouping: summary.entries.filter { $0.mine > 0 }, by: \.category)
        let slices = summary.categoryBreakdown
        let first = slices.prefix(slices.count > 4 ? 3 : 4)
        var rows = first.map {
            Self(title: $0.category.displayName, symbol: $0.category.systemImage, color: $0.category.color,
                 entries: groups[$0.category] ?? [])
        }
        if slices.count > 4 {
            let rest = slices.dropFirst(3).flatMap { groups[$0.category] ?? [] }
            rows.append(Self(title: String(localized: "Remaining categories"), symbol: "square.grid.2x2.fill",
                             color: FlowColor.covered, entries: rest))
        }
        return rows
    }

    @MainActor static func company(_ entries: [SpendingEntry], userId: UUID?) -> [Self] {
        let counted = entries.filter { $0.mine > 0 }
        let solo = counted.filter { $0.companions.isEmpty }
        let pairs = Dictionary(grouping: counted.filter { $0.companions.count == 1 }, by: { $0.companions[0] })
        let groups = counted.filter { $0.companions.count > 1 }
        var rows: [Self] = []
        if !solo.isEmpty {
            rows.append(Self(title: String(localized: "Solo"), symbol: "person.fill",
                             color: userId.map(PersonFlower.color) ?? FlowColor.shared, person: userId, entries: solo))
        }
        var people: [SpendingGroup] = []
        for (id, receipts) in pairs {
            let name = SplitPartnerOption.displayName(for: id)
            let title = String(localized: "With \(name)")
            people.append(Self(title: title, symbol: "person.2", color: PersonFlower.color(id),
                               person: id, entries: receipts))
        }
        people.sort { left, right in
            if left.amount == right.amount { return left.title < right.title }
            return left.amount > right.amount
        }
        let slots = 5 - rows.count - (groups.isEmpty ? 0 : 1)
        if people.count > slots {
            rows += people.prefix(slots - 1)
            rows.append(Self(title: String(localized: "Other people"), symbol: "person.2.fill",
                             color: .secondary, entries: people.dropFirst(slots - 1).flatMap(\.entries)))
        } else {
            rows += people
        }
        if !groups.isEmpty {
            rows.append(Self(title: String(localized: "Groups"), symbol: "person.3.fill",
                             color: .primary, entries: groups))
        }
        return rows
    }
}

enum SpendingLens: String, CaseIterable {
    case categories, pace, mix, payments, company

    var title: String {
        switch self {
        case .categories: String(localized: "Categories")
        case .pace: String(localized: "Pace")
        case .mix: String(localized: "Split mix")
        case .payments: String(localized: "Payments")
        case .company: String(localized: "Company")
        }
    }
}

struct SpendingHeader: View {
    let summary: MonthSpendSummary
    let comparison: SpendComparison?
    let period: DatePeriod
    let isLoading: Bool
    @Binding var filter: SpendingFilter?
    @EnvironmentObject private var auth: AuthSession
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var totalSize = 54.0
    @AppStorage("loam.simple") private var simple = false
    @AppStorage("loam.lens") private var lens: SpendingLens = .categories

    private var amount: String { MoneyFormatter.string(from: summary.totalMine) }
    private var compact: Bool { type >= .xxLarge }
    private var hasSpending: Bool { summary.totalMine.amountMinor > 0 }
    private var onlyPayments: Bool { !hasSpending && summary.entries.contains { $0.paid > 0 } }
    private var comparable: SpendComparison? {
        comparison?.current.currencyCode == summary.totalMine.currencyCode ? comparison : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let heading = compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout())
            heading {
                Text("Your spending").font(.headline).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if !compact { Spacer(minLength: 8) }
                if hasSpending || onlyPayments || simple {
                    lensMenu
                }
            }
            Text(amount)
                .font(.system(size: totalSize, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.42)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .redacted(reason: isLoading ? .placeholder : [])
                .accessibilityLabel(isLoading ? String(localized: "Loading") : String(localized: "You spent \(amount) this month"))
            if !simple, !isLoading {
                if let comparable {
                    ComparisonLabel(comparison: comparable, period: period)
                        .padding(.top, 6)
                }
                if onlyPayments {
                    PaymentFlow(summary: summary, compact: compact, filter: $filter).padding(.top, 16)
                } else if hasSpending {
                    let groups = SpendingGroup.categories(summary)
                    if compact {
                        page(lens, groups: groups)
                            .padding(.top, 16)
                    } else {
                        TabView(selection: $lens) {
                            ForEach(SpendingLens.allCases, id: \.self) { mode in
                                page(mode, groups: groups).tag(mode)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: lens == .categories && groups.count == 1 ? 66 : 270)
                        .padding(.top, 12)
                        .accessibilityIdentifier("spendingPages")
                        HStack(spacing: 0) {
                            ForEach(SpendingLens.allCases, id: \.self) { mode in
                                Capsule().fill(lens == mode ? Color.primary : Color.secondary.opacity(0.35))
                                    .frame(width: lens == mode ? 20 : 6, height: 6)
                                    .frame(width: 32, height: 30)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    }
                }
            }
            if let filter {
                if filter.ids.isEmpty {
                    Text("No spending on this day").foregroundStyle(.secondary).font(.footnote)
                }
                Button { self.filter = nil } label: {
                    HStack {
                        let layout = compact
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                            : AnyLayout(HStackLayout())
                        layout {
                            Text(filter.title)
                            if !compact { Spacer(minLength: 8) }
                            Text(money(filter.amount)).bold()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "xmark.circle.fill").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Clear filter")
                .accessibilityIdentifier("clearSpendingFilter")
            }
        }
        .fontDesign(.rounded)
        .padding(.vertical, 12)
        .onChange(of: simple) { filter = nil }
        .onChange(of: lens) { filter = nil }
    }

    private var lensMenu: some View {
        Menu {
            ForEach(onlyPayments ? [.payments] : SpendingLens.allCases, id: \.self) { mode in
                Button {
                    if !onlyPayments { lens = mode }
                    simple = false
                } label: {
                    if !simple && (onlyPayments || lens == mode) { Label(mode.title, systemImage: "checkmark") }
                    else { Text(mode.title) }
                }
            }
            Divider()
            Button { simple = true } label: {
                if simple { Label("Simple view", systemImage: "checkmark") }
                else { Text("Simple view") }
            }
        } label: {
            HStack(spacing: 5) {
                Text(simple ? String(localized: "Simple view") : (onlyPayments ? SpendingLens.payments : lens).title)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.down").font(.caption.bold()).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 15).frame(minHeight: 44)
            .modifier(LensSurface())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("spendingLens")
    }

    @ViewBuilder private func page(_ mode: SpendingLens, groups: [SpendingGroup]) -> some View {
        switch mode {
        case .categories:
            branches(groups, mix: false)
        case .company:
            branches(SpendingGroup.company(summary.entries, userId: auth.userId), mix: false)
        case .mix:
            VStack(spacing: 8) {
                let layout = compact
                    ? AnyLayout(VStackLayout(alignment: .leading))
                    : AnyLayout(HStackLayout())
                layout {
                    SpendingMetric(choice: SpendingFilter(String(localized: "Personal"),
                        summary.entries.filter { $0.companions.isEmpty && $0.mine > 0 }),
                        colors: [FlowColor.personal], currency: summary.totalMine.currencyCode, filter: $filter)
                    SpendingMetric(choice: SpendingFilter(String(localized: "Your splits"),
                        summary.entries.filter { !$0.companions.isEmpty && $0.mine > 0 }),
                        colors: [FlowColor.shared], currency: summary.totalMine.currencyCode, filter: $filter)
                }
                branches(groups, mix: true)
            }
        case .payments:
            PaymentFlow(summary: summary, compact: compact, filter: $filter)
        case .pace:
            SpendingPace(groups: groups, summary: summary, period: period, comparison: comparable,
                         compact: compact, filter: $filter)
        }
    }

    private func money(_ minor: Int) -> String {
        MoneyFormatter.string(from: Money(amountMinor: minor, currencyCode: summary.totalMine.currencyCode))
    }

    private func branches(_ rows: [SpendingGroup], mix: Bool) -> some View {
        let height: CGFloat = mix ? 49 : 54
        let selected = rows.firstIndex { SpendingFilter($0.title, $0.entries) == filter }
        return HStack(spacing: 12) {
            if !compact && rows.count > 0 && (rows.count > 1 || mix) {
                BranchDiagram(values: rows.map(\.amount), colors: rows.map(\.color),
                              shared: mix ? rows.map(\.shared) : nil, selected: selected)
                    .frame(height: height * CGFloat(rows.count))
            }
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    Button {
                        filter = selected == index ? nil : SpendingFilter(row.title, row.entries)
                    } label: {
                        HStack(spacing: 9) {
                            if let person = row.person {
                                AvatarView(userId: person, size: 28)
                            } else {
                                Image(systemName: row.symbol).frame(width: 28)
                                    .foregroundStyle(row.color)
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.title).font(.subheadline).foregroundStyle(.secondary)
                                Text(money(row.amount)).font(.headline.bold())
                            }
                            .lineLimit(compact ? nil : 1).minimumScaleFactor(0.72)
                            Spacer(minLength: 0)
                            Image(systemName: selected == index ? "checkmark" : "chevron.right")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == index ? .isSelected : [])
                }
            }
            .frame(maxWidth: compact || rows.count == 1 && !mix ? .infinity : 162)
        }
    }
}

private struct LensSurface: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.glassEffect(.regular.interactive()) }
        else { content.background(.thinMaterial, in: Capsule()) }
    }
}

struct FlowAmount: View {
    let title: String
    let colors: [Color]
    let amount: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                HStack(spacing: -2) {
                    ForEach(colors.indices, id: \.self) { index in
                        Circle().fill(colors[index]).frame(width: 10, height: 10)
                    }
                }
                .accessibilityHidden(true)
                Text(title).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(amount).font(.headline.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .minimumScaleFactor(0.72)
        .accessibilityElement(children: .combine)
    }
}

private struct SpendingMetric: View {
    let choice: SpendingFilter
    let colors: [Color]
    let currency: String
    @Binding var filter: SpendingFilter?

    private var amount: FlowAmount {
        FlowAmount(title: choice.title, colors: colors, amount: MoneyFormatter.string(
            from: Money(amountMinor: choice.amount, currencyCode: currency)))
    }

    var body: some View {
        if choice.ids.isEmpty {
            amount.frame(minHeight: 44)
        } else {
            Button {
                filter = filter == choice ? nil : choice
            } label: {
                HStack(spacing: 4) {
                    amount
                    Image(systemName: filter == choice ? "checkmark" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(filter == choice ? .isSelected : [])
        }
    }
}

/// Receipts paid by me minus everyone else's portions, plus my portions
/// covered by other payers. No repayment events participate in this equation.
private struct PaymentFlow: View {
    let summary: MonthSpendSummary
    let compact: Bool
    @Binding var filter: SpendingFilter?

    private var metricLayout: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    }

    var body: some View {
        let receipts = summary.entries
        let paid = SpendingFilter(String(localized: "Paid by you"), receipts.filter { $0.paid > 0 }, contribution: \.paid)
        let covered = SpendingFilter(String(localized: "Paid for you"), receipts.filter { !$0.paidByMe && $0.mine > 0 })
        let others = SpendingFilter(String(localized: "Others’ shares"), receipts.filter { $0.paid > $0.mine }) {
            $0.paid - $0.mine
        }
        let mine = SpendingFilter(String(localized: "Your spending"), receipts.filter { $0.mine > 0 })
        let ownPaid = paid.amount - others.amount
        VStack(spacing: 10) {
            metricLayout {
                metric(paid, [FlowColor.personal, FlowColor.shared])
                metric(covered, [FlowColor.covered])
            }
            if !compact {
                GeometryReader { proxy in
                    let splitSources = paid.amount > 0 && covered.amount > 0
                    let splitDestinations = others.amount > 0 && mine.amount > 0
                    let gap = min(16, proxy.size.width * 0.1)
                    let width = proxy.size.width - (splitSources || splitDestinations ? gap : 0)
                    let scale = width / CGFloat(max(1, paid.amount + covered.amount))
                    let first = CGFloat(others.amount) * scale
                    let second = CGFloat(ownPaid) * scale
                    let third = CGFloat(covered.amount) * scale
                    let sourceGap = splitSources ? gap : 0
                    let destinationGap = splitDestinations ? gap : 0
                    BranchBand(source: 0, end: 0, thickness: first, vertical: true).fill(FlowColor.personal)
                    BranchBand(source: first, end: first + destinationGap,
                               thickness: second, vertical: true).fill(FlowColor.shared)
                    BranchBand(source: first + second + sourceGap, end: first + second + destinationGap,
                               thickness: third, vertical: true).fill(FlowColor.covered)
                }
                .frame(height: 118)
                .accessibilityHidden(true)
            }
            metricLayout {
                metric(others, [FlowColor.personal])
                metric(mine, [FlowColor.shared, FlowColor.covered])
            }
        }
    }

    private func metric(_ choice: SpendingFilter, _ colors: [Color]) -> some View {
        SpendingMetric(choice: choice, colors: colors, currency: summary.totalMine.currencyCode, filter: $filter)
    }
}
