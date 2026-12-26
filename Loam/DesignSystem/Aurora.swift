import SwiftUI

/// The Aurora design language: a deep night ground lit by one multicoloured wave.
///
/// Keep the vocabulary small. Text uses the system text styles (so Dynamic Type works) plus one display
/// style for headline amounts. Colour is the night ground, three label levels from the system, one
/// hairline, and two share colours: violet for what is yours alone, apricot for your share of splits.
/// Everything else in the app comes from the system (tints, materials, Liquid Glass).
enum Aurora {
    // MARK: Colour

    /// The ground behind every screen.
    static let night = Color(red: 8 / 255, green: 7 / 255, blue: 20 / 255)
    /// A row or card raised a step off the night ground.
    static let raised = Color.white.opacity(0.06)
    /// Hairlines between rows and around raised surfaces.
    static let hairline = Color.white.opacity(0.09)
    /// The app tint: a soft lilac that reads on night and on glass.
    static let tint = Color(red: 201 / 255, green: 186 / 255, blue: 1)

    /// Spending that is yours alone.
    static let personal = Color(red: 185 / 255, green: 166 / 255, blue: 1)
    /// Your share of bills split with others.
    static let split = Color(red: 1, green: 174 / 255, blue: 122 / 255)
    /// Money moving back to you.
    static let incoming = Color(red: 118 / 255, green: 214 / 255, blue: 170 / 255)
    /// Money you owe.
    static let outgoing = Color(red: 1, green: 151 / 255, blue: 82 / 255)

    /// The wave's light, from its cool end to its warm end.
    static let spectrum: [Color] = [
        Color(red: 82 / 255, green: 67 / 255, blue: 1),
        Color(red: 146 / 255, green: 81 / 255, blue: 1),
        Color(red: 241 / 255, green: 75 / 255, blue: 222 / 255),
        Color(red: 1, green: 83 / 255, blue: 127 / 255),
        Color(red: 1, green: 151 / 255, blue: 82 / 255),
        Color(red: 1, green: 224 / 255, blue: 182 / 255)
    ]

    // MARK: Spacing

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Corner radius for raised surfaces; controls use the system's own shapes.
    static let radius: CGFloat = 26
}

extension Font {
    /// The one display style: headline amounts, such as a month's total. Pass a size from
    /// `@ScaledMetric(relativeTo: .largeTitle)` so it follows Dynamic Type.
    static func auroraDisplay(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold).monospacedDigit()
    }
}

/// The aurora glow behind the top of a screen. It sits in the scroll content so it leaves with it,
/// and the list below reads on a calm night ground.
struct AuroraGlow: View {
    var height: CGFloat = 640

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                MeshGradient(
                    width: 3, height: 3,
                    points: [[0, 0], [0.5, 0], [1, 0], [0, 0.55], [0.6, 0.42], [1, 0.6], [0, 1], [0.5, 1], [1, 1]],
                    colors: [
                        Color(red: 0.09, green: 0.06, blue: 0.29), Color(red: 0.17, green: 0.09, blue: 0.44), Color(red: 0.07, green: 0.06, blue: 0.23),
                        Color(red: 0.29, green: 0.15, blue: 0.71), Color(red: 0.76, green: 0.22, blue: 0.56), Color(red: 0.91, green: 0.44, blue: 0.31),
                        Aurora.night, Aurora.night, Aurora.night
                    ]
                )
            } else {
                LinearGradient(colors: [Color(red: 0.29, green: 0.15, blue: 0.71), Color(red: 0.76, green: 0.22, blue: 0.56), Aurora.night],
                               startPoint: .topLeading, endPoint: .bottom)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The night ground with the aurora behind the top of the list. The glow moves with the content, so
/// it leaves with the hero and the expenses read on a calm ground (iOS 18 and later; earlier it stays).
struct AuroraScrollGlow: ViewModifier {
    /// 1 on Expenses; other screens use a quieter glow so Expenses stays the brightest place.
    var intensity: Double = 1

    @State private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, new in
                    offset = max(0, new)
                }
                .background(alignment: .top) { glow.offset(y: -offset) }
                .background(Aurora.night.ignoresSafeArea())
        } else {
            content
                .background(alignment: .top) { glow }
                .background(Aurora.night.ignoresSafeArea())
        }
    }

    private var glow: some View {
        AuroraGlow(height: 620).opacity(intensity).ignoresSafeArea(edges: .top)
    }
}
