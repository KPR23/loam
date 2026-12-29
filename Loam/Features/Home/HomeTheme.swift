import SwiftUI
import UIKit

enum AppAccentColor: String, CaseIterable, Identifiable {
    case blue, purple, pink, orange, green, black

    var id: String { rawValue }
    var title: String {
        switch self {
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .orange: String(localized: "Orange")
        case .green: String(localized: "Green")
        case .black: String(localized: "Black")
        }
    }

    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .green: .green
        // The system's default label color: black in light mode, white in dark mode.
        case .black: .primary
        }
    }

    private var uiColor: UIColor {
        switch self {
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .orange: .systemOrange
        case .green: .systemGreen
        case .black: .label
        }
    }

    /// A compact, original-color image so menu actions do not inherit the selected tint.
    var menuDot: UIImage {
        let dotSize: CGFloat = 12
        // The trailing transparent space remains intact in Picker's selected-value label.
        let size = CGSize(width: 22, height: dotSize)
        return UIGraphicsImageRenderer(size: size).image { _ in
            uiColor.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: dotSize, height: dotSize)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }
}

enum HomeTheme {
    /// Dark mode uses a soft charcoal instead of pure black, with raised surfaces a step lighter.
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1C1D22) : .systemGroupedBackground })
    static let surface = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2A2C33) : .secondarySystemGroupedBackground })
    static let text = Color.primary
    /// Not `Color.secondary`: on a half-height sheet in dark mode iOS dims that to a contrast of 3.6.
    static let secondary = Color(.secondaryLabel)
    static let tertiary = Color(.tertiaryLabel)

    /// The user-selected accent. It marks four things and nothing else: a screen's main action (Next, Save),
    /// what is selected (tab, switch, checkmark), what is new or waits for a reply, and links. Navigation, Cancel,
    /// secondary buttons and decorative icons use `text` or `secondary`.
    static var accent: Color { accentChoice.color }

    /// The accent for fills that carry white text or icons: prominent buttons, swipe actions,
    /// switches. The black accent turns white in dark mode, so there it fills dark grey instead.
    static var accentFill: Color {
        accentChoice == .black ? Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.32, alpha: 1) : .black }) : accent
    }

    /// The accent as a fixed color, for artwork that mixes it into tints and shades.
    static var solidAccent: Color { accentChoice == .black ? .black : accent }

    private static var accentChoice: AppAccentColor {
        AppAccentColor(rawValue: UserDefaults.standard.string(forKey: "loam.accentColor") ?? "") ?? .blue
    }

    /// Blue tint for the first recurring expense indicator on Home.
    static let recurringHighlight = Color(hex: "219FFB") ?? .blue

    /// Unfilled arc tiles.
    static let tileEmpty = Color(.quaternaryLabel).opacity(0.45)

    /// Corner radius of the grouped-list card an expense row sits in.
    static let listCardRadius: CGFloat = 24
    /// Cards and fields drawn outside the system's lists, with the corners those lists have.
    static var cardShape: RoundedRectangle {
        if #available(iOS 26, *) { return RoundedRectangle(cornerRadius: listCardRadius, style: .continuous) }
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
    }
    /// Equal inset from the card's top, bottom and leading edges to the category tile.
    static let rowPadding: CGFloat = 13
    /// The shape behind category, setting and action icons, round like avatars.
    /// `RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)` brings the rounded square back.
    static func markShape(size: CGFloat) -> AnyShape { AnyShape(Circle()) }
    /// Matches the list's own trailing margin, where row separators and the day header's total end,
    /// so a row's amount lines up with both.
    static let rowTrailingPadding: CGFloat = 20
    static let rowInsets = EdgeInsets(top: rowPadding, leading: rowPadding, bottom: rowPadding, trailing: rowTrailingPadding)
}

/// Trailing close control for browse/list sheets (X top-right).
/// Forms should use `ToolbarItem(placement: .cancellationAction) { Button("Cancel") }` instead.
struct SheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            LoamFeedback.tap()
            action()
        } label: {
            Label("Close", systemImage: "xmark")
        }
        .labelStyle(.iconOnly)
        .tint(HomeTheme.text)
    }
}

/// Menu / context-menu SF Symbols stay accent-tinted even with `role: .destructive`.
/// Bake systemRed into an always-original image so UIMenu cannot recolor the icon.
struct DestructiveMenuLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: Self.redSymbol(systemImage))
        }
    }

    private static func redSymbol(_ name: String) -> UIImage {
        let image = UIImage(systemName: name) ?? UIImage()
        return image.withTintColor(.systemRed, renderingMode: .alwaysOriginal)
    }
}

/// Feedback belongs to deliberate actions, never view appearance or background refreshes.
@MainActor
enum LoamMotion {
    static let smooth = Animation.smooth(duration: 0.3)
    /// A field opening for typing, a little quicker so it keeps up with the keyboard.
    static let field = Animation.smooth(duration: 0.15)

    /// Runs a change with the app's spring, or at once under Reduce Motion.
    @MainActor
    static func animate(_ change: () -> Void) {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : smooth, change)
    }
}

enum LoamFeedback {
    static func tap() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
    }

    /// Something leaving the screen. Crisper than `tap`, which is too faint to notice here.
    static func leave() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 1)
    }

    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Native buttons retain their activation/accessibility behavior; only the label animates.
struct LoamPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// The full-width capsule for a screen's one main action, matching the paywall's purchase button.
struct LoamPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.primary, in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// The quieter twin of `LoamPrimaryButtonStyle`: the same size and shape on a tinted surface,
/// for the option next to a screen's main action.
struct LoamSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.primary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                       value: configuration.isPressed)
    }
}

/// Keep the action's width stable while communicating an in-flight save.
struct SavingActionLabel: View {
    let title: LocalizedStringKey
    let isSaving: Bool

    var body: some View {
        Text(title)
            .opacity(isSaving ? 0 : 1)
            .overlay {
                if isSaving { ProgressView().accessibilityHidden(true) }
            }
            .accessibilityLabel(isSaving ? "Saving" : title)
    }
}

/// A list's empty state: says what belongs here, how it gets there, and offers the first step.
struct LoamEmptyState<Action: View>: View {
    let title: String
    let message: String
    private let art: Art
    private let action: Action

    private enum Art {
        case symbol(String)
        case illustration(ImageResource)
    }

    /// The usual empty state, led by one of the drawings in the asset catalog.
    init(title: String, message: String, illustration: ImageResource, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        art = .illustration(illustration)
        self.action = action()
    }

    /// For states that are not about an empty list, such as a failed load.
    init(title: String, message: String, systemImage: String, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        art = .symbol(systemImage)
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 14) {
            switch art {
            case .symbol(let systemImage):
                CategoryIconTile(systemImage: systemImage, size: 64)
            case .illustration(let image):
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 110)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(HomeTheme.text)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            action
                .labelStyle(.prominentButton)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(HomeTheme.accentFill)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 8)
    }
}

/// An icon close to its text, beside the first line when the text wraps. Inside a List or Form the system's style
/// puts the text after a wide icon column and tints the icon with the accent; this keeps the label's own foreground.
struct IconAndTextLabelStyle: LabelStyle {
    /// Icons sit 8 to 12 pt from body-size text everywhere; a `ListMark` keeps 12.
    static let spacing: CGFloat = 8
    /// Beside footnote and caption text, where 8 pt already looks too far.
    static let compactSpacing: CGFloat = 5

    var spacing = Self.spacing

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == IconAndTextLabelStyle {
    /// For every `Label` shown in a List or Form, and on the app's buttons.
    static var iconAndText: IconAndTextLabelStyle { IconAndTextLabelStyle() }
    /// The same for footnote and caption text.
    static var compactIconAndText: IconAndTextLabelStyle { IconAndTextLabelStyle(spacing: IconAndTextLabelStyle.compactSpacing) }
    /// The same style under the name `LoamEmptyState` uses.
    static var prominentButton: IconAndTextLabelStyle { iconAndText }
}

extension View {
    /// An empty state sits on the screen itself, not on a card. Goes on its row or `Section`.
    func emptyStateRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// Centres an empty state in the space its list has left, so it goes on the state itself.
    /// `listHeight` comes from `readsHeight` on the list; `above` is the height of whatever sits over the state.
    func centeredEmptyState(listHeight: CGFloat, above: CGFloat = 0) -> some View {
        // The list's own margin and the row's insets; without them the list would scroll by that much.
        let listMargins: CGFloat = 56
        return frame(minHeight: max(listHeight - above - listMargins, 0))
    }

    /// The height a list shows between the bars, taken from its scroll view so a searchable list
    /// measures like any other. iOS 17 has only the list's frame.
    @ViewBuilder
    func readsVisibleHeight(_ height: Binding<CGFloat>) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            } action: { _, visible in height.wrappedValue = visible }
        } else {
            readsHeight(height)
        }
    }

    func readsHeight(_ height: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
    }
}

extension LoamEmptyState where Action == EmptyView {
    init(title: String, message: String, illustration: ImageResource) {
        self.init(title: title, message: message, illustration: illustration) { EmptyView() }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// A glyph on a soft round tile. Categories and outcomes bring their color; without one the tile is neutral,
/// as in Settings.
struct CategoryIconTile: View {
    let systemImage: String
    var color: Color?
    var size: CGFloat = 36

    @Environment(\.colorScheme) private var colorScheme

    /// Circled glyph variants double up with the tile's own shape; the tile uses the bare glyph.
    private var glyph: String {
        let suffix = ".circle.fill"
        guard systemImage.hasSuffix(suffix) else { return systemImage }
        let bare = String(systemImage.dropLast(suffix.count))
        return UIImage(systemName: bare) == nil ? systemImage : bare
    }

    var body: some View {
        Image(systemName: glyph)
            .font(.system(size: size * 0.44, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(color ?? HomeTheme.text)
            .frame(width: size, height: size)
            .background(
                color?.opacity(colorScheme == .dark ? 0.22 : 0.14) ?? Color(.tertiarySystemFill),
                in: HomeTheme.markShape(size: size)
            )
            .accessibilityHidden(true)
    }
}

#if DEBUG
/// `-seedUnseen N` shows the N newest expenses as new from Apple Pay and never clears them, for screenshots.
enum UnseenHighlight {
    static var debugSeedCount: Int? {
        let count = UserDefaults.standard.integer(forKey: "seedUnseen")
        return count > 0 ? count : nil
    }
}
#endif
