#if LOAM_MESSAGES || (DEBUG && targetEnvironment(simulator))
import SwiftUI

/// Centers short cards in the compact drawer, and lets long translations and larger text scroll.
struct MessagePage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) { content }
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct MessageAmount: View {
    let money: Money

    var body: some View {
        Text(MoneyFormatter.string(from: money))
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MessageExpenseDetails: View {
    let expense: SharedExpenseSummary
    let owner: UUID
    let payer: String?
    let answering: Bool
    let failed: Bool
    var changed = false
    let answer: (ExpenseShareResponseAction) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MessagePage {
            CategoryIconTile(systemImage: expense.category.systemImage, color: expense.category.color, size: 64)
            VStack(spacing: 6) {
                Text(expense.displayTitle ?? String(localized: "Expense"))
                    .font(.title3.bold())
                if let date = CalendarDateCodec.date(from: expense.spentAt) {
                    Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: AppPreferences.timeZone)))
                        .font(.subheadline)
                        .foregroundStyle(HomeTheme.secondary)
                }
            }
            if let share = expense.share(for: owner) {
                VStack(spacing: 4) {
                    Text("Your share").foregroundStyle(HomeTheme.secondary)
                    MessageAmount(money: Money(amountMinor: share.amountMinor, currencyCode: expense.currency))
                }
            }
            VStack(spacing: 12) {
                InfoRow("Total", value: MoneyFormatter.string(from: Money(amountMinor: expense.amountMinor, currencyCode: expense.currency)))
                if let payer {
                    Divider()
                    InfoRow("Paid by", value: payer)
                }
            }
            .padding(16)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)

            switch expense.cardState(for: owner) {
            case .awaitingAnswer:
                if changed {
                    Text("This expense changed. Check your share before answering.")
                        .font(.footnote)
                        .foregroundStyle(HomeTheme.secondary)
                } else if failed {
                    Text("Couldn't send your answer. Try again.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if answering {
                    ProgressView().frame(minHeight: 44)
                } else {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        Button("Reject") { answer(.reject) }.buttonStyle(.loamSecondary)
                        Button("Accept") { answer(.accept) }.buttonStyle(.loamPrimary)
                    }
                }
            case .accepted:
                Label("You accepted this expense.", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconAndText)
                    .foregroundStyle(.green)
            case .rejected:
                Label("You rejected this expense.", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconAndText)
                    .foregroundStyle(.red)
            case .yours:
                Text("This is your expense.").foregroundStyle(HomeTheme.secondary)
            case .refunded, .notForYou:
                EmptyView()
            }
        }
    }
}

struct MessageReminders: View {
    let balances: [MessageBalance]
    let choose: (MessageBalance) -> Void

    var body: some View {
        if balances.isEmpty {
            MessagePage {
                LoamEmptyState(title: String(localized: "Nobody owes you"),
                               message: String(localized: "Only confirmed balances can be sent as reminders."),
                               illustration: .emptySettled)
            }
        } else {
            List(balances) { balance in
                Button { choose(balance) } label: {
                    ListRow(Text(balance.name), mark: ListMark(.person(balance.personId, name: balance.name))) {
                        HStack(spacing: 8) {
                            Text(MoneyFormatter.string(from: balance.money))
                                .monospacedDigit()
                                .foregroundStyle(.green)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(HomeTheme.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.plain)
                .listRowCard()
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 8, for: .scrollContent)
            .scrollContentBackground(.hidden)
        }
    }
}

struct MessageBalanceDetails: View {
    let balance: MessageBalance
    var changed = false
    var prepare: (() -> Void)?

    var body: some View {
        MessagePage {
            AvatarInitials(userId: balance.personId, size: 64, name: balance.name)
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                if balance.amountMinor > 0 {
                    Text("\(balance.name) owes you")
                } else {
                    Text("You owe \(balance.name)")
                }
                MessageAmount(money: balance.money)
            }
            if let prepare {
                if changed {
                    Text("The balance changed in the meantime. Check it and try again.")
                        .font(.headline)
                }
                Text("Only the two of you can see the balance. A reminder doesn’t record a payment.")
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                Button("Prepare reminder", action: prepare).buttonStyle(.loamPrimary)
            } else {
                Text("Current balance in Loam")
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
    }
}
#endif
