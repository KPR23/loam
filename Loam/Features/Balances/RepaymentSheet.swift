import SwiftUI

/// Records money paid outside Loam, either by the viewer to someone they owe or
/// to the viewer by someone who owes them. Laid out like the amount step of
/// Add expense: who it's for, a large amount, then actions.
struct RepaymentSheet: View {
    /// Every open balance with one person, in either direction.
    let balances: [PersonBalance]
    let defaultCurrency: String

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var balanceStore: BalanceStore
    @ObservedObject private var exchangeRates = ExchangeRateStore.shared
    @Environment(\.dismiss) private var dismiss

    /// Kept from when the sheet opened, so the amount doesn't move while someone types it.
    @State private var rates: ExchangeRates
    @State private var selectedId: String
    @State private var amountText = ""
    @State private var note = ""
    @State private var paidAt = Date()
    @State private var isSaving = false
    @State private var showsDatePicker = false
    @State private var errorMessage: String?
    @FocusState private var amountFocused: Bool

    init(balances: [PersonBalance], defaultCurrency: String, rates: ExchangeRates) {
        self.balances = balances
        self.defaultCurrency = defaultCurrency
        let initial = RepaymentOption.options(for: balances, defaultCurrency: defaultCurrency, rates: rates).first
        _rates = State(initialValue: rates)
        _selectedId = State(initialValue: initial?.id ?? "")
        _amountText = State(initialValue: initial.map { MoneyFormatter.editableAmount(from: $0.owed.money) } ?? "")
    }

    private var options: [RepaymentOption] {
        RepaymentOption.options(for: balances, defaultCurrency: defaultCurrency, rates: rates)
    }

    /// Nil once everything is settled, elsewhere say. Another way to repay the same person takes over
    /// from one that is gone.
    private var target: RepaymentOption? {
        options.first { $0.id == selectedId } ?? options.first
    }

    /// Settling usually means the whole balance, so that is where the amount starts.
    private var fullAmountText: String {
        target.map { MoneyFormatter.editableAmount(from: $0.owed.money) } ?? ""
    }

    private var parsedMoney: Money? {
        guard let target else { return nil }
        return Money(majorString: amountText, currencyCode: target.owed.currencyCode)
    }

    private var exceedsLimit: Bool {
        guard let target, let parsedMoney else { return false }
        return parsedMoney.amountMinor > target.maximumMinor
    }

    private var isTooSmall: Bool {
        guard let target, let parsedMoney else { return false }
        return target.isTooSmall(parsedMoney.amountMinor)
    }

    private var isInvalid: Bool { exceedsLimit || isTooSmall }

    private var canSave: Bool {
        (parsedMoney?.amountMinor ?? 0) > 0 && !isInvalid
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let target {
                    Spacer(minLength: 0)

                    AmountEntryField(
                        text: $amountText,
                        currencyCode: target.owed.currencyCode,
                        focus: $amountFocused,
                        isInvalid: isInvalid
                    )
                    debtCaption(target)
                        .padding(.top, 6)
                    detailSentence(target)
                        .padding(.horizontal, 24)
                        .padding(.top, 18)

                    Spacer(minLength: 0)

                    controls
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                } else {
                    LoamEmptyState(
                        title: String(localized: "Nothing left to settle"),
                        message: String(localized: "Nobody owes anything right now."),
                        illustration: .emptySettled
                    )
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HomeTheme.background)
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle("Record repayment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        LoamFeedback.tap()
                        dismiss()
                    }
                    .tint(HomeTheme.text)
                    .disabled(isSaving)
                }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                amountFocused = true
            }
            .task { await loadMissingRates() }
            // Another currency, or the old one disappearing, restarts at the full balance.
            .onChange(of: target?.id) { _, _ in amountText = fullAmountText }
            .errorToast($errorMessage)
        }
        // Like Add expense, the keyboard stays up under the actions, so the floating hide button
        // would sit on Record repayment. Tapping outside the fields still hides the keyboard.
        .hidesFloatingKeyboardButton()
    }

    // MARK: - Person and date

    /// One line under the amount that reads as a sentence, "Paid to Philip · Today, 24 Nov",
    /// where the date is a tappable chip. Wraps onto two lines when it doesn't fit.
    private func detailSentence(_ target: RepaymentOption) -> some View {
        let name = sentenceToken(target.owed.displayName) {
            AvatarView(userId: target.owed.personId, size: 22, name: target.owed.displayName)
        }
        .accessibilityElement(children: .combine)
        let lead = Text(target.isReceiving ? "Received from" : "Paid to").foregroundStyle(HomeTheme.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                lead
                name
                Text("·").foregroundStyle(HomeTheme.tertiary)
                dateToken
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) { lead; name }
                HStack(spacing: 6) { Text("on").foregroundStyle(HomeTheme.secondary); dateToken }
            }
        }
        .font(.system(.body, design: .rounded).weight(.medium))
    }

    /// A tinted capsule for the person and the date in the sentence, led by the person's avatar or a calendar glyph.
    private func sentenceToken<Leading: View>(
        _ title: String,
        @ViewBuilder leading: () -> Leading
    ) -> some View {
        HStack(spacing: 8) {
            leading()
            Text(title)
                .lineLimit(1)
        }
        .fontWeight(.semibold)
        .foregroundStyle(HomeTheme.accent)
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(HomeTheme.accent.opacity(0.12), in: Capsule())
        .contentShape(Capsule())
    }

    // MARK: - Amount context

    /// What is owed, or what the typed amount leaves open. It doubles as the menu of currencies to pay in.
    @ViewBuilder
    private func debtCaption(_ target: RepaymentOption) -> some View {
        Group {
            if options.count > 1 {
                Menu {
                    Picker("Currency", selection: $selectedId) {
                        ForEach(options) { option in
                            Text(owedText(option)).tag(option.id)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        captionText(target)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(isInvalid ? Color.red : HomeTheme.accent)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Choose the currency you settle in")
            } else {
                captionText(target)
                    .foregroundStyle(isInvalid ? Color.red : HomeTheme.secondary)
            }
        }
        .font(.system(.footnote, design: .rounded).weight(.medium))
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .animation(.easeInOut(duration: 0.18), value: isInvalid)
    }

    private func captionText(_ target: RepaymentOption) -> Text {
        if exceedsLimit {
            return Text(target.isReceiving ? "That’s more than they owe you" : "That’s more than you owe")
        }
        if isTooSmall { return Text("That’s too little to record") }
        let paidMinor = parsedMoney?.amountMinor ?? 0
        let left = target.remainder(afterPaying: paidMinor)
        guard paidMinor > 0, left != 0 else { return Text(owedText(target)) }
        let amount = MoneyFormatter.string(from: Money(amountMinor: abs(left), currencyCode: target.owed.currencyCode))
        return left > 0
            ? Text("After this, \(target.owed.displayName) owes you \(amount)")
            : Text("After this, you owe \(amount)")
    }

    private func owedText(_ option: RepaymentOption) -> String {
        "\(option.owed.direction) \(ConvertedAmount.marked(MoneyFormatter.string(from: option.owed.money), isConverted: option.isConverted))"
    }

    // MARK: - Date

    private var dateToken: some View {
        Button(action: openDatePicker) {
            sentenceToken(paidOnText) {
                Image(systemName: "calendar")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Paid on \(paidOnText)")
        .accessibilityHint("Choose the day of the repayment")
        .popover(isPresented: $showsDatePicker) { datePickerPopover }
    }

    private var paidOnText: String { DaySectionTitle.string(for: paidAt, showsYearOutsideCurrent: true) }

    private func openDatePicker() {
        LoamFeedback.tap()
        Keyboard.dismiss()
        showsDatePicker = true
    }

    private var datePickerPopover: some View {
        DatePicker("Paid on", selection: $paidAt, in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .padding(.horizontal, 12)
            .frame(width: 320)
            .presentationCompactAdaptation(.popover)
            .onChange(of: paidAt) { _, _ in showsDatePicker = false }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            FloatingLabelField(title: "Note", text: $note)
                .submitLabel(.done)

            Button {
                Keyboard.dismiss()
                Task { await save() }
            } label: {
                SavingActionLabel(title: "Record repayment", isSaving: isSaving)
            }
            .buttonStyle(.loamPrimaryLarge)
            .disabled(!canSave || isSaving)
        }
    }

    /// Without today's rates some currencies are missing. Once they load they are offered too, and the
    /// sheet starts over from the best guess unless the amount was already changed.
    private func loadMissingRates() async {
        await exchangeRates.ensureRates(for: .currentMonth)
        guard !Task.isCancelled, !isSaving, exchangeRates.rates != rates, amountText == fullAmountText else { return }
        let isBestGuess = selectedId == options.first?.id
        rates = exchangeRates.rates
        if isBestGuess { selectedId = options.first?.id ?? "" }
        amountText = fullAmountText
    }

    private func save() async {
        guard !isSaving, let target, let money = parsedMoney, let userId = authSession.userId else { return }
        isSaving = true
        defer { isSaving = false }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let personId = target.owed.personId
        let savedNote = trimmedNote.isEmpty ? nil : trimmedNote
        do {
            if let settlement = target.settlement(paying: money.amountMinor) {
                try await balanceStore.settle(
                    settlement, with: personId, isReceived: target.isReceiving, amountMinor: money.amountMinor,
                    currencyCode: money.currencyCode, note: savedNote, paidAt: paidAt, userId: userId
                )
            } else if target.isReceiving {
                try await balanceStore.receive(
                    from: personId, amountMinor: money.amountMinor, currencyCode: money.currencyCode,
                    note: savedNote, paidAt: paidAt, userId: userId
                )
            } else {
                try await balanceStore.repay(
                    to: personId, amountMinor: money.amountMinor, currencyCode: money.currencyCode,
                    note: savedNote, paidAt: paidAt, userId: userId
                )
            }
            LoamFeedback.success()
            dismiss()
        } catch {
            // A refused settlement reloads the balances. This view still holds the old ones, so read the
            // store, and start over from the new amount if it moved.
            let current = RepaymentOption.options(
                for: balanceStore.snapshot.balances.filter { $0.personId == personId },
                defaultCurrency: defaultCurrency, rates: rates
            )
            if let option = current.first(where: { $0.id == target.id }), option.owed != target.owed {
                amountText = MoneyFormatter.editableAmount(from: option.owed.money)
            }
            errorMessage = UserFacingError.message(for: error)
        }
    }
}
