import SwiftUI

/// An on-screen number pad for amount entry: a 3×4 grid of large digits in a rounded container, the locale's
/// decimal separator and a backspace key. It edits the same `1234,5` text the system pad did,
/// so `Money.sanitizeTypingInput` still decides what is valid.
struct AmountKeypad: View {
    @Binding var text: String

    /// Whole-number digits allowed before the separator, enough for any expense in minor units of an `Int`.
    private static let maxIntegerDigits = 9

    private var decimalSeparator: String {
        Locale.current.decimalSeparator ?? ","
    }

    private let rows: [[Key]] = [
        [.digit(1), .digit(2), .digit(3)],
        [.digit(4), .digit(5), .digit(6)],
        [.digit(7), .digit(8), .digit(9)],
        [.separator, .digit(0), .backspace],
    ]

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row], id: \.self) { key in
                        keyButton(key)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 16)
        // Keeps the container clear of the buttons above it.
        .padding(.top, 12)
    }

    private func keyButton(_ key: Key) -> some View {
        Button {
            press(key)
        } label: {
            keyLabel(key)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .contentShape(Rectangle())
        }
        .buttonStyle(KeypadButtonStyle())
        .accessibilityLabel(accessibilityLabel(for: key))
        .accessibilityAddTraits(.isKeyboardKey)
        .accessibilityIdentifier(identifier(for: key))
        .modifier(ClearOnLongPress(isEnabled: key == .backspace) { text = "" })
    }

    @ViewBuilder
    private func keyLabel(_ key: Key) -> some View {
        switch key {
        case .digit(let digit):
            Text("\(digit)")
                .font(.system(size: 32, weight: .medium, design: .rounded))
        case .separator:
            Text(decimalSeparator)
                .font(.system(size: 32, weight: .medium, design: .rounded))
        case .backspace:
            Image(systemName: "chevron.left")
                .font(.system(size: 24, weight: .semibold))
        }
    }

    private func accessibilityLabel(for key: Key) -> Text {
        switch key {
        case .digit(let digit): Text("\(digit)")
        case .separator: Text("Decimal separator")
        case .backspace: Text("Delete")
        }
    }

    private func identifier(for key: Key) -> String {
        switch key {
        case .digit(let digit): "amount-key-\(digit)"
        case .separator: "amount-key-separator"
        case .backspace: "amount-key-delete"
        }
    }

    private func press(_ key: Key) {
        switch key {
        case .digit(let digit):
            let integerPart = text.split(separator: ",", omittingEmptySubsequences: false).first ?? ""
            if !text.contains(","), integerPart.count >= Self.maxIntegerDigits { return }
            // A lone zero gives way to the next digit instead of becoming "05".
            let base = text == "0" ? "" : text
            text = Money.sanitizeTypingInput(base + String(digit))
        case .separator:
            guard !text.contains(",") else { return }
            text = Money.sanitizeTypingInput(text + ",")
        case .backspace:
            text = String(text.dropLast())
        }
    }

    private enum Key: Hashable {
        case digit(Int)
        case separator
        case backspace
    }
}

/// Holding the backspace key clears the amount; VoiceOver gets the same as an action.
private struct ClearOnLongPress: ViewModifier {
    let isEnabled: Bool
    let clear: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in clear() })
                .accessibilityAction(named: Text("Clear amount"), clear)
        } else {
            content
        }
    }
}

/// No key backgrounds (the container behind the grid is the surface): a key just dims while it is pressed.
private struct KeypadButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .opacity(configuration.isPressed ? 0.35 : 1)
    }
}

#Preview {
    @Previewable @State var text = "12,5"
    AmountKeypad(text: $text)
}
