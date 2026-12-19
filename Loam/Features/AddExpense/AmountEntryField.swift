import SwiftUI

/// The formatted amount for quick entry and repayments. A text field provides native decimal input.
struct AmountEntryField: View {
    @Binding var text: String
    let currencyCode: String
    var focus: FocusState<Bool>.Binding
    /// Draws the amount in red, e.g. when it exceeds what can be paid.
    var isInvalid = false
    var leading = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var amountSize = 64.0
    @ScaledMetric(relativeTo: .title2) private var currencySize = 22.0

    var body: some View {
        ZStack {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(displayText)
                    .font(.system(size: amountSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(amountStyle)
                    .contentTransition(.numericText(value: displayValue))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)

                Text(currencyCode)
                    .font(.system(size: currencySize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: leading ? .leading : .center)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: displayValue)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isInvalid)

            TextField("", text: sanitizedBinding)
                .keyboardType(.decimalPad)
                .focused(focus)
                .opacity(0.015)
                .accessibilityLabel("Amount")
                .multilineTextAlignment(leading ? .leading : .center)
                // A repayment opens with the debt filled in; typing should replace it, not extend it.
                .selectsAllOnFocus()
        }
        .padding(.horizontal, leading ? 22 : 28)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                focus.wrappedValue = true
            }
        )
        .sensoryFeedback(.selection, trigger: text)
    }

    private var parsedMoney: Money? {
        Money(majorString: text, currencyCode: currencyCode)
    }

    private var amountStyle: AnyShapeStyle {
        if isInvalid { return AnyShapeStyle(Color.red) }
        return parsedMoney != nil || !text.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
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

    private var sanitizedBinding: Binding<String> {
        Binding(
            get: { text },
            set: { text = Money.sanitizeTypingInput($0) }
        )
    }
}
