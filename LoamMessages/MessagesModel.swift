import Foundation
import Observation

@MainActor @Observable
final class MessagesModel {
    enum Route {
        case start, split, reminders
        case expense(UUID)
        case repayment(UUID)
        case reminder(PaymentReminder)
    }

    enum Screen {
        case signedOut, sessionExpired, locked, authenticationUnavailable, start, loading, failed
        case split([MessageFriend], UUID)
        case recovered(SharedExpenseSummary)
        case reminders([MessageBalance])
        case confirm(MessageBalance, changed: Bool)
        case reminder(MessageBalance?)
        case expense(SharedExpenseSummary?, payer: String?)
        case repayment(RepaymentSummary?, name: String?)
        case inserting, insertionFailed
    }

    enum Outgoing {
        case expense(UUID)
        case reminder(PaymentReminder)
    }

    private(set) var screen: Screen = .start
    private(set) var owner: UUID?
    private(set) var busy = false
    private(set) var writeFailed = false
    private(set) var expenseChanged = false
    private(set) var visit = UUID()
    private var unlocked = false
    private var route = Route.start
    private var read: Task<Void, Never>?
    private var outgoing: Outgoing?
    var expand: () -> Void = {}
    var insert: (Outgoing, UUID) -> Void = { _, _ in }
    var conversation: ConversationFriend?

    private var participants: [UUID] = []

    func open(_ route: Route, participants: [UUID]) {
        self.participants = participants
        unlocked = false
        owner = nil
        conversation = nil
        show(route)
    }

    private func prepareAccount() {
        owner = SignedInAccount.current?.userId
        let settings = owner.flatMap { MessagePreferences.read(for: $0) }
        UserDefaults.standard.register(defaults: [
            AppPreferences.defaultCurrencyKey: settings?.currency ?? AppPreferences.fallbackCurrencyCode,
            AppPreferences.timeZoneKey: settings?.timeZone ?? ""
        ])
        conversation = owner.flatMap { ConversationFriend(owner: $0, participants: participants) }
    }

    func unlock() {
        guard case .locked = screen, !busy else { return }
        busy = true
        let current = visit
        Task {
            let result = await LocalDeviceAuthenticator().authenticate(reason: String(localized: "Unlock Loam"))
            guard current == visit else { return }
            busy = false
            switch result {
            case .success:
                unlocked = true
                retry()
            case .unavailable:
                screen = .authenticationUnavailable
            case .failed:
                break
            }
        }
    }

    func close() {
        reset()
        participants = []
        owner = nil
        conversation = nil
        unlocked = false
        screen = .start
    }

    private func reset() {
        read?.cancel()
        visit = UUID()
        outgoing = nil
        screen = .loading
    }

    func show(_ route: Route, failedVersion: Int? = nil) {
        reset()
        busy = false
        expenseChanged = false
        writeFailed = false
        self.route = route
        // The two public actions need neither a keychain read nor a network client.
        if case .start = route {
            screen = .start
            return
        }
        expand()
        if owner == nil { prepareAccount() }
        guard let (user, backend) = account() else { return }
        let current = visit
        read = Task {
            let loaded: Screen
            do {
                switch route {
                case .start: return
                case .split:
                    let pending = PendingMessageSplit(owner: user, participants: participants)
                    if let id = pending.id(), let saved = try await backend.expense(id: id) {
                        guard current == visit else { return }
                        if saved.createdBy == user, !saved.isRefunded {
                            loaded = .recovered(saved)
                            break
                        }
                        pending.finish(id)
                    }
                    // A previous write may still be in flight. Reuse its create-only ID.
                    let friends = try await backend.friends()
                    let suggested = conversation?.suggestion(in: friends)
                    loaded = .split(friends.sorted { $0.id == suggested && $1.id != suggested }, pending.id() ?? UUID())
                case .reminders:
                    let balances = try await backend.receivables()
                    let people = balances.map { MessageFriend(id: $0.personId, name: $0.name) }
                    let suggested = conversation?.suggestion(in: people)
                    loaded = .reminders(balances.sorted {
                        if ($0.personId == suggested) != ($1.personId == suggested) { return $0.personId == suggested }
                        return ($0.name, $0.currency) < ($1.name, $1.currency)
                    })
                case .reminder(let reminder):
                    loaded = .reminder(try await backend.balances().first { reminder.matches(owner: user, balance: $0) })
                case .expense(let id):
                    let expense = try await backend.expense(id: id)
                    if let expense, expense.cardState(for: user) != .notForYou, !expense.isRefunded {
                        let payer = try await backend.payerName(for: expense, owner: user)
                        loaded = .expense(expense, payer: payer)
                    } else {
                        loaded = .expense(expense, payer: nil)
                    }
                case .repayment(let id):
                    let payment = try await backend.repayment(id: id)
                    let name: String?
                    if let payment {
                        name = await backend.displayName(of: payment.counterparty(of: user))
                    } else {
                        name = nil
                    }
                    loaded = .repayment(payment, name: name)
                }
            } catch {
                loaded = .failed
            }
            guard current == visit, account() != nil else { return }
            if let failedVersion, case .expense(let expense?, _) = loaded {
                expenseChanged = expense.version != failedVersion
                writeFailed = !expenseChanged && expense.cardState(for: user) == .awaitingAnswer
            }
            screen = loaded
        }
    }

    func retry() { show(route) }

    func choose(_ balance: MessageBalance) {
        guard case .reminders(let rows) = screen, rows.contains(balance), account() != nil else { return }
        screen = .confirm(balance, changed: false)
    }

    func remind() {
        guard case .confirm(let row, _) = screen, !busy, let (user, backend) = account() else { return }
        let current = visit
        busy = true
        read = Task {
            let balances = try? await backend.receivables()
            guard current == visit, account() != nil else { return }
            busy = false
            guard let balances else {
                screen = .failed
                return
            }
            guard let latest = balances.first(where: { $0.id == row.id }),
                  let reminder = PaymentReminder(owner: user, balance: latest) else {
                screen = .reminder(nil)
                return
            }
            guard latest == row else {
                screen = .confirm(latest, changed: true)
                return
            }
            stage(.reminder(reminder))
        }
    }

    var pendingSplit: PendingMessageSplit? {
        owner.map { PendingMessageSplit(owner: $0, participants: participants) }
    }

    func shareRecovered() {
        guard case .recovered(let saved) = screen, account() != nil else { return }
        stage(.expense(saved.id))
    }

    func startAnother() {
        guard case .recovered(let saved) = screen, account() != nil else { return }
        pendingSplit?.finish(saved.id)
        show(.split)
    }

    func save(_ split: MessageSplit, remember: UUID?) {
        guard case .split(let friends, let id) = screen, id == split.id, !busy,
              let (user, backend) = account(), split.paidBy == user else { return }
        pendingSplit?.begin(id)
        let current = visit
        busy = true
        writeFailed = false
        Task {
            do {
                let result = try await backend.create(split)
                guard current == visit, account() != nil else { return }
                busy = false
                if case .alreadySaved(let saved) = result {
                    screen = .recovered(saved)
                    return
                }
                if split.shares.count == 2 {
                    conversation?.remember(remember)
                } else if let suggestion = conversation?.suggestion(in: friends),
                          !split.shares.contains(where: { $0.userId == suggestion }) {
                    conversation?.remember(nil)
                }
                stage(.expense(split.id))
            } catch {
                guard current == visit, account() != nil else { return }
                busy = false
                writeFailed = true
            }
        }
    }

    private func stage(_ message: Outgoing) {
        outgoing = message
        screen = .inserting
        insert(message, visit)
    }

    func insertionFailed(visit: UUID) {
        if self.visit == visit { screen = .insertionFailed }
    }

    var hasSavedExpense: Bool {
        if case .expense = outgoing { return true }
        return false
    }

    func retryInsertion() {
        guard case .insertionFailed = screen, let outgoing, account() != nil else { return }
        stage(outgoing)
    }

    func answer(_ action: ExpenseShareResponseAction) {
        guard case .expense(let expense?, .some) = screen, !busy, let (user, backend) = account(),
              expense.cardState(for: user) == .awaitingAnswer else { return }
        let current = visit
        busy = true
        expenseChanged = false
        writeFailed = false
        Task {
            do {
                try await backend.respond(to: expense, action: action)
                guard current == visit else { return }
                retry()
            } catch {
                // Resolve the payer again too. An edit may have changed who is owed.
                guard current == visit else { return }
                show(route, failedVersion: expense.version)
            }
        }
    }

    private func account() -> (UUID, ExpenseBackend)? {
        guard let account = SignedInAccount.current, let backend = ExpenseBackend(account: account) else {
            screen = .signedOut
            return nil
        }
        guard !account.isExpired, account.userId == owner else {
            screen = .sessionExpired
            return nil
        }
        if !unlocked, MessagePreferences.read(for: account.userId)?.requiresUnlock != false {
            busy = false
            screen = .locked
            return nil
        }
        return (account.userId, backend)
    }
}
