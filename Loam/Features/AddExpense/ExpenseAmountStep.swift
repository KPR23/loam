import SwiftUI

/// The first step of a new expense: how much, and on what.
struct ExpenseAmountStep: View {
    @Binding var form: ExpenseForm
    /// Drives the amount's entrance.
    let isShown: Bool
    let isScanning: Bool
    let focus: FocusState<Bool>.Binding
    let onAddNow: () -> Void
    let onNext: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            AmountEntryField(text: $form.amountText, currencyCode: form.currencyCode, currencySelection: $form.currencyCode, focus: focus)
                .scaleEffect(isShown ? 1 : 0.9)
                .opacity(isShown ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3), value: isShown)

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                ExpenseCategoryPicker(category: $form.category, style: .chip)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        focus.wrappedValue = false
                        onAddNow()
                    } label: {
                        Label("Add now", systemImage: "checkmark")
                    }
                    .buttonStyle(.loamSecondary)
                    .accessibilityHint("Saves this expense without opening details")

                    Button {
                        LoamFeedback.tap()
                        onNext()
                        focus.wrappedValue = false
                    } label: {
                        Label("Next", systemImage: "arrow.right")
                    }
                    .buttonStyle(.loamPrimary)
                    .accessibilityLabel("Add details")
                }
                .disabled(form.amountMinor <= 0 || isScanning)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        // On wide windows the amount and its buttons stay together in a centred column.
        .adaptiveColumn(maxWidth: AdaptiveLayout.formColumnWidth)
        .frame(maxHeight: .infinity)
        .background(HomeTheme.background.ignoresSafeArea())
    }
}
