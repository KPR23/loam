import Foundation
import Observation

enum Load<Value> {
    case loading
    case loaded(Value)
    case failed
}

/// What the extension shows the one who opened it.
@MainActor @Observable
final class MessagesModel {
    struct ExpenseCard {
        struct Content {
            var summary: SharedExpenseSummary?
            var payerName: String?
            /// What the signed-in person owes of it.
            var ownShareMinor: Int?
            var state: ExpenseCardState
        }

        var id: UUID
        var content: Load<Content> = .loading
        var isAnswering = false
        var answerFailed = false
    }

    enum Screen {
        case signedOut
        /// The app's sign-in has lapsed; only the app renews it.
        case sessionExpired
        case expenses(Load<[SharedExpenseSummary]>)
        case expense(ExpenseCard)
    }

    private(set) var screen: Screen = .expenses(.loading)

    /// Called once an answer is saved, so the bubble can say what was answered.
    var didAnswer: ((SharedExpenseSummary, ExpenseBubbleStatus) -> Void)?

    private var work: Task<Void, Never>?

    func showExpenses() {
        guard let (account, backend) = start() else { return }
        screen = .expenses(.loading)
        work?.cancel()
        work = Task {
            do {
                let expenses = try await backend.sendableExpenses(for: account.userId)
                guard !Task.isCancelled else { return }
                screen = .expenses(.loaded(expenses))
            } catch {
                guard !Task.isCancelled else { return }
                screen = .expenses(.failed)
            }
        }
    }

    func showExpense(id: UUID) {
        guard let (account, backend) = start() else { return }
        screen = .expense(ExpenseCard(id: id))
        work?.cancel()
        work = Task { await loadCard(id: id, userId: account.userId, backend: backend) }
    }

    func reload() {
        switch screen {
        case .signedOut, .sessionExpired: showExpenses()
        case .expenses: showExpenses()
        case .expense(let card): showExpense(id: card.id)
        }
    }

    func answer(_ action: ExpenseShareResponseAction) {
        guard case .expense(var card) = screen, !card.isAnswering,
              case .loaded(let content) = card.content, let summary = content.summary,
              let (account, backend) = start() else { return }
        card.isAnswering = true
        card.answerFailed = false
        screen = .expense(card)
        // Not kept in `work`: opening another screen must not cancel an answer already on its way.
        work?.cancel()
        Task {
            do {
                try await backend.respond(to: card.id, action: action)
                if let status = ExpenseBubbleStatus(answer: action) { didAnswer?(summary, status) }
                await loadCard(id: card.id, userId: account.userId, backend: backend)
            } catch {
                guard case .expense(var failed) = screen, failed.id == card.id else { return }
                // Another device may have answered first, so what the card says may be stale.
                failed.isAnswering = false
                failed.answerFailed = true
                screen = .expense(failed)
            }
        }
    }

    private func loadCard(id: UUID, userId: UUID, backend: ExpenseBackend) async {
        do {
            let summary = try await backend.expense(id: id)
            let payer: String?
            if let summary, summary.paidBy != userId {
                payer = await backend.displayName(of: summary.paidBy)
            } else {
                payer = nil
            }
            guard !Task.isCancelled else { return }
            screen = .expense(ExpenseCard(id: id, content: .loaded(.init(
                summary: summary,
                payerName: payer,
                ownShareMinor: summary?.share(for: userId)?.amountMinor,
                state: .state(of: summary, for: userId)
            ))))
        } catch {
            guard !Task.isCancelled else { return }
            screen = .expense(ExpenseCard(id: id, content: .failed))
        }
    }

    /// The signed-in account and the backend to ask for it, or sets the screen that says why not.
    private func start() -> (SignedInAccount, ExpenseBackend)? {
        guard let account = SignedInAccount.current, let backend = ExpenseBackend(account: account) else {
            screen = .signedOut
            return nil
        }
        guard !account.isExpired else {
            screen = .sessionExpired
            return nil
        }
        return (account, backend)
    }
}
