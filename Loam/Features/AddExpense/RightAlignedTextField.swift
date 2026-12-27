import SwiftUI

/// A text field for the value side of a form row: right-aligned, with a trailing
/// space drawn right away. iOS doesn't draw a space at the end of right-aligned text
/// until another character follows it, so it is shown as a no-break space while the
/// value written back keeps ordinary spaces. Chain further modifiers on it as on a
/// `TextField`.
struct RightAlignedTextField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var prompt: Text?
    var axis: Axis = .horizontal

    var body: some View {
        TextField(title, text: visibleSpaces, prompt: prompt, axis: axis)
            .multilineTextAlignment(.trailing)
    }

    private var visibleSpaces: Binding<String> {
        Binding(
            get: {
                let trailingSpaces = text.reversed().prefix(while: { $0 == " " }).count
                guard trailingSpaces > 0 else { return text }
                return String(text.dropLast(trailingSpaces)) + String(repeating: "\u{00A0}", count: trailingSpaces)
            },
            set: { text = $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
        )
    }
}
