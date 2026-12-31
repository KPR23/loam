import SwiftUI

/// A text field for the value side of a form row: right-aligned, with a trailing
/// space drawn as soon as typing pauses. iOS doesn't draw a space at the end of right-aligned text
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
            }
            .onChange(of: text) {
                // Reads both as they are now: typing may already be ahead of the change that got us here.
                if Self.value(shown) != text { shown = Self.display(text) }
            }
            // Rewriting the field while keys are still arriving drops some of them, so trailing
            // spaces are drawn once typing pauses. The next key cancels the wait.
            .task(id: shown) {
                let display = Self.display(Self.value(shown))
                guard display != shown else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                shown = display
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
