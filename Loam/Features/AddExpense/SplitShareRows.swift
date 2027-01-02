import SwiftUI

/// A separate field tile for each share. The person is the label and the unit stays visible
/// even while editing. The result of a percentage belongs under the person’s name.
struct SplitShareField: View {
    let person: ItemParticipant
    let currencyCode: String
    let isPercentage: Bool
    let equivalent: String?
    @Binding var value: Int?
    var remove: (() -> Void)?
    var isPlaceholder = false

    @State private var isFocused = false
    @State private var editingText: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Keep the same text field and focus when the input moves onto a line of its own.
        let stacked = typeSize.isAccessibilitySize || (!isPercentage && typeSize >= .xxLarge)
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            HStack(spacing: ListMark.spacing) {
                if let remove {
                    Button(action: remove) {
                        SelectableAvatar(userId: person.id, name: person.name, isSelected: true)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove")
                    .accessibilityValue(person.name)
                } else {
                    ListMark(.person(person.userId, name: person.name))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                        .foregroundStyle(isFocused ? HomeTheme.accent : HomeTheme.text)
                        .lineLimit(equivalent != nil || isPlaceholder || stacked ? 1 : 2)
                        .accessibilityHidden(true)
                    if let equivalent {
                        Text(equivalent)
                            .font(.footnote)
                            .foregroundStyle(HomeTheme.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    } else if isPlaceholder {
                        Text("No account").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                number
                Text(verbatim: isPercentage ? "%" : currencyCode)
                    .foregroundStyle(HomeTheme.secondary)
                    .fixedSize()
            }
            .layoutPriority(1)
        }
        .font(.system(.body, design: .rounded))
        .padding(.leading, HomeTheme.rowPadding)
        .padding(.trailing, FieldTileMetrics.horizontalPadding)
        .padding(.vertical, FieldTileMetrics.verticalPadding)
        .fieldTileSurface(isFocused: isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused { LoamFeedback.selection() } else { editingText = nil }
        }
    }

    /// Reserve the full body-size number, both editor insets and room for the caret.
    /// Amounts and percentages use the same font even when a name wraps.
    private var number: some View {
        let text = isPercentage ? value.map(String.init) ?? "" : amountText
        return Text(verbatim: text.isEmpty ? "0,00" : text)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, 16)
            .frame(minWidth: 48, alignment: .trailing)
            .hidden()
            .overlay {
                ShareNumberInput(
                    person: person, percentage: isPercentage, text: editingText ?? text,
                    focused: $isFocused, edited: edit
                )
                // Give selection handles room beyond the line box and the last digit.
                .padding(.vertical, -12)
                .padding(.trailing, -6)
            }
    }

    private func edit(_ raw: String) -> String {
        if isPercentage {
            let percent = Int(raw.filter(\.isNumber).prefix(3)).map { min($0, 100) }
            editingText = percent.map(String.init) ?? ""
            value = percent
        } else {
            let accepted = Money.typedAmount(raw, replacing: amountText)
            editingText = accepted
            value = Money(majorString: accepted, currencyCode: currencyCode)?.amountMinor
        }
        return editingText ?? ""
    }

    /// Keep a trailing comma or zero only while typing.
    private var amountText: String {
        editingText ?? value.map {
            MoneyFormatter.editableAmount(from: Money(amountMinor: $0, currencyCode: currencyCode))
        } ?? ""
    }
}

/// Only actual editing events commit a suggestion. Focus and programmatic updates never do.
private struct ShareNumberInput: UIViewRepresentable {
    let person: ItemParticipant
    let percentage: Bool
    let text: String
    @Binding var focused: Bool
    let edited: (String) -> String

    func makeUIView(context _: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.textAlignment = .right
        field.keyboardType = percentage ? .numberPad : .decimalPad
        field.placeholder = percentage ? "0" : "0,00"
        field.adjustsFontSizeToFitWidth = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(field, action: #selector(Field.changed), for: .editingChanged)
        field.addTarget(field, action: #selector(Field.focusChanged), for: [.editingDidBegin, .editingDidEnd])
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: Field, context _: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ field: Field, context _: Context) {
        field.input = self
        field.accessibilityLabel = person.name
        field.accessibilityIdentifier = "split-share-\(person.userId)"
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: field.traitCollection).pointSize
        field.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        if field.text != text { field.text = text }
        if focused && !field.isFirstResponder {
            DispatchQueue.main.async {
                if field.input?.focused == true { field.becomeFirstResponder() }
            }
        }
    }

    final class Field: UITextField, UITextFieldDelegate {
        var input: ShareNumberInput?

        override func textRect(forBounds bounds: CGRect) -> CGRect {
            bounds.insetBy(dx: 6, dy: 0)
        }

        override func editingRect(forBounds bounds: CGRect) -> CGRect {
            textRect(forBounds: bounds)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            showsWholeSelectionHandles()
        }

        @objc func focusChanged() {
            input?.focused = isFirstResponder
        }

        // UIKit may omit editingChanged when replacing a selection with identical digits.
        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            if !string.isEmpty, let text = textField.text, let selection = Range(range, in: text), text[selection] == string {
                changed()
            }
            return true
        }

        @objc func changed() {
            guard let accepted = input?.edited(text ?? "") else { return }
            if text != accepted { text = accepted }
        }
    }
}
