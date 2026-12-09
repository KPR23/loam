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
            ExpenseListView(load: load, send: send, retry: model.reload)
        case .expense(let card):
            ExpenseCardView(
                card: card,
                answer: model.answer,
                retry: model.reload
            )
        }
    }
}
