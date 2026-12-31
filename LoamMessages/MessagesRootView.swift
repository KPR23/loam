import SwiftUI

struct MessagesRootView: View {
    let model: MessagesModel

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .id(model.visit)
        .fontDesign(.rounded)
        .tint(HomeTheme.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HomeTheme.background.ignoresSafeArea())
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .locked:
            MessagePage {
                Image(.loamMark).resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
                Button("Unlock Loam", action: model.unlock).buttonStyle(.loamPrimary).disabled(model.busy)
            }
        case .authenticationUnavailable:
            back(.start)
            status("Open Loam to refresh your lock settings or set a passcode in Settings.", icon: "lock")
        case .signedOut:
            status("Open Loam to sign in.", icon: "person.crop.circle")
        case .sessionExpired:
            status("Open Loam to refresh your sign-in.", icon: "person.crop.circle")
        case .start:
            MessageStart(split: { model.show(.split) }, remind: { model.show(.reminders) })
        case .loading, .inserting:
            ProgressView()
        case .failed:
            back(.start)
            MessagePage {
                CategoryIconTile(systemImage: "wifi.exclamationmark", size: 64)
                Text("Couldn’t load data from Loam.")
                Button("Try again", action: model.retry).buttonStyle(.loamPrimary)
            }
        case .split(let friends, let draftId):
            back(.start)
            if let owner = model.owner {
                MessageComposer(owner: owner, friends: friends, conversation: model.conversation,
                                saving: model.busy, failed: model.writeFailed, save: model.save, draftId: draftId)
            }
        case .recovered(let saved):
            back(.start)
            MessagePage {
                Text("This expense is already saved in Loam.").font(.headline)
                Text(saved.displayTitle ?? String(localized: "Expense"))
                MessageAmount(money: Money(amountMinor: saved.amountMinor, currencyCode: saved.currency))
                Button("Prepare message", action: model.shareRecovered).buttonStyle(.loamPrimary)
                Button("New Expense", action: model.startAnother).frame(minHeight: 44)
            }
        case .reminders(let rows):
            back(.start)
            MessageReminders(balances: rows, choose: model.choose)
        case .confirm(let row, let changed):
            back(.reminders)
            MessageBalanceDetails(balance: row, changed: changed, prepare: model.remind)
                .disabled(model.busy)
        case .reminder(let row):
            if row == nil { back(.start) }
            if let row {
                MessageBalanceDetails(balance: row)
            } else {
                status("No matching debt. It may be settled or meant for someone else.", icon: "lock")
            }
        case .insertionFailed:
            MessagePage {
                CategoryIconTile(systemImage: "message.badge", size: 64)
                if model.hasSavedExpense {
                    Text("Saved in Loam. Couldn’t add the message to this chat.")
                } else {
                    Text("Couldn’t add the message to this chat.")
                }
                Button("Try again", action: model.retryInsertion).buttonStyle(.loamPrimary)
            }
        case .expense(let expense, let payer):
            if let expense, let owner = model.owner, expense.cardState(for: owner) != .notForYou {
                if expense.isRefunded {
                    status("This expense was refunded.", icon: "arrow.uturn.backward")
                } else {
                    MessageExpenseDetails(expense: expense, owner: owner, payer: payer,
                                          answering: model.busy, failed: model.writeFailed, changed: model.expenseChanged, answer: model.answer)
                }
            } else {
                status("This expense isn't for you.", icon: "lock")
            }
        case .repayment(let payment, let name):
            if let payment, let owner = model.owner, payment.cardState(for: owner) != .notForYou {
                repayment(payment, owner: owner, name: name ?? String(localized: "Someone"))
            } else {
                status("This payment isn't for you.", icon: "lock")
            }
        }
    }

    /// Keep old repayment messages readable even though the composer now only prepares reminders.
    private func repayment(_ payment: RepaymentSummary, owner: UUID, name: String) -> some View {
        MessagePage {
            CategoryIconTile(systemImage: payment.isReversed ? "arrow.uturn.backward" : "checkmark",
                             color: payment.isReversed ? HomeTheme.secondary : .green, size: 64)
            MessageAmount(money: Money(amountMinor: payment.amountMinor, currencyCode: payment.currency))
            switch payment.cardState(for: owner) {
            case .paidToYou: Text("\(name) paid you back.")
            case .paidByYou: Text("You paid \(name) back.")
            case .reversed: Text("This payment was taken back.")
            case .notForYou: EmptyView()
            }
            if let date = CalendarDateCodec.date(from: payment.paidAt) {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: AppPreferences.timeZone))).foregroundStyle(HomeTheme.secondary)
            }
        }
    }

    private func back(_ route: MessagesModel.Route) -> some View {
        Button { model.show(route) } label: {
            Label("Back", systemImage: "chevron.left")
                .labelStyle(.iconAndText)
                .frame(minHeight: 44)
        }
        .disabled(model.busy)
        .tint(HomeTheme.text)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ text: LocalizedStringKey, icon: String) -> some View {
        MessagePage {
            CategoryIconTile(systemImage: icon, size: 64)
            Text(text).font(.headline)
        }
    }
}
