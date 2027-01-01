#if ASK_LOAM
import SwiftUI

@available(iOS 26.0, *)
extension View {
    /// Adds the Ask Loam bar to a tab view. iOS 26.0 has no switch for the accessory, but drops one with no content.
    @ViewBuilder
    func askLoamBar(isShown: Bool, action: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isShown) { AskLoamAccessory(action: action) }
        } else {
            tabViewBottomAccessory {
                if isShown { AskLoamAccessory(action: action) }
            }
        }
    }
}

/// The Ask Loam bar. Expanded it reads like a text field above the tab bar; inline, in the
/// minimized bar, there is only room for the name.
@available(iOS 26.0, *)
private struct AskLoamAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // The brand coral reads on both light and dark glass, so one original-color asset covers both.
                Image(decorative: "LoamMark")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                if placement == .inline {
                    Text("Ask Loam AI")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Ask about your spending")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask Loam AI")
        .keepsToastsAbove(isInTabBar: placement == .inline)
    }
}
#endif
