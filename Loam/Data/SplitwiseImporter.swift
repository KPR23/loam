import Foundation

/// Runs a Splitwise import in the background, so the person can leave the import screen and
/// keep using the app while it uploads. One import at a time.
@MainActor
final class SplitwiseImporter: ObservableObject {
    static let shared = SplitwiseImporter()

    struct Progress: Equatable {
        var done: Int
        var total: Int
        var step: String
    }

    @Published private(set) var progress: Progress?
    struct Outcome: Equatable {
        var message: String
        /// False when the import stopped early or some items didn't get through.
        var isComplete: Bool
    }

    /// The summary of the last import, shown until dismissed.
    @Published private(set) var finished: Outcome?

    var isRunning: Bool { progress != nil }

    func dismissResult() { finished = nil }

    /// A file and who its people are in Loam.
    struct Request {
        var export: SplitwiseImport.Export
        var meIndex: Int
        var me: UUID
        /// By column in the file.
        var targets: [Int: SplitwiseImport.Target]
        /// Friends with an account of their own, who have to accept what is shared with them.
        var accountIds: Set<UUID>
    }

    func start(_ request: Request, connectionStore: ConnectionStore, expenseStore: ExpenseStore, balanceStore: BalanceStore) {
        guard !isRunning else { return }
        finished = nil
        progress = Progress(done: 0, total: 0, step: String(localized: "Preparing"))
        Task {
            let outcome = await run(request, connectionStore: connectionStore)
            // An import outlives its screen, so the member may have signed out by now.
            await expenseStore.refreshUnlessSwitched(userId: request.me)
            if expenseStore.isOpen(for: request.me) { await balanceStore.refresh(userId: request.me) }
            progress = nil
            finished = outcome
            AppIconStore.shared.refreshSoon()
        }
    }

    private func run(_ request: Request, connectionStore: ConnectionStore) async -> Outcome {
        let (export, meIndex, me) = (request.export, request.meIndex, request.me)
        do {
            var mapping: [Int: UUID] = [:]
            for column in SplitwiseImport.involvedPeople(in: export, meIndex: meIndex) {
                switch request.targets[column] ?? .new {
                case .existing(let id): mapping[column] = id
                case .new: mapping[column] = try await connectionStore.createPlaceholder(name: export.people[column]).userId
                }
            }
            let plan = SplitwiseImport.plan(export, meIndex: meIndex, me: me, mapping: mapping, pendingUsers: request.accountIds)
            let expenses = ExpenseRepositoryFactory.make()

            progress = Progress(done: 0, total: 0, step: String(localized: "Checking what you already have"))
            var existing: [ExpenseRecord] = []
            let months = Set(plan.expenses.map { DatePeriod(from: $0.expense.spentAt).anchorDate })
            for month in months.sorted() {
                existing += try await expenses.fetchExpenses(for: me, in: DatePeriod(from: month))
            }
            let (fresh, duplicates) = SplitwiseImport.newExpenses(plan.expenses, existing: existing)

            enum Step { case expense(ExpenseRecord), payment(SplitwiseImport.PlannedPayment) }
            var steps: [(Date, Int, Step)] = fresh.map { ($0.expense.spentAt, $0.order, Step.expense($0.expense)) }
            steps += plan.payments.map { ($0.date, $0.order, Step.payment($0)) }
            // File order within a day: the server accepts a repayment only while the balance owes it.
            steps.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }

            let balances = BalanceRepositoryFactory.make()
            var created = 0, payments = 0, failedExpenses = 0, failedPayments = 0
            progress = Progress(done: 0, total: steps.count, step: String(localized: "Importing"))
            var lastTick = Date()
            for (index, (_, _, step)) in steps.enumerated() {
                switch step {
                case .expense(let expense):
                    do { try await expenses.create(expense); created += 1 } catch { failedExpenses += 1 }
                case .payment(let payment):
                    do {
                        try await balances.record(PendingRepayment(
                            operationId: payment.operationId, personId: payment.personId, isReceived: payment.isReceived,
                            amountMinor: payment.amountMinor, currencyCode: payment.currency, note: payment.note, paidAt: payment.date
                        ), userId: me)
                        payments += 1
                    } catch { failedPayments += 1 }
                }
                // A redraw per item is wasted work; about ten a second reads as continuous.
                if Date().timeIntervalSince(lastTick) > 0.1 || index + 1 == steps.count {
                    progress = Progress(done: index + 1, total: steps.count, step: String(localized: "Importing"))
                    lastTick = Date()
                }
            }

            var message = String(localized: "Imported \(created) expenses and \(payments) repayments.")
            if duplicates > 0 { message += " " + String(localized: "Skipped \(duplicates) you already had.") }
            if failedExpenses > 0 { message += " " + String(localized: "\(failedExpenses) expenses failed; import again to retry them.") }
            if failedPayments > 0 {
                message += " " + String(localized: "\(failedPayments) repayments couldn’t be recorded yet. Repayments with friends only work once they accept the expenses; import again afterwards.")
            }
            return Outcome(message: message, isComplete: failedExpenses == 0 && failedPayments == 0)
        } catch {
            return Outcome(message: String(localized: "Import stopped: \(UserFacingError.message(for: error) ?? UserFacingError.fallback) Nothing was lost; import again to continue."), isComplete: false)
        }
    }
}
