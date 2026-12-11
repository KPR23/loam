import SwiftUI
import UIKit

/// A text field that accepts Memoji stickers (adaptive image glyphs) from the emoji keyboard and
/// hands the sticker back as an image. iOS has no picker for Memoji, so the keyboard is the only way in.
@available(iOS 18.0, *)
struct MemojiField: UIViewRepresentable {
    @Binding var image: UIImage?

    func makeUIView(context: Context) -> UITextView {
        let view = EmojiTextView()
        view.supportsAdaptiveImageGlyph = true
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        // The field only summons the emoji keyboard, so it shouldn't show a caret over the button.
        view.tintColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.textAlignment = .center
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        view.accessibilityLabel = String(localized: "Add a Memoji")
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        let parent: MemojiField
        init(_ parent: MemojiField) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            var found: UIImage?
            textView.attributedText.enumerateAttribute(.adaptiveImageGlyph, in: NSRange(location: 0, length: textView.attributedText.length)) { value, _, _ in
                if let glyph = value as? NSAdaptiveImageGlyph, let image = UIImage(data: glyph.imageContent) {
                    found = image
                }
            }
            guard let found else {
                // Plain text isn't a sticker.
                textView.text = ""
                return
            }
            parent.image = found
            // Clear the field so the next sticker replaces this one, and drop the keyboard so
            // the preview and Save button are visible.
            textView.text = ""
            textView.resignFirstResponder()
        }
    }
}

/// Opens on the emoji keyboard, which is where Memoji stickers live.
private final class EmojiTextView: UITextView {
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
    }
}
