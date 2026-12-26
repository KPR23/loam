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
        /// Opened from the list of expenses waiting for an answer, so it can go back there.
        var cameFromList = false
    }

    /// A debt about to be recorded as paid.
    struct SettleCard {
        var debt: Debt
        /// Kept for the life of the screen, so a retry after a lost response records one repayment.
        var operationId = UUID()
        var isSaving = false
        var failed = false
    }

    struct RepaymentCard {
        struct Content {
            var summary: RepaymentSummary?
            /// The other side's name, when the profile policy lets this account see it.
            var otherName: String?
            var state: RepaymentCardState
        }

        var id: UUID
        var content: Load<Content> = .loading
    }

    /// The lists the extension opens on.
    enum Tab: Hashable {
        case send, pending, debts
    }

    enum Screen {
        case signedOut
        /// The app's sign-in has lapsed; only the app renews it.
        case sessionExpired
        case expenses(Load<[SharedExpenseSummary]>)
        case pending(Load<[SharedExpenseSummary]>)
        case debts(Load<[Debt]>)
        case expense(ExpenseCard)
        case settle(SettleCard)
        case repayment(RepaymentCard)
    }

    /// The list on screen, nil on a screen that isn't one.
    var tab: Tab? {
        switch screen {
        case .expenses: .send
        case .pending: .pending
        case .debts: .debts
        default: nil
        }
    }

    private(set) var screen: Screen = .expenses(.loading)

    /// Called once an answer is saved, so the bubble can say what was answered.
    var didAnswer: ((SharedExpenseSummary, ExpenseBubbleStatus) -> Void)?
    /// Called once a repayment is recorded, so a bubble can tell the other person.
    var didSettle: ((UUID) -> Void)?

    private var expenseVisit = UUID()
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

    func show(_ tab: Tab) {
        switch tab {
        case .send: showExpenses()
        case .pending: showPending()
        case .debts: showDebts()
        }
    }

    func showPending() {
        guard let (account, backend) = start() else { return }
        screen = .pending(.loading)
        work?.cancel()
        work = Task {
            do {
                let expenses = try await backend.pendingExpenses(for: account.userId)
                guard !Task.isCancelled else { return }
                screen = .pending(.loaded(expenses))
            } catch {
                guard !Task.isCancelled else { return }
                screen = .pending(.failed)
            }
        }
    }

    func showDebts() {
        guard let (_, backend) = start() else { return }
        screen = .debts(.loading)
        work?.cancel()
        work = Task {
            do {
                let debts = try await backend.debts()
                guard !Task.isCancelled else { return }
                screen = .debts(.loaded(debts))
            } catch {
                guard !Task.isCancelled else { return }
                screen = .debts(.failed)
            }
        }
    }

    func showSettle(_ debt: Debt) {
        work?.cancel()
        screen = .settle(SettleCard(debt: debt))
    }

    /// Records the debt as paid, then lets the bubble know.
    func settle() {
        guard case .settle(var card) = screen, !card.isSaving, let (_, backend) = start() else { return }
        card.isSaving = true
        card.failed = false
        screen = .settle(card)
        let debt = card.debt
        let operationId = card.operationId
        Task {
            do {
                let id = try await backend.recordRepayment(of: debt, operationId: operationId)
                // Nothing is left to confirm; the list shows what is still owed.
                if case .settle(let current) = screen, current.operationId == operationId { showDebts() }
                didSettle?(id)
            } catch {
                guard case .settle(var failed) = screen, failed.operationId == operationId else { return }
                failed.isSaving = false
                failed.failed = true
                screen = .settle(failed)
            }
        }
    }

    func showRepayment(id: UUID) {
        guard let (account, backend) = start() else { return }
        screen = .repayment(RepaymentCard(id: id))
        work?.cancel()
        work = Task {
            do {
                let summary = try await backend.repayment(id: id)
                let name: String?
                if let summary {
                    name = await backend.displayName(of: summary.counterparty(of: account.userId))
                } else {
                    name = nil
                }
                guard !Task.isCancelled else { return }
                screen = .repayment(RepaymentCard(id: id, content: .loaded(.init(
                    summary: summary, otherName: name, state: .state(of: summary, for: account.userId)
                ))))
            } catch {
                guard !Task.isCancelled else { return }
                screen = .repayment(RepaymentCard(id: id, content: .failed))
            }
        }
    }

    func showExpense(id: UUID, fromList: Bool = false) {
        guard let (account, backend) = start() else { return }
        expenseVisit = UUID()
        screen = .expense(ExpenseCard(id: id, cameFromList: fromList))
        work?.cancel()
        work = Task { await loadCard(id: id, userId: account.userId, backend: backend) }
    }

    func reload() {
        switch screen {
        case .signedOut, .sessionExpired: showExpenses()
        case .expenses: showExpenses()
        case .pending: showPending()
        case .debts: showDebts()
        case .settle: settle()
        case .expense(let card): showExpense(id: card.id, fromList: card.cameFromList)
        case .repayment(let card): showRepayment(id: card.id)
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
        let visit = UUID()
        expenseVisit = visit
        Task {
            do {
                try await backend.respond(to: card.id, action: action)
                if let status = ExpenseBubbleStatus(answer: action), !card.cameFromList { didAnswer?(summary, status) }
                await loadCard(
                    id: card.id, userId: account.userId, backend: backend,
                    knownPayer: content.payerName.map { (id: summary.paidBy, name: $0) }
                )
            } catch {
                // Another device may have answered first, so read the expense again.
                let latest = try? await cardContent(
                    id: card.id, userId: account.userId, backend: backend,
                    knownPayer: content.payerName.map { (id: summary.paidBy, name: $0) }
                )
                // Opening or answering it again since then has newer information than this read.
                guard visit == expenseVisit, case .expense(var failed) = screen, failed.id == card.id else { return }
                if let latest { failed.content = .loaded(latest) }
                failed.isAnswering = false
                // An expense that no longer waits for an answer has nothing to try again.
                failed.answerFailed = latest.map { $0.state == .awaitingAnswer } ?? true
                screen = .expense(failed)
            }
        }
    }

    private func loadCard(
        id: UUID, userId: UUID, backend: ExpenseBackend, knownPayer: (id: UUID, name: String)? = nil
    ) async {
        do {
            let content = try await cardContent(id: id, userId: userId, backend: backend, knownPayer: knownPayer)
            // The answer may finish after the person has moved on to another screen.
            guard !Task.isCancelled, case .expense(let current) = screen, current.id == id else { return }
            screen = .expense(ExpenseCard(id: id, content: .loaded(content), cameFromList: current.cameFromList))
        } catch {
            guard !Task.isCancelled, case .expense(let current) = screen, current.id == id else { return }
            screen = .expense(ExpenseCard(id: id, content: .failed, cameFromList: current.cameFromList))
        }
    }

    private func cardContent(
        id: UUID, userId: UUID, backend: ExpenseBackend, knownPayer: (id: UUID, name: String)?
    ) async throws -> ExpenseCard.Content {
        let summary = try await backend.expense(id: id)
        let payer: String?
        if let summary, summary.paidBy != userId {
            if let knownPayer, knownPayer.id == summary.paidBy {
                payer = knownPayer.name
            } else {
                payer = await backend.displayName(of: summary.paidBy)
            }
        } else {
            payer = nil
        }
        return ExpenseCard.Content(
            summary: summary,
            payerName: payer,
            ownShareMinor: summary?.share(for: userId)?.amountMinor,
            state: .state(of: summary, for: userId)
        )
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
