import SwiftUI

/// A text field for the value side of a form row: right-aligned, with a trailing
/// space drawn right away. iOS doesn't draw a space at the end of right-aligned text
/// until another character follows it, whatever whitespace character it is (even a
/// no-break space). So trailing spaces are shown as U+2800 (braille blank), which
/// isn't whitespace, and turned back into ordinary spaces in the value written back.
/// Chain further modifiers on it as on a `TextField`.
struct RightAlignedTextField: View {
    private static let standIn: Character = "\u{2800}"

    let title: LocalizedStringKey
    @Binding var text: String
    var prompt: Text?
    var axis: Axis = .horizontal

    @State private var shown: String

    init(title: LocalizedStringKey, text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.axis = axis
        _shown = State(initialValue: Self.display(text.wrappedValue))
    }

    var body: some View {
        TextField(title, text: typed, prompt: prompt, axis: axis)
            .multilineTextAlignment(.trailing)
            // VoiceOver would otherwise read the stand-in character.
            .accessibilityValue(text)
            .onChange(of: text) {
                // Reads both as they are now: typing may already be ahead of the change that got us here.
                if Self.value(shown) != text { shown = Self.display(text) }
            }
    }

    /// Swaps trailing spaces as each character is typed. Rewriting the field later, from
    /// `onChange`, dropped whatever was typed in between, such as the letters after a space.
    private var typed: Binding<String> {
        Binding {
            shown
        } set: { new in
            let value = Self.value(new)
            shown = Self.display(value)
            if value != text { text = value }
        }
    }

    private static func display(_ value: String) -> String {
        let spaces = value.reversed().prefix(while: { $0 == " " }).count
        guard spaces > 0 else { return value }
        return String(value.dropLast(spaces)) + String(repeating: standIn, count: spaces)
    }

    private static func value(_ display: String) -> String {
        display.replacingOccurrences(of: String(standIn), with: " ")
    }
}
