import SwiftUI
import UIKit

extension View {
    /// Selects the whole value when a number field starts editing, so typing replaces
    /// it and one tap on delete clears it. It listens for every text field, so applying
    /// it once covers all number fields on screen; non-numeric keyboards are left alone.
    func selectsAllOnFocus() -> some View {
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
            guard let field = notification.object as? UITextField,
                  field.keyboardType == .decimalPad || field.keyboardType == .numberPad
            else { return }
            // Selecting in the same run loop is overwritten by UIKit placing the caret.
            DispatchQueue.main.async { field.selectAll(nil) }
        }
    }

    /// Makes the whole row, not just the field's text, focus the field when tapped.
    func tapsToFocus(_ focus: FocusState<Bool>.Binding) -> some View {
        contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = true }
    }
}

extension Binding where Value == String {
    /// A right-aligned text field doesn't draw a space at the end of its text until
    /// another character follows it. Showing that space as a no-break space makes it
    /// visible right away; the value written back keeps ordinary spaces.
    var showingTrailingSpace: Binding<String> {
        Binding<String>(
            get: {
                let text = wrappedValue
                let trimmed = text.reversed().drop(while: { $0 == " " })
                let spaces = text.count - trimmed.count
                guard spaces > 0 else { return text }
                return String(trimmed.reversed()) + String(repeating: "\u{00A0}", count: spaces)
            },
            set: { wrappedValue = $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
        )
    }
}
