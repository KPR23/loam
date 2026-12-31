import SwiftUI

/// The round mark every list row starts with: a category's or action's icon, or a person's photo or initials.
struct ListMark: View {
    enum Kind {
        /// Without a color the icon is neutral, as for settings and actions.
        case icon(String, color: Color? = nil)
        case person(UUID?, name: String?)
    }

    let kind: Kind

    static let size: CGFloat = 36
    /// Between the mark and the text.
    static let spacing: CGFloat = 12

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        switch kind {
        case let .icon(symbol, color): CategoryIconTile(systemImage: symbol, color: color, size: Self.size)
        case let .person(userId, name):
            #if LOAM_MESSAGES
            AvatarInitials(userId: userId, size: Self.size, name: name)
                .frame(width: Self.size, height: Self.size)
                .clipShape(Circle())
                .accessibilityHidden(true)
            #else
            AvatarView(userId: userId, size: Self.size, name: name)
            #endif
        }
    }
}

extension View {
    /// A small round symbol on the edge of a mark, such as the checkmark on someone who is picked.
    func markBadge(_ systemImage: String, color: Color, isShown: Bool = true) -> some View {
        overlay(alignment: .bottomTrailing) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(color, in: Circle())
                .overlay { Circle().stroke(HomeTheme.surface, lineWidth: 2) }
                .offset(x: 3, y: 3)
                .scaleEffect(isShown ? 1 : 0.4)
                .opacity(isShown ? 1 : 0)
                .accessibilityHidden(true)
        }
    }

    /// Puts a row or a `Section` of `ListRow`s on a card, with the height and margins of Home's list.
    func listRowCard() -> some View {
        listRowInsets(HomeTheme.rowInsets).listCardRow()
    }
}

/// Where everything in a list row goes: the mark, the text, and what ends the row. The end keeps its width and
/// the text gives way; at accessibility text sizes the end moves under the text.
struct ListRowLayout<Mark: View, Content: View, Trailing: View>: View {
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        HStack(spacing: ListMark.spacing) {
            mark
            layout {
                VStack(alignment: .leading, spacing: 2) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing.layoutPriority(1)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(minHeight: ListMark.size)
        .contentShape(Rectangle())
    }
}

/// The app's standard list row: a mark, a title, an optional line under it, and a value or control at the end.
/// The list adds the chevron of a `NavigationLink`. Put it on a card with `listRowCard()`.
struct ListRow<Trailing: View>: View {
    let title: Text
    let mark: ListMark
    var detail: Text?
    var value: String?
    var color: Color = HomeTheme.text
    @ViewBuilder let trailing: Trailing

    init(_ title: Text, mark: ListMark, detail: Text? = nil, value: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.mark = mark
        self.detail = detail
        self.value = value
        self.trailing = trailing()
    }

    init(_ title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey? = nil, value: String? = nil, destructive: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.init(Text(title), mark: ListMark(.icon(symbol, color: destructive ? .red : nil)), detail: detail.map { Text($0) }, value: value, trailing: trailing)
        if destructive { color = .red }
    }

    var body: some View {
        ListRowLayout {
            mark
        } content: {
            if let value {
                // A value that doesn't fit next to the title goes under it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        titleText.lineLimit(1)
                        Spacer(minLength: 0)
                        valueText(value).lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        titleText
                        valueText(value)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                titleText
            }
            if let detail {
                detail
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(HomeTheme.secondary)
            }
        } trailing: {
            trailing
        }
        .multilineTextAlignment(.leading)
    }

    private var titleText: some View {
        title
            .font(.system(.body, design: .rounded))
            .foregroundStyle(color)
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .font(.system(.body, design: .rounded))
            .foregroundStyle(HomeTheme.secondary)
    }
}

extension ListRow where Trailing == EmptyView {
    init(_ title: Text, mark: ListMark, detail: Text? = nil, value: String? = nil) {
        self.init(title, mark: mark, detail: detail, value: value) { EmptyView() }
    }

    init(_ title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey? = nil, value: String? = nil, destructive: Bool = false) {
        self.init(title, symbol: symbol, detail: detail, value: value, destructive: destructive) { EmptyView() }
    }
}

/// One fact of a stacked section: the label left, the value right. A value too long for the line goes under the
/// label at full width instead of squeezing it.
struct InfoRow<Value: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let value: (HorizontalAlignment) -> Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                Spacer(minLength: 12)
                value(.trailing)
                    .foregroundStyle(HomeTheme.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                value(.leading)
                    .foregroundStyle(HomeTheme.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
        }
        .font(.body)
    }
}

extension InfoRow where Value == Text {
    init(_ label: LocalizedStringKey, value: String) {
        self.init(label: label) { _ in Text(value) }
    }
}

/// The app's capsule buttons inside sheets and lists. Both kinds share one height, which grows with the text.
/// A large one is as tall as a field tile, for a screen's one main action.
struct LoamCapsuleButtonStyle: ButtonStyle {
    var isPrimary = true
    var fillsWidth = true
    var isLarge = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var largeHeight: CGFloat = FieldTileMetrics.minHeight

    func makeBody(configuration: Configuration) -> some View {
        let foreground = isPrimary ? Color.white : HomeTheme.text
        configuration.label
            .labelStyle(.iconAndText)
            .font(.system(.body, design: .rounded, weight: .semibold))
            .foregroundStyle(foreground)
            .tint(foreground)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: isLarge ? largeHeight : height)
            .background(isPrimary ? HomeTheme.accentFill : HomeTheme.text.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == LoamCapsuleButtonStyle {
    static var loamPrimary: LoamCapsuleButtonStyle { LoamCapsuleButtonStyle() }
    static var loamPrimaryLarge: LoamCapsuleButtonStyle { LoamCapsuleButtonStyle(isLarge: true) }
    static var loamSecondary: LoamCapsuleButtonStyle { LoamCapsuleButtonStyle(isPrimary: false) }
}

/// The extension has no access to the app's photo cache.
struct AvatarInitials: View {
    let userId: UUID?
    let size: CGFloat
    let name: String?

    @ViewBuilder
    var body: some View {
        if let initials {
            Text(initials)
                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(HomeTheme.secondary)
        }
    }

    private var initials: String? {
        let letters = (name ?? "").split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? nil : String(letters).uppercased()
    }

    /// Stable across launches, unlike `hashValue`.
    private var tint: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo]
        let seed = userId?.uuidString.unicodeScalars.reduce(0) { $0 + Int($1.value) } ?? 0
        return palette[seed % palette.count]
    }
}
