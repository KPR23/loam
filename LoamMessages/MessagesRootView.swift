import SwiftUI

struct MessagesRootView: View {
    let model: MessagesModel
    let send: (SharedExpenseSummary) -> Void

    var body: some View {
        switch model.screen {
        case .signedOut:
            SignInStatusView(needsRefresh: false)
        case .sessionExpired:
            SignInStatusView(needsRefresh: true)
        case .expenses(let load):
            tabs {
                ExpenseListView(
                    load: load,
                    emptyText: "No shared expenses yet. Split an expense with a friend in Loam first.",
                    emptyImage: "tray",
                    rowImage: "paperplane",
                    pick: send,
                    retry: model.reload
                )
            }
        case .pending(let load):
            tabs {
                ExpenseListView(
                    load: load,
                    emptyText: "Nothing waiting for your answer.",
                    emptyImage: "checkmark.circle",
                    rowImage: "chevron.right",
                    pick: { model.showExpense(id: $0.id, fromList: true) },
                    retry: model.reload
                )
            }
        case .debts(let load):
            tabs {
                DebtListView(load: load, pick: model.showSettle, retry: model.reload)
            }
        case .expense(let card):
            VStack(spacing: 0) {
                if card.cameFromList { backButton(disabled: card.isAnswering, model.showPending) }
                ExpenseCardView(card: card, answer: model.answer, retry: model.reload)
            }
        case .settle(let card):
            SettleView(card: card, confirm: model.settle, back: model.showDebts)
        case .repayment(let card):
            RepaymentCardView(card: card, retry: model.reload)
        }
    }

    private func tabs<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Picker("Show", selection: Binding(get: { model.tab ?? .send }, set: model.show)) {
                Text("Send").tag(MessagesModel.Tab.send)
                Text("To accept").tag(MessagesModel.Tab.pending)
                Text("Settle up").tag(MessagesModel.Tab.debts)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top])
            content()
        }
    }

    private func backButton(disabled: Bool, _ action: @escaping () -> Void) -> some View {
        HStack {
            Button(action: action) {
                Label("Back", systemImage: "chevron.left")
            }
            .disabled(disabled)
            Spacer()
        }
        .padding([.horizontal, .top])
    }
}
