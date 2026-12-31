import SwiftUI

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
