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

extension View {
    /// On iOS 26 a menu shrinks back into its button. Presenting a dialog from that
    /// button during the transition can leave the button visible under the popover.
    /// SwiftUI Menu has no dismissal callback, so allow time for the animation.
    @MainActor
    func afterMenuDismissal<Request: Equatable>(
        _ request: Binding<Request?>,
        perform: @escaping @MainActor (Request) -> Void
    ) -> some View {
        let pending = request.wrappedValue
        return task(id: pending) { @MainActor in
            guard let pending else { return }
            if #available(iOS 26, *) {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled, request.wrappedValue == pending else { return }
            request.wrappedValue = nil
            perform(pending)
        }
    }
}
