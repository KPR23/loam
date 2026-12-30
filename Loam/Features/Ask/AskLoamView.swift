#if ASK_LOAM
import SwiftUI

/// The Ask Loam chat: a question box, a few starting questions, and answers as small cards.
struct AskLoamView: View {
    @EnvironmentObject private var authSession: AuthSession
    @Environment(\.dismiss) private var dismiss
    @State private var model = AskLoamModel()
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private let suggestions = [
        String(localized: "How much did I spend this month?"),
        String(localized: "This month vs last month"),
        String(localized: "How much did I spend this year?"),
    ]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("loam.appearance") private var appearance: AppAppearance = .system

    private static let bottomID = "bottom"

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if model.messages.isEmpty { intro.transition(.opacity) }
                        ForEach(model.messages) { message in
                            row(for: message)
                                .id(message.id)
                                .transition(arrival)
                        }
                        if model.isWorking { AskLoamThinking().transition(arrival) }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .padding()
                    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.18), value: model.messages.count)
                    .animation(.easeInOut(duration: 0.2), value: model.isWorking)
                }
                .scrollDismissesKeyboard(.never)
                .onChange(of: model.messages.count) { scrollToBottom(proxy) }
                .onChange(of: model.isWorking) { scrollToBottom(proxy) }
            }
            .safeAreaInset(edge: .bottom) { composer.keepsToastsAbove() }
            .navigationTitle(Text(verbatim: "Loam AI"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .keepsKeyboardUp()
        // The sheet's glass otherwise keeps the style it opened with when the Appearance setting changes.
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { isFocused = true }
    }

    private var arrival: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .offset(y: 16).combined(with: .opacity), removal: .opacity)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask how much you spent in a month or a year, compare two periods, or limit it to a category.")
                .foregroundStyle(.secondary)
            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    send(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(HomeTheme.accent)
                            .accessibilityHidden(true)
                        Text(verbatim: suggestion)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(LoamPressStyle())
            }
        }
    }

    @ViewBuilder
    private func row(for message: AskLoamMessage) -> some View {
        switch message.content {
        case let .question(text):
            Text(text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(HomeTheme.accentFill, in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)
        case let .answer(answer):
            reply { AskLoamAnswerCard(answer: answer) }
        case let .notice(text):
            reply { Text(text).foregroundStyle(.secondary) }
        }
    }

    /// Everything Loam AI says carries its name.
    private func reply(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AskLoamName()
            content()
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask about your spending", text: $draft)
                .focused($isFocused)
                .submitLabel(.send)
                .onSubmit {
                    send(draft)
                    // Return ends editing on its own, and the keyboard stays up here.
                    isFocused = true
                }
                .padding(.horizontal, 16)
                .frame(minHeight: Self.composerHeight)
                .askLoamGlass(in: Capsule())
            Button {
                send(draft)
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(canSend ? Color.white : Color.secondary)
                    .frame(width: Self.composerHeight, height: Self.composerHeight)
                    .askLoamGlass(in: Circle(), tint: canSend ? HomeTheme.accentFill : nil)
                    .contentShape(Circle())
            }
            .buttonStyle(LoamPressStyle())
            .disabled(!canSend)
            .animation(.easeInOut(duration: 0.2), value: canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// The field and the send button share it, so they line up.
    private static let composerHeight: CGFloat = 48

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.isWorking
    }

    private func send(_ text: String) {
        // A question typed while an answer is still coming stays in the box.
        guard !model.isWorking else { return }
        draft = ""
        Task { await model.ask(text, userId: authSession.userId) }
    }
}

private struct AskLoamName: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(decorative: "LoamMark")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
            Text(verbatim: "Loam AI")
                .font(.subheadline.weight(.semibold))
        }
    }
}

/// Shown while an answer is on its way: the mark breathes and a light passes over the line of text.
private struct AskLoamThinking: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            mark
            status
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var mark: some View {
        let image = Image(decorative: "LoamMark")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: 24, height: 24)
        if reduceMotion {
            image
        } else {
            image.phaseAnimator([false, true]) { view, isLarge in
                view.scaleEffect(isLarge ? 1.12 : 0.9)
            } animation: { _ in .easeInOut(duration: 0.6) }
        }
    }

    @ViewBuilder
    private var status: some View {
        let text = Text("Loam AI is checking your expenses…").font(.subheadline)
        if reduceMotion {
            text.foregroundStyle(.secondary)
        } else {
            TimelineView(.animation) { context in
                // One pass of the light every 1.4 seconds, starting and ending off the text.
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                text.foregroundStyle(LinearGradient(
                    colors: [.secondary, .primary, .secondary],
                    startPoint: UnitPoint(x: phase * 2 - 1, y: 0.5),
                    endPoint: UnitPoint(x: phase * 2, y: 0.5)
                ))
            }
        }
    }
}

private extension View {
    /// Liquid Glass, so the composer belongs to the sheet's own glass instead of sitting on a solid bar.
    @ViewBuilder
    func askLoamGlass(in shape: some Shape, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.thinMaterial), in: shape)
        }
    }
}

private struct AskLoamAnswerCard: View {
    let answer: SpendingAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let name = answer.categoryName {
                Text(name).font(.subheadline).foregroundStyle(.secondary)
            }
            periodRow(answer.current)
            if let comparison = answer.comparison {
                periodRow(comparison)
                if let line = differenceLine(comparison: comparison) {
                    Text(line).font(.subheadline.weight(.medium))
                }
            }
            if answer.comparison != nil, isInProgress {
                Text("This period isn't over yet, so the totals may still change.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if answer.current.unconvertedCount + (answer.comparison?.unconvertedCount ?? 0) > 0 {
                Text("Some expenses in other currencies are left out until exchange rates load.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: HomeTheme.cardShape)
        .accessibilityElement(children: .combine)
    }

    private var isInProgress: Bool {
        let now = Date()
        return answer.current.period.contains(now) || (answer.comparison?.period.contains(now) ?? false)
    }

    private func periodRow(_ total: SpendingPeriodTotal) -> some View {
        HStack {
            Text(SpendingPeriodTitle.string(for: total.period))
            Spacer()
            Text(MoneyFormatter.string(from: total.total)).font(.headline).monospacedDigit()
        }
    }

    private func differenceLine(comparison: SpendingPeriodTotal) -> String? {
        guard let difference = answer.differenceMinor else { return nil }
        let title = SpendingPeriodTitle.string(for: comparison.period)
        let amount = MoneyFormatter.string(from: Money(amountMinor: abs(difference), currencyCode: answer.current.total.currencyCode))
        if difference == 0 { return String(localized: "Same as \(title)") }
        let percent = answer.differencePercent.map { (abs($0) / 100).formatted(.percent.precision(.fractionLength(0...1))) }
        switch (difference > 0, percent) {
        case let (true, percent?): return String(localized: "Up \(amount) (\(percent)) from \(title)")
        case (true, nil): return String(localized: "Up \(amount) from \(title)")
        case let (false, percent?): return String(localized: "Down \(amount) (\(percent)) from \(title)")
        case (false, nil): return String(localized: "Down \(amount) from \(title)")
        }
    }
}
#endif
