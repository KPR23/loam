import SwiftUI
import UIKit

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
                .frame(maxWidth: .infinity)

                TextField("", text: $text.sanitizingAmountInput)
                    .keyboardType(.decimalPad)
                    .focused(focus)
                    .opacity(0.015)
                    .accessibilityLabel("Amount")
                    .multilineTextAlignment(.center)
                    // A repayment opens with the debt filled in; typing should replace it, not extend it.
                    .selectsAllOnFocus()
                    .padding(.trailing, currencySelection == nil ? 0 : Self.currencyClearance)
                    .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                        guard currencySelection != nil, let field = note.object as? UITextField, field.keyboardType == .decimalPad else { return }
                        SpikeProbe.shared.attach(field)
                    }
            }
            .padding(.horizontal, 28)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    focus.wrappedValue = true
                }
            )

            if let currencySelection {
                currencyMenu(currencySelection)
                    .padding(.horizontal, 28)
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
            .font(.system(size: 64, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(amountStyle)
            .contentTransition(.numericText(value: displayValue))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    /// The chevron is an overlay, so the code alone sets the baseline that lines up with the amount's.
    private var currencyLabel: some View {
        Text(currencyCode)
            .font(.system(size: 22, weight: .semibold, design: .rounded))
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

@MainActor
final class SpikeProbe {
    static let shared = SpikeProbe()
    var log: [String] = []
    var mode = 0
    weak var field: UITextField?
    private var start = Date()
    private var observers: [Any] = []

    func attach(_ field: UITextField) {
        self.field = field
        guard observers.isEmpty else { return }
        for name in [
            UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification,
            UIResponder.keyboardDidShowNotification, UIResponder.keyboardWillChangeFrameNotification,
            UITextInputMode.currentInputModeDidChangeNotification
        ] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.note(String(note.name.rawValue.replacingOccurrences(of: "Notification", with: "").suffix(18)))
                    if self.mode == 8, self.field?.isFirstResponder == true, !self.isReloading {
                        self.isReloading = true
                        DispatchQueue.main.async { self.field?.reloadInputViews(); self.isReloading = false }
                    }
                }
            })
        }
    }

    private var isReloading = false

    func note(_ text: String) {
        log.append("\(String(format: "%.2f", Date().timeIntervalSince(start))) \(text) t=\(field?.keyboardType.rawValue ?? -1)")
    }

    func willOpen() {
        start = Date(); log = []
        note("willOpen")
        guard let field else { return }
        if mode == 7, let shot = field.window?.windowScene?.screen.snapshotView(afterScreenUpdates: false) {
            let screen = shot.bounds
            let height = keyboardHeight
            let box = UIInputView(frame: CGRect(x: 0, y: 0, width: screen.width, height: height), inputViewStyle: .default)
            box.clipsToBounds = true
            shot.frame.origin.y = height - screen.height
            box.addSubview(shot)
            field.inputView = box
            UIView.performWithoutAnimation { field.reloadInputViews() }
        }
        if mode == 6 {
            let box = UIInputView(frame: CGRect(x: 0, y: 0, width: 402, height: keyboardHeight), inputViewStyle: .keyboard)
            box.backgroundColor = .systemRed
            field.inputView = box
            UIView.performWithoutAnimation { field.reloadInputViews() }
        }
    }

    var keyboardHeight: CGFloat = 340

    func didOpen() {
        note("didOpen")
        guard let field else { return }
        switch mode {
        case 1: field.reloadInputViews()
        case 2: DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { field.reloadInputViews(); self.note("reloaded") }
        case 3:
            UIView.performWithoutAnimation {
                self.note("resign \(field.resignFirstResponder()) become \(field.becomeFirstResponder())")
            }
        case 4:
            field.keyboardType = .numberPad
            field.reloadInputViews()
            field.keyboardType = .decimalPad
            field.reloadInputViews()
        case 5:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                UIView.performWithoutAnimation {
                    self.note("late resign \(field.resignFirstResponder()) become \(field.becomeFirstResponder())")
                }
            }
        default: break
        }
    }

    func didClose() {
        note("didClose")
        guard let field, field.inputView != nil else { return }
        field.inputView = nil
        UIView.performWithoutAnimation { field.reloadInputViews() }
    }

    static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for child in view.subviews { if let found = firstResponder(in: child) { return found } }
        return nil
    }

    func describe() -> String {
        let responder = field?.window.flatMap { Self.firstResponder(in: $0) }
        return (["mode=\(mode) fr=\(responder.map { "\(type(of: $0))" } ?? "-")"] + log.suffix(9)).joined(separator: "\n")
    }
}

final class SpikeMenuButton: UIButton {
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        SpikeProbe.shared.willOpen()
        return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        SpikeProbe.shared.didOpen()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        SpikeProbe.shared.didClose()
    }
}

struct SpikeMenu: UIViewRepresentable {
    func makeUIView(context: Context) -> SpikeMenuButton {
        let button = SpikeMenuButton(type: .system)
        button.setTitle("UIKit menu", for: .normal)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: ["Alpha", "Beta"].map { UIAction(title: $0) { _ in } })
        return button
    }

    func updateUIView(_ button: SpikeMenuButton, context: Context) {}
}

struct SpikeOverlay: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TimelineView(.periodic(from: .now, by: 0.3)) { _ in
                Text(verbatim: SpikeProbe.shared.describe()).font(.system(size: 9)).allowsHitTesting(false)
            }
            HStack {
                ForEach(0..<9, id: \.self) { mode in
                    Button { SpikeProbe.shared.mode = mode } label: { Text(verbatim: "V\(mode)") }
                }
            }
            SpikeMenu().fixedSize()
        }
        .padding(.horizontal, 12)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
            guard SpikeProbe.shared.field?.inputView == nil,
                  let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            SpikeProbe.shared.keyboardHeight = frame.height
        }
    }
}
