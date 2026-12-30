import SwiftUI
import UIKit

extension View {
    /// Selects the whole value when a number field starts editing, so typing replaces
    /// it and one tap on delete clears it. It listens for every text field, so applying
    /// it once covers all number fields on screen; non-numeric keyboards are left alone.
    func selectsAllOnFocus() -> some View {
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
            guard let field = notification.object as? UITextField, field.isNumeric else { return }
            // Selecting in the same run loop is overwritten by UIKit placing the caret.
            DispatchQueue.main.async {
                field.selectAll(nil)
                field.showsWholeSelectionHandles()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { notification in
            guard let field = notification.object as? UITextField, field.isNumeric else { return }
            field.showsWholeSelectionHandles()
        }
    }

    /// Makes the whole row, not just the field's text, focus the field when tapped.
    func tapsToFocus(_ focus: FocusState<Bool>.Binding) -> some View {
        contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = true }
    }
}

private extension UITextField {
    var isNumeric: Bool { keyboardType == .decimalPad || keyboardType == .numberPad }

    /// The editor inside a text field clips to one line of text, which cuts off the selection handle that hangs
    /// below and to the right of the last digit. A value too long for the field still has to be clipped.
    func showsWholeSelectionHandles() {
        let fits = attributedText.map { $0.size().width <= bounds.width } ?? true
        for editor in subviews where editor is UIScrollView { editor.clipsToBounds = !fits }
    }
}
