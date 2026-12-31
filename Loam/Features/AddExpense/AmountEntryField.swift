import SwiftUI

/// The large, centered amount typed on the first step of adding an expense or
/// recording a repayment. A hidden field drives the keypad; the label animates.
struct AmountEntryField: View {
    @Binding var text: String
    let currencyCode: String
    /// Set when the currency can be changed: a tap on it then opens a menu with the others.
    var currencySelection: Binding<String>? = nil
    var focus: FocusState<Bool>.Binding
    /// Draws the amount in red, e.g. when it exceeds what can be paid.
    var isInvalid = false
    /// Typed on `AmountKeypad` instead of the system's, so there is no text field and nothing to focus.
    var usesKeypad = false
    /// Small and at the end of a row, instead of large in the middle of the screen.
    var isCompact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Keeps the middle of the text field off the currency, which sits past the middle while the amount is short.
    private static let currencyClearance: CGFloat = 80

    var body: some View {
        ZStack {
            ZStack {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    amountLabel
                    currencyLabel
                }
                .frame(maxWidth: .infinity, alignment: isCompact ? .trailing : .center)

                if !usesKeypad {
                    TextField("", text: $text.sanitizingAmountInput)
                        .keyboardType(.decimalPad)
                        .focused(focus)
                        .opacity(0.015)
                        .accessibilityLabel("Amount")
                        .multilineTextAlignment(.center)
                        // A repayment opens with the debt filled in; typing should replace it, not extend it.
                        .selectsAllOnFocus()
                        .padding(.trailing, currencySelection == nil ? 0 : Self.currencyClearance)
                }
            }
            .padding(.horizontal, isCompact ? 0 : 28)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    guard !usesKeypad else { return }
                    focus.wrappedValue = true
                }
            )

            if let currencySelection {
                currencyMenu(currencySelection)
                    .frame(maxWidth: .infinity, alignment: isCompact ? .trailing : .center)
                    .padding(.horizontal, isCompact ? 0 : 28)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: displayValue)
        // Codes differ in width, so the amount slides to its new place instead of jumping there.
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: currencyCode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isInvalid)
        .sensoryFeedback(.selection, trigger: text)
        .sensoryFeedback(.selection, trigger: currencyCode)
    }

    private var amountLabel: some View {
        Text(displayText)
            .font(.system(size: isCompact ? 36 : 64, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(amountStyle)
            .contentTransition(.numericText(value: displayValue))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    /// The chevron is an overlay, so the code alone sets the baseline that lines up with the amount's.
    private var currencyLabel: some View {
        Text(currencyCode)
            .font(.system(size: isCompact ? 17 : 22, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .contentTransition(.opacity)
            .padding(.trailing, currencySelection == nil ? 0 : 20)
            .overlay(alignment: .trailing) {
                if currencySelection != nil {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize()
    }

    /// Lies above the text field, exactly over the currency: the hidden labels only put it there. It reaches past
    /// them to give the finger 44 pt.
    private func currencyMenu(_ selection: Binding<String>) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            amountLabel.hidden()
            currencyLabel.hidden()
                .overlay {
                    Menu {
                        CurrencyOptions(currencyCode: selection)
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -10)
                    .padding(.trailing, -12)
                    .accessibilityLabel("Currency")
                    .accessibilityValue(AppPreferences.currencyName(currencyCode))
                }
        }
    }

    private var parsedMoney: Money? {
        Money(majorString: text, currencyCode: currencyCode)
    }

    private var amountStyle: AnyShapeStyle {
        if isInvalid { return AnyShapeStyle(Color.red) }
        return !text.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
    }

    private var displayValue: Double {
        Double(parsedMoney?.amountMinor ?? 0) / 100.0
    }

    private var displayText: String {
        if text.isEmpty {
            return "0"
        }
        // Typed digits after the separator ("12,0") must stay visible, so the fraction is shown as typed.
        if let comma = text.firstIndex(of: ","), let whole = Money(majorString: String(text[..<comma])) {
            let fraction = text[text.index(after: comma)...]
            return MoneyFormatter.typingAmount(from: whole) + (Locale.current.decimalSeparator ?? ",") + fraction
        }
        if let money = parsedMoney {
            return MoneyFormatter.typingAmount(from: money)
        }
        return text
    }
}

/// Digits drawn by the app. They stay put while a menu is open, which makes the system's keypad turn into letters.
struct AmountKeypad: View {
    @Binding var text: String

    private static let separator = Locale.current.decimalSeparator ?? ","
    private static let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { digit in key(digit) }
                }
            }
            HStack(spacing: 4) {
                key(Self.separator)
                key("0")
                Button { text = String(text.dropLast()) } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 22, weight: .medium))
                }
                .buttonStyle(AmountKeyStyle())
                .buttonRepeatBehavior(.enabled)
                .accessibilityLabel("Delete")
            }
        }
    }

    private func key(_ character: String) -> some View {
        Button { text = Money.sanitizeTypingInput(text + character) } label: {
            Text(verbatim: character)
                .font(.system(size: 28, weight: .medium, design: .rounded))
        }
        .buttonStyle(AmountKeyStyle())
    }
}

private struct AmountKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(HomeTheme.text)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 56)
            .background(HomeTheme.text.opacity(configuration.isPressed ? 0.1 : 0), in: Capsule())
            .contentShape(Rectangle())
            .animation(.easeOut(duration: configuration.isPressed ? 0 : 0.2), value: configuration.isPressed)
    }
}

/// The currencies an expense can be paid in, which can differ from the one totals are shown in.
struct CurrencyOptions: View {
    @Binding var currencyCode: String

    var body: some View {
        Picker("Currency", selection: $currencyCode) {
            ForEach(AppPreferences.supportedCurrencies, id: \.self) { code in
                Text(verbatim: "\(code) · \(AppPreferences.currencyName(code))").tag(code)
            }
        }
    }
}

extension Binding where Value == String {
    /// The same amount text, cleaned up as it is typed.
    var sanitizingAmountInput: Binding<String> {
        Binding(
            get: { wrappedValue },
            set: { wrappedValue = Money.sanitizeTypingInput($0) }
        )
    }
}
