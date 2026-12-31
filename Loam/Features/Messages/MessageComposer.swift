#if LOAM_MESSAGES || (DEBUG && targetEnvironment(simulator))
import SwiftUI

struct MessageStart: View {
    let split: () -> Void
    let remind: () -> Void

    var body: some View {
        MessagePage {
            VStack(spacing: 0) {
                action("Split an expense", detail: "You pay, everyone splits equally.", icon: "person.2.fill",
                       color: HomeTheme.accent, perform: split)
                Divider().padding(.leading, HomeTheme.rowPadding + ListMark.size + ListMark.spacing)
                action("Remind about repayment", detail: "Choose who owes you.", icon: "bell.fill",
                       color: .orange, perform: remind)
            }
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
        }
    }

    private func action(_ title: LocalizedStringKey, detail: LocalizedStringKey, icon: String, color: Color,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            ListRow(Text(title), mark: ListMark(.icon(icon, color: color)), detail: Text(detail)) {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HomeTheme.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(HomeTheme.rowInsets)
        }
        .buttonStyle(LoamPressStyle())
    }
}

/// A split always includes the payer. The conversation can suggest a friend but never limits the selection.
struct MessageComposer: View {
    let owner: UUID
    let friends: [MessageFriend]
    let conversation: ConversationFriend?
    let saving: Bool
    let failed: Bool
    let save: (MessageSplit, UUID?) -> Void
    let draftId: UUID

    @State private var day = Date()
    @State private var amount = ""
    @State private var currency = AppPreferences.defaultCurrencyCode
    @State private var title = ""
    @State private var category = ExpenseCategory.other
    @State private var selected = Set<UUID>()
    @State private var remember = false
    @State private var appliedSuggestion = false
    @FocusState private var amountFocused: Bool

    private var split: MessageSplit? {
        guard let money = Money(majorString: amount, currencyCode: currency) else { return nil }
        return MessageSplit(id: draftId, owner: owner, friends: selected, money: money,
                            title: title, category: category, date: day)
    }

    var body: some View {
        if friends.isEmpty {
            MessagePage {
                LoamEmptyState(title: String(localized: "Add a friend in Loam"),
                               message: String(localized: "Choose a friend with a Loam account to split a bill in Messages."),
                               illustration: .emptyFriends)
            }
        } else {
            form
                .onAppear {
                    guard !appliedSuggestion else { return }
                    appliedSuggestion = true
                    if let suggested = conversation?.suggestion(in: friends) {
                        selected = [suggested]
                        remember = true
                    }
                }
        }
    }

    private var form: some View {
        ScrollView {
            VStack(spacing: FieldTileMetrics.groupSpacing) {
                VStack(spacing: FieldTileMetrics.spacing) {
                    AmountEntryField(text: $amount, currencyCode: currency, currencySelection: $currency,
                                     focus: $amountFocused, isInvalid: !amount.isEmpty && !selected.isEmpty && split == nil)
                    HStack(spacing: ListMark.spacing) {
                        categoryMenu
                        TextField("Title (optional)", text: $title)
                            .onChange(of: title) { _, value in
                                title = String(value.unicodeScalars.prefix(200))
                            }
                            .submitLabel(.done)
                    }
                    .padding(.horizontal, HomeTheme.rowPadding)
                    .frame(minHeight: FieldTileMetrics.minHeight)
                    .background(HomeTheme.surface, in: HomeTheme.cardShape)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Split equally")
                        .font(.headline)
                        .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                    VStack(spacing: 0) {
                        person(id: owner, name: String(localized: "You"), payer: true)
                        ForEach(friends) { friend in
                            Divider().padding(.leading, HomeTheme.rowPadding + ListMark.size + ListMark.spacing)
                            Button {
                                amountFocused = false
                                if !selected.insert(friend.id).inserted { selected.remove(friend.id) }
                                remember = selected.count == 1 && selected.first == conversation?.suggestion(in: friends)
                            } label: {
                                person(id: friend.id, name: friend.name, payer: false)
                            }
                            .buttonStyle(LoamPressStyle())
                            .accessibilityAddTraits(selected.contains(friend.id) ? .isSelected : [])
                            .disabled(selected.count >= MessageSplit.maxFriends && !selected.contains(friend.id))
                        }
                    }
                    .background(HomeTheme.surface, in: HomeTheme.cardShape)
                    if selected.count == MessageSplit.maxFriends {
                        Text("You can add up to eight friends.")
                            .font(.footnote)
                            .foregroundStyle(HomeTheme.secondary)
                            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                    }
                    if conversation != nil, selected.count == 1 {
                        Toggle("Remember this friend for this chat", isOn: $remember)
                            .font(.subheadline)
                            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .disabled(saving)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if !amount.isEmpty && !selected.isEmpty && split == nil {
                    Text("Check the amount. Everyone needs a share of at least one cent.")
                        .foregroundStyle(.red)
                } else if failed {
                    Text("Couldn’t confirm the save. Retry or check Loam before starting over.")
                        .foregroundStyle(.red)
                } else {
                    Text("Saves in Loam now. Send the message separately.")
                        .foregroundStyle(HomeTheme.secondary)
                }
                Button {
                    if let split { save(split, remember ? selected.first : nil) }
                } label: {
                    SavingActionLabel(title: "Save and prepare message", isSaving: saving)
                }
                .buttonStyle(.loamPrimary)
                .disabled(split == nil || saving)
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(HomeTheme.background)
        }
    }

    private var categoryMenu: some View {
        Menu {
            Picker("Category", selection: $category) {
                ForEach(ExpenseCategory.allCases) { choice in
                    Label(choice.displayName, systemImage: choice.systemImage).tag(choice)
                }
            }
        } label: {
            ListMark(.icon(category.systemImage, color: category.color))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private func person(id: UUID, name: String, payer: Bool) -> some View {
        ListRow(Text(name), mark: ListMark(.person(id, name: name)), detail: payer ? Text("Paid by you") : nil) {
            HStack(spacing: 8) {
                if let share = split?.shares.first(where: { $0.userId == id }) {
                    Text(MoneyFormatter.string(from: Money(amountMinor: share.amountMinor, currencyCode: currency)))
                        .monospacedDigit()
                }
                if !payer {
                    let picked = selected.contains(id)
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(picked ? HomeTheme.accent : HomeTheme.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(HomeTheme.rowInsets)
    }
}
#endif

#if DEBUG && targetEnvironment(simulator) && !LOAM_MESSAGES
/// Messages owns the extension's window. CI hosts the same SwiftUI views here with fixed data,
/// without signing into iMessage or putting a draft in a real conversation.
struct MessageScreenshot: View {
    let screen: String
    // SwiftUI retains the selected IDs when it rebuilds this view for the other appearance.
    private let owner = Self.sampleID(1)
    private let friends = [MessageFriend(id: Self.sampleID(2), name: "Marta Kowalska"),
                           MessageFriend(id: Self.sampleID(3), name: "Philip Nowak"),
                           MessageFriend(id: Self.sampleID(4), name: "Alex Green")]

    private static func sampleID(_ index: UInt8) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, index))
    }

    var body: some View {
        VStack(spacing: 0) {
            switch screen {
            case "split":
                MessageComposer.sample(owner: owner, friends: friends)
            case "answer":
                MessageExpenseDetails(expense: expense, owner: owner, payer: friends[0].name,
                                      answering: false, failed: false, answer: { _ in })
            case "reminder":
                MessageBalanceDetails(balance: MessageBalance(personId: friends[0].id, name: friends[0].name,
                                                              currency: "PLN", amountMinor: 6425), prepare: {})
            default:
                MessageStart(split: {}, remind: {})
            }
        }
        .fontDesign(.rounded)
        .tint(HomeTheme.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HomeTheme.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message-\(screen)")
    }

    private var expense: SharedExpenseSummary {
        let payer = friends[0].id
        return SharedExpenseSummary(id: UUID(), title: "Dinner in Gdynia", amountMinor: 12850, currency: "PLN",
                                    spentAt: "2026-12-29", paidBy: payer, createdBy: payer, isRefunded: false,
                                    shares: [.init(userId: owner, amountMinor: 6425, status: .pending),
                                             .init(userId: payer, amountMinor: 6425, status: .accepted)], category: .dining)
    }
}

private extension MessageComposer {
    static func sample(owner: UUID, friends: [MessageFriend]) -> Self {
        var form = Self(owner: owner, friends: friends, conversation: nil, saving: false, failed: false, save: { _, _ in }, draftId: UUID())
        form._amount = State(initialValue: "128,50")
        form._title = State(initialValue: "Dinner in Gdynia")
        form._category = State(initialValue: .dining)
        form._selected = State(initialValue: Set(friends.prefix(2).map(\.id)))
        return form
    }
}
#endif
