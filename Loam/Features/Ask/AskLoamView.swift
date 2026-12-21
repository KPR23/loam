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

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if model.messages.isEmpty { intro }
                        ForEach(model.messages) { message in
                            row(for: message).id(message.id)
                        }
                        if model.isWorking {
                            EmberMark(size: 28, isThinking: true)
                                .padding(.leading, 4)
                                .accessibilityElement()
                                .accessibilityLabel("Loading")
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.messages.count) {
                    if let last = model.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Ask Loam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { isFocused = true }
    }

    /// Ember, one line on what to ask, and three questions to start with as plain rows.
    private var intro: some View {
        VStack(alignment: .leading, spacing: Aurora.Space.l) {
            EmberMark(size: 48)
                .frame(maxWidth: .infinity)
                .padding(.top, Aurora.Space.xl)
            Text("Ask how much you spent in a month or a year, compare two periods, or limit it to a category.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button {
                        send(suggestion)
                    } label: {
                        HStack {
                            Text(verbatim: suggestion)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, Aurora.Space.m)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if suggestion != suggestions.last {
                        Divider().overlay(Aurora.hairline)
                    }
                }
            }
            .padding(.horizontal, Aurora.Space.l)
            .background(Aurora.raised, in: .rect(cornerRadius: Aurora.radius))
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
        case let .answer(answer):
            AskLoamAnswerCard(answer: answer)
        case let .notice(text):
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Ask about your spending", text: $draft)
                .focused($isFocused)
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .modifier(GlassCard(radius: 22))
            Button {
                send(draft)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title)
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isWorking)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func send(_ text: String) {
        // A question typed while an answer is still coming stays in the box.
        guard !model.isWorking else { return }
        let question = text
        draft = ""
        Task { await model.ask(question, userId: authSession.userId) }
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
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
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
