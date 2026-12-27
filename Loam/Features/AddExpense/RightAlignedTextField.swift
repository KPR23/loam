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
        TextField(title, text: $shown, prompt: prompt, axis: axis)
            .multilineTextAlignment(.trailing)
            // VoiceOver would otherwise read the stand-in character.
            .accessibilityValue(text)
            .onChange(of: shown) { _, new in
                let value = Self.value(new)
                if value != text { text = value }
                // Only rewrite the field when its trailing spaces change, so the caret
                // isn't moved while typing in the middle of the text.
                let display = Self.display(value)
                if display != new { shown = display }
            }
            .onChange(of: text) { _, new in
                let display = Self.display(new)
                if display != shown { shown = display }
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
