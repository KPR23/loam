#if ASK_LOAM
import SwiftUI

struct AskLoamView: View {
    @EnvironmentObject private var authSession: AuthSession
    @Environment(\.dismiss) private var dismiss
    @State private var model = AskLoamModel()
    @State private var draft = ""
    @FocusState private var isFocused: Bool
    /// Set for a moment after Return, which ends editing on its own.
    @State private var takesFocusBack = false

    private let starters = SpendingSuggestion.starters()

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
                        if !model.suggestions.isEmpty { followUps.transition(.opacity) }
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
                ToolbarItem(placement: .topBarLeading) { newChatButton }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                }
            }
        }
        .keepsKeyboardUp()
        // The sheet's glass otherwise keeps the style it opened with when the Appearance setting changes.
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { isFocused = true }
    }

    /// A new model drops the questions, what "and in November?" goes on from, and an answer still on its way.
    private var newChatButton: some View {
        Button {
            LoamFeedback.tap()
            model = AskLoamModel()
        } label: {
            Label("New chat", systemImage: "square.and.pencil")
        }
        .labelStyle(.iconOnly)
        .tint(HomeTheme.text)
        .disabled(model.messages.isEmpty)
    }

    private var arrival: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .offset(y: 16).combined(with: .opacity), removal: .opacity)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask about any period, category or shop: totals, averages, top lists, changes and what's owed. Answers are worked out on this iPhone.")
                .foregroundStyle(.secondary)
            ForEach(starters) { suggestion in
                Button {
                    send(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(HomeTheme.accent)
                            .accessibilityHidden(true)
                        Text(verbatim: suggestion.title)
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

    private var followUps: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(model.suggestions) { suggestion in
                    Button {
                        send(suggestion)
                    } label: {
                        Text(verbatim: suggestion.title)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(.thinMaterial, in: Capsule())
                    }
                    .buttonStyle(LoamPressStyle())
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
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
        case let .balances(balances):
            reply { AskLoamBalancesCard(balances: balances) }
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
                    // Setting the focus here is too early at times: the field still has it, and gives it up right after.
                    takesFocusBack = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        takesFocusBack = false
                    }
                }
                .onChange(of: isFocused) {
                    if !isFocused, takesFocusBack { isFocused = true }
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

    private func send(_ suggestion: SpendingSuggestion) {
        guard !model.isWorking else { return }
        Task { await model.ask(suggestion, userId: authSession.userId) }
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

#endif
