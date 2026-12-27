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
