import Foundation
import Supabase
import UIKit

/// Something the user did offline that still has to reach the server.
enum PendingChange: Codable, Hashable, Sendable {
    /// A new expense (with its rule when it repeats), or an edit to one the user created.
    case saveExpense(ExpenseRecord, isNew: Bool, rule: RecurringRuleRecord?)
    case deleteExpense(ExpenseRecord, recurringMode: RecurringDeletionMode?)
    /// The copy the answer was given on; the answer is not sent if the share changed since.
    case respondToShare(ExpenseRecord, action: ExpenseShareResponseAction)
    /// Toggle merchant-refund flag; carries the expense so offline lists can show the result.
    case markRefunded(ExpenseRecord, refunded: Bool)
    case repayment(PendingRepayment)

    /// The expense it is about, as it was when the change was made.
    var expense: ExpenseRecord? {
        switch self {
        case let .saveExpense(expense, _, _), let .deleteExpense(expense, _), let .respondToShare(expense, _), let .markRefunded(expense, _): expense
        case .repayment: nil
        }
    }

    var expenseId: UUID? { expense?.id }

    var title: String {
        switch self {
        case let .repayment(repayment): ExpenseName.trimmed(repayment.note) ?? String(localized: "Repayment")
        default: expense?.displayTitle ?? ""
        }
    }

    /// Writes it to the server, as it was made.
    func send(to expenses: any ExpenseRepository, _ balances: any BalanceRepository, userId: UUID) async throws {
        switch self {
        case let .saveExpense(expense, true, rule?): try await expenses.createRecurringExpense(expense, rule: rule)
        case let .saveExpense(expense, true, nil): try await expenses.create(expense)
        case let .saveExpense(expense, false, _): try await expenses.update(expense)
        case let .deleteExpense(expense, recurringMode):
            try await expenses.delete(id: expense.id)
            if let recurringMode { try await expenses.endRecurrence(of: expense, mode: recurringMode) }
        case let .respondToShare(expense, action): try await expenses.respondToShare(expenseId: expense.id, userId: userId, action: action)
        case let .markRefunded(expense, refunded): try await expenses.markRefunded(id: expense.id, refunded: refunded, expectedVersion: expense.version ?? 1)
        case let .repayment(repayment): try await balances.record(repayment, userId: userId)
        }
    }

    /// The same change, expecting the version an earlier one from this device produced.
    func expecting(version: Int?) -> PendingChange {
        guard let version, var expense else { return self }
        expense.version = version
        switch self {
        case let .saveExpense(_, isNew, rule): return .saveExpense(expense, isNew: isNew, rule: rule)
        case let .markRefunded(_, refunded): return .markRefunded(expense, refunded: refunded)
        case .deleteExpense, .respondToShare, .repayment: return self
        }
    }
}

struct PendingRepayment: Codable, Hashable, Sendable {
    /// Sent with the repayment, so a retry after a lost answer can't record it twice.
    var operationId = UUID()
    var personId: UUID
    /// The person paid the user, rather than the user paying them.
    var isReceived: Bool
    var amountMinor: Int
    var currencyCode: String
    var note: String?
    var paidAt: Date
    /// Set when it settles every balance with the person at once. Optional, so queues saved before
    /// this existed still load.
    var settlement: Settlement?
}

struct PendingChangeEntry: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var queuedAt = Date()
    var change: PendingChange
    /// When the server first failed it with an error worth retrying. Optional, so queues saved
    /// before this existed still load.
    var retryingSince: Date?
    /// Its send was cut off by iOS ending Loam, so the server may already have it as it was then.
    var wasInterrupted: Bool?
    /// The server may already have this change: a send was tried and no answer settled it.
    var mayHaveBeenSent: Bool?
    /// A refund and its undo can fold into a no-op. Older queues lack this hint.
    enum RefundState: String, Codable, Sendable { case refunded, notRefunded }
    var originalRefundState: RefundState?
    /// What the server certainly lacks even though a send was tried, for the history only: all of it, when the
    /// device never got through, or just the newest edit, when an earlier version of this may be there.
    enum Unsaved: String, Codable, Sendable { case everything, newestEdit }
    var unsaved: Unsaved?

    /// Whether the server may already have all of it.
    var mayBeSaved: Bool { unsaved == nil && (mayHaveBeenSent == true || wasInterrupted == true) }

    /// It now carries an edit the server can't have yet, unless that edit is being sent right now.
    mutating func tookInEdit(beingSent: Bool) {
        if beingSent {
            unsaved = nil
            mayHaveBeenSent = true
        } else if mayBeSaved {
            unsaved = .newestEdit
        }
        wasInterrupted = nil
    }
}

enum PendingChangeError: LocalizedError {
    case changedBeforeSync
    /// The expense was saved on its own: starting its repeat was over the Free limit.
    case repeatNotSaved

    var errorDescription: String? {
        switch self {
        case .changedBeforeSync: String(localized: "It changed before your answer was sent. Review it again.")
        case .repeatNotSaved: String(localized: "Loam Free includes 2 repeating expenses.")
        }
    }
}

extension PendingChange {
    /// Adds a change to the queue, folding it into an earlier one for the same expense so the
    /// server gets one final version. The entry being sent right now is left alone.
    /// `retrying` marks a change that was being sent and must go again: it came before anything
    /// queued for the same expense meanwhile, so it goes ahead of those rather than folding into them.
    /// `stillSending` marks one whose send is slow and left running.
    static func enqueue(_ change: PendingChange, into queue: [PendingChangeEntry], sending sendingId: UUID? = nil, retrying: Bool = false, stillSending: Bool = false) -> [PendingChangeEntry] {
        var queue = queue
        let mayHaveBeenSent: Bool? = retrying || stillSending ? true : nil
        if retrying, let expenseId = change.expenseId,
           let index = queue.firstIndex(where: { $0.id != sendingId && $0.change.expenseId == expenseId }) {
            queue.insert(PendingChangeEntry(change: change, mayHaveBeenSent: mayHaveBeenSent), at: index)
            return queue
        }
        let waitingSave = queue.lastIndex { entry in
            guard entry.id != sendingId, case let .saveExpense(old, _, _) = entry.change else { return false }
            return old.id == change.expenseId
        }
        let sendingSameExpense = queue.contains { $0.id == sendingId && $0.change.expenseId == change.expenseId && change.expenseId != nil }

        switch change {
        case let .saveExpense(expense, isNew, rule):
            if let index = waitingSave, case let .saveExpense(_, wasNew, earlierRule) = queue[index].change {
                queue[index].change = .saveExpense(expense, isNew: wasNew, rule: earlierRule ?? rule)
                queue[index].tookInEdit(beingSent: mayHaveBeenSent == true)
                return queue
            }
            // The create on its way to the server makes this an edit of it.
            queue.append(PendingChangeEntry(change: .saveExpense(expense, isNew: isNew && !sendingSameExpense, rule: sendingSameExpense ? nil : rule), mayHaveBeenSent: mayHaveBeenSent))
        case let .deleteExpense(expense, _):
            if let index = waitingSave, case let .saveExpense(_, wasNew, _) = queue[index].change {
                let entry = queue[index]
                // The create may have landed, with its rule. Send it again (a repeat is harmless),
                // so the delete behind it has something certain to remove.
                if wasNew && !sendingSameExpense && (entry.mayHaveBeenSent == true || entry.wasInterrupted == true) {
                    queue.removeAll { $0.id != sendingId && $0.id != entry.id && $0.change.expenseId == expense.id }
                    queue.append(PendingChangeEntry(change: change))
                    return queue
                }
                queue.remove(at: index)
                // Never reached the server, so there is nothing to delete there —
                // also drop refunds queued after the create, or sync would 404.
                if wasNew && !sendingSameExpense {
                    queue.removeAll { $0.id != sendingId && $0.change.expenseId == expense.id }
                    return queue
                }
            }
            queue.removeAll { $0.id != sendingId && $0.change.expenseId == expense.id }
            queue.append(PendingChangeEntry(change: change))
        case let .respondToShare(expense, _):
            queue.removeAll { entry in
                guard entry.id != sendingId, case let .respondToShare(old, _) = entry.change else { return false }
                return old.id == expense.id
            }
            queue.append(PendingChangeEntry(change: change, mayHaveBeenSent: mayHaveBeenSent))
        case let .markRefunded(expense, refunded):
            // Keep mark_expense_refunded as its own step after any waiting save, so the
            // save payload never has to carry refunded_at (edits are blocked while refunded).
            var refund = PendingChangeEntry(change: change, mayHaveBeenSent: mayHaveBeenSent)
            refund.originalRefundState = refunded ? .notRefunded : .refunded
            queue.removeAll { entry in
                guard entry.id != sendingId, case let .markRefunded(old, _) = entry.change, old.id == expense.id else { return false }
                refund.originalRefundState = entry.originalRefundState
                if entry.mayHaveBeenSent == true || entry.wasInterrupted == true { refund.mayHaveBeenSent = true }
                refund.unsaved = entry.unsaved
                return true
            }
            queue.append(refund)
        case .repayment:
            queue.append(PendingChangeEntry(change: change))
        }
        return queue
    }

    /// Shows queued changes on top of the server's (or the saved) list, so nothing done offline
    /// disappears before it syncs. Applying a change twice gives the same list. Lists that hold
    /// only expenses opened elsewhere pass `addsMissing: false`, so they only update their own.
    static func apply(_ changes: [PendingChange], to expenses: [ExpenseRecord], userId: UUID, period: DatePeriod?, addsMissing: Bool = true) -> [ExpenseRecord] {
        guard !changes.isEmpty else { return expenses }
        var expenses = expenses
        for change in changes {
            switch change {
            case let .saveExpense(expense, _, _):
                let index = expenses.firstIndex { $0.id == expense.id }
                let belongs = period?.contains(expense.spentAt) ?? true
                switch (index, belongs) {
                case let (index?, true): expenses[index] = expense
                case let (index?, false): expenses.remove(at: index)
                case (nil, true): if addsMissing { expenses.append(expense) }
                case (nil, false): break
                }
            case let .deleteExpense(expense, _):
                expenses.removeAll { $0.id == expense.id }
            case let .respondToShare(expense, action):
                guard let index = expenses.firstIndex(where: { $0.id == expense.id }),
                      let shareIndex = expenses[index].shares.firstIndex(where: { $0.userId == userId }),
                      // The screen marks a share declined before the answer is queued.
                      expenses[index].shares[shareIndex].status == .pending
                        || (action == .reject && expenses[index].shares[shareIndex].status == .rejected) else { continue }
                if action == .reject {
                    // Rejected shares leave the list, as they do on the server.
                    expenses.remove(at: index)
                } else {
                    expenses[index].shares[shareIndex].status = .accepted
                    expenses[index].shares[shareIndex].respondedAt = Date()
                }
            case let .markRefunded(expense, refunded):
                guard let index = expenses.firstIndex(where: { $0.id == expense.id }) else {
                    if addsMissing, period?.contains(expense.spentAt) ?? true {
                        var copy = expense
                        copy.refundedAt = refunded ? (expense.refundedAt ?? Date()) : nil
                        expenses.append(copy)
                    }
                    continue
                }
                expenses[index].refundedAt = refunded ? (expenses[index].refundedAt ?? Date()) : nil
            case .repayment:
                continue
            }
        }
        return expenses.sorted { lhs, rhs in
            lhs.spentAt != rhs.spentAt ? lhs.spentAt > rhs.spentAt : lhs.createdAt > rhs.createdAt
        }
    }

    /// A short line for the toast when a change couldn't be synced and was dropped.
    static func failureMessage(for change: PendingChange, error: Error) -> String {
        if case .repeatNotSaved = error as? PendingChangeError {
            return String(localized: "\u{201C}\(change.title)\u{201D} was saved without repeating. Loam Free includes 2 repeating expenses.")
        }
        let reason: String
        if isConflict(error) {
            reason = String(localized: "It changed on another device.")
        } else if error.localizedDescription.localizedCaseInsensitiveContains("not found") {
            reason = String(localized: "It was deleted.")
        } else {
            reason = UserFacingError.message(for: error) ?? UserFacingError.fallback
        }
        return String(localized: "\u{201C}\(change.title)\u{201D} couldn't sync. \(reason)")
    }

    /// The server rejects a save whose expected version is out of date.
    static func isConflict(_ error: Error) -> Bool {
        if (error as? ExpenseRepositoryError) == .conflict { return true }
        return error.localizedDescription.localizedCaseInsensitiveContains("changed. Refresh")
    }
}

extension ExpenseRecord {
    /// Same amounts, details and split, whatever the version or timestamps.
    func hasSameContent(as other: ExpenseRecord) -> Bool {
        amountMinor == other.amountMinor
            && currency.uppercased() == other.currency.uppercased()
            && spendCategory == other.spendCategory
            && (title ?? "") == (other.title ?? "")
            && (merchant ?? "") == (other.merchant ?? "")
            && (note ?? "") == (other.note ?? "")
            && location == other.location
            && AppPreferences.calendar.isDate(spentAt, inSameDayAs: other.spentAt)
            && paidBy == other.paidBy
            && isRefunded == other.isRefunded
            && shareAmounts == other.shareAmounts
            // The server ignores client item IDs and inserts new ones, so a lost
            // response retries with the same content under different IDs.
            && items.elementsEqual(other.items) {
                $0.name == $1.name && $0.amountMinor == $1.amountMinor
                    && $0.assigneeIds == $1.assigneeIds && $0.quantity == $1.quantity
                    && $0.source == $1.source
            }
    }
}

/// Keeps changes made offline on the device and sends them, in order, once there's a connection.
@MainActor
final class OfflineSync: ObservableObject {
    static let shared = OfflineSync()

    @Published private(set) var changes: [PendingChangeEntry] = []
    /// Each new notice is shown as a toast.
    @Published var notice: OfflineNotice? {
        didSet { if let notice { ToastCenter.shared.show(notice.toast) } }
    }
    @Published private(set) var isSyncing = false

    /// Replaced in tests.
    var isOnline: @MainActor () -> Bool = { Connectivity.shared.isOnline }
    /// Demo storage lives on the device already, so it never queues.
    var isEnabled: () -> Bool = { !ExpenseRepositoryFactory.usesLocalStorage }
    var makeExpenseRepository: () -> any ExpenseRepository = { ExpenseRepositoryFactory.make() }
    var makeBalanceRepository: () -> any BalanceRepository = { BalanceRepositoryFactory.make() }
    /// Whether Loam is on screen, where a toast can tell the person about a failed change.
    var isActive: @MainActor () -> Bool = { UIApplication.shared.applicationState != .background }

    private var userId: UUID?
    private var sendingEntry: PendingChangeEntry?
    private var sendingId: UUID? { sendingEntry?.id }
    /// Changes being sent right now, outside the queue. Each is also written to the device
    /// (`inFlightKey`), so one cut off by iOS ending the app is sent again on the next launch.
    @Published private var inFlight: [UUID: (userId: UUID, entry: PendingChangeEntry)] = [:]
    /// How far the queued change being sent got, which tells what a failure means for it. A write the server
    /// refused counts as not written.
    private enum SendProgress { case notWritten, writing, written }
    private var sendProgress = SendProgress.notWritten
    private var flushTask: Task<Int, Never>?
    /// Accounts signed out in this launch; their late saves must not make them current again.
    private var signedOutIds: Set<UUID> = []
    /// The version the server gave each expense this device saved, so a queued edit
    /// that follows another one expects the version the first edit produced.
    private var savedVersions: [UUID: Int] = [:]

    var pendingExpenseIds: Set<UUID> { Set(changes.compactMap(\.change.expenseId)) }

    /// Read-only, so rendering a history never loads or switches the active account's queue.
    func historyWrites(for expenseId: UUID, userId: UUID, staged: ExpenseRecord?) -> ExpenseHistoryWrites {
        let sending = inFlight.values.filter { $0.userId == userId && $0.entry.change.expenseId == expenseId }.map(\.entry)
        var queued = self.userId == userId ? changes.filter { $0.change.expenseId == expenseId } : []
        // Use the flags from before this attempt marked the entry as possibly delivered.
        if let sendingEntry, queued.first?.id == sendingEntry.id { queued[0] = sendingEntry }
        return ExpenseHistoryWrites(queued: queued, sending: sending, sendingId: sendingId, staged: staged)
    }

    func pendingChanges(for userId: UUID) -> [PendingChange] {
        load(userId)
        return changes.map(\.change)
    }

    /// True when a change has to wait on the device: there's no connection, or an earlier
    /// change to the same expense is still waiting, so both reach the server in order.
    func shouldQueue(_ change: PendingChange, userId: UUID) -> Bool {
        guard isEnabled() else { return false }
        load(userId)
        if !isOnline() { return true }
        guard let expenseId = change.expenseId else { return false }
        return changes.contains { $0.change.expenseId == expenseId }
    }

    /// Sends a change now, keeping a copy on the device until the server answers, and asks iOS
    /// for time to finish when Loam leaves the screen. If iOS ends the app before the answer
    /// arrives, the next launch queues the copy and sends it again; the expense's own id and the
    /// repayment's operation id keep that second attempt from saving anything twice.
    func perform<Value>(_ change: PendingChange, userId: UUID, send: () async throws -> Value) async throws -> Value {
        // A late save for an account that is no longer signed in must not switch the queue to it.
        guard isEnabled(), self.userId == userId || (self.userId == nil && !signedOutIds.contains(userId)) else { return try await send() }
        load(userId)
        let entry = PendingChangeEntry(change: change)
        inFlight[entry.id] = (userId, entry)
        persistInFlight(userId)
        defer {
            if inFlight.removeValue(forKey: entry.id) != nil { persistInFlight(userId) }
        }
        do {
            return try await BackgroundTime.run("Save change") { try await send() }
        } catch {
            // The screen that started it shows the error, but not while Loam is in the background.
            // One worth retrying is queued by the caller (`retrying: true`), and one already queued
            // (a slow create) is retried from the queue, so neither is a failure yet.
            if !isActive(), !Self.shouldRetryLater(error), inFlight[entry.id] != nil {
                let reason = UserFacingError.message(for: error) ?? UserFacingError.fallback
                await SyncNotifier.shared.postFailure(String(localized: "\u{201C}\(change.title)\u{201D} wasn't saved. \(reason)"), userId: userId)
            }
            throw error
        }
    }

    /// `announce` shows the "saved on this device" toast; it stays quiet when the change only
    /// waits its turn behind another one while online.
    /// `retrying` is for a change whose send just failed with an error worth retrying.
    func enqueue(_ change: PendingChange, userId: UUID, announce: Bool = true, retrying: Bool = false, stillSending: Bool = false) {
        // A late change for a signed-out account waits in that account's queue, without showing it here.
        if self.userId != userId, self.userId != nil || signedOutIds.contains(userId) {
            let saved = OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.pendingChangesKey, userId: userId) ?? []
            OfflineCache.save(PendingChange.enqueue(change, into: saved, retrying: retrying, stillSending: stillSending), key: OfflineCache.pendingChangesKey, userId: userId)
            return
        }
        load(userId)
        changes = PendingChange.enqueue(change, into: changes, sending: sendingId, retrying: retrying, stillSending: stillSending)
        persist(userId)
        // The queued copy now stands in for one still being sent, so a relaunch sends it once.
        let covered = inFlight.filter { $0.value.userId == userId && $0.value.entry.change == change }.keys
        if !covered.isEmpty {
            covered.forEach { inFlight[$0] = nil }
            persistInFlight(userId)
        }
        if announce {
            if isOnline() {
                // Online, so the server had a hiccup: try again soon rather than waiting for a reconnect.
                notice = .willRetry
                scheduleRetry(userId: userId)
            } else {
                notice = .savedOffline
            }
        }
    }

    private var retryTask: Task<Void, Never>?

    private func scheduleRetry(userId: UUID) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.userId == userId else { return }
            await self.flush(userId: userId)
        }
    }

    /// Sends waiting changes in order and returns how many reached the server. Stops at the
    /// first one that can't connect; drops one the server refuses and says so.
    @discardableResult
    func flush(userId: UUID) async -> Int {
        // A second caller waits for the sync already running, so it sees the saved result.
        if let running = flushTask { return await running.value }
        // Its own task, so a screen closing mid-sync doesn't cancel the requests.
        let task = Task { await BackgroundTime.run("Sync changes") { await self.performFlush(userId: userId) } }
        flushTask = task
        let synced = await task.value
        flushTask = nil
        return synced
    }

    /// An account switch or sign-out stops using the previous account's queue.
    func reset() {
        if let userId { signedOutIds.insert(userId) }
        retryTask?.cancel()
        userId = nil
        changes = []
        savedVersions = [:]
        notice = nil
        SyncNotifier.shared.clearWaitingReminder()
    }

    private func performFlush(userId: UUID) async -> Int {
        guard isEnabled(), isOnline(), !isSyncing else { return 0 }
        load(userId)
        guard !changes.isEmpty else { return 0 }
        isSyncing = true
        defer {
            isSyncing = false
            sendingEntry = nil
            // Once everything is sent, later edits start from the version the screens loaded.
            if changes.isEmpty { savedVersions = [:] }
        }

        var synced = 0
        var failures: [String] = []
        // The demo can start mid-send, and the rest must not go to its storage.
        while isEnabled(), self.userId == userId, let entry = changes.first {
            sendingEntry = entry
            // Saved before the send: iOS can end the app after the server got it and before it answers.
            changes[0].mayHaveBeenSent = true
            changes[0].unsaved = nil
            sendProgress = .notWritten
            persist(userId)
            do {
                try await send(entry, userId: userId)
                synced += 1
                // The queue no longer covers it, so the saved month has to, until a reload succeeds.
                // An answer waits for that reload: the server may have settled it another way.
                if case .respondToShare = entry.change {} else { OfflineSnapshot.apply(entry.change, userId: userId) }
            } catch {
                if Self.shouldRetryLater(error), !hasRetriedTooLong(entry, after: error) {
                    postpone(entry, after: error, userId: userId)
                    break
                }
                failures.append(PendingChange.failureMessage(for: entry.change, error: error))
                LoamErrorCapture.capture("offline.sync_failed")
            }
            guard self.userId == userId else { break }
            changes.removeAll { $0.id == entry.id }
            persist(userId)
        }

        await announce(synced: synced, failures: failures, userId: userId)
        return synced
    }

    /// Waiting on a connection or a session is fine for any time; a server that keeps
    /// failing the change isn't. Losing the connection starts the count again.
    private func postpone(_ entry: PendingChangeEntry, after error: Error, userId: UUID) {
        guard changes.first?.id == entry.id else { return }
        if Self.isServerFailure(error) {
            changes[0].retryingSince = entry.retryingSince ?? Date()
        } else if Connectivity.isOfflineError(error) {
            changes[0].retryingSince = nil
        }
        if sendProgress == .notWritten || (sendProgress == .writing && Connectivity.neverReachedServer(error)) {
            changes[0].unsaved = entry.mayBeSaved ? nil : entry.unsaved ?? .everything
        }
        persist(userId)
    }

    private func announce(synced: Int, failures: [String], userId: UUID) async {
        if let first = failures.first {
            let message = failures.count == 1 ? first : String(localized: "\(failures.count) offline changes couldn't sync. \(first)")
            notice = .failed(message)
            // A toast is missed while Loam is in the background.
            if !isActive() { await SyncNotifier.shared.postFailure(message, userId: userId) }
        } else if synced > 0 {
            notice = .synced(synced)
        }
    }

    /// Sends a queued change. The server may have moved on since it was made, or already have it.
    private func send(_ entry: PendingChangeEntry, userId: UUID) async throws {
        let expenses = makeExpenseRepository()
        let change = entry.change.expecting(version: entry.change.expenseId.flatMap { savedVersions[$0] })
        if case let .respondToShare(expense, _) = change {
            // Deleted, or answered on another device: nothing left to answer.
            guard let current = try await expenses.fetchExpenses(ids: [expense.id]).first,
                  let share = current.shareRecord(for: userId), share.status == .pending else { return }
            // An answer covers the amount it was given for, never a changed one.
            guard share.amountMinor == expense.shareRecord(for: userId)?.amountMinor,
                  current.currency.uppercased() == expense.currency.uppercased() else { throw PendingChangeError.changedBeforeSync }
        }
        do {
            sendProgress = .writing
            try await change.send(to: expenses, makeBalanceRepository(), userId: userId)
            sendProgress = .written
        } catch let error as PostgrestError where error.code == "23505" && change.expenseId == nil {
            // Another attempt with the same operation id saved the repayment at the same moment.
            return
        } catch let error as PostgrestError where error.message.hasPrefix("The free plan includes") {
            guard case let .saveExpense(expense, true, .some) = change else { throw error }
            // The rule was refused with its expense; keep the expense.
            var single = expense
            single.recurringId = nil
            try await expenses.create(single)
            OfflineSnapshot.apply(.saveExpense(single, isNew: true, rule: nil), userId: userId)
            throw PendingChangeError.repeatNotSaved
        } catch where PendingChange.isConflict(error) {
            sendProgress = .notWritten
            guard let expenseId = change.expenseId,
                  let current = try await expenses.fetchExpenses(ids: [expenseId]).first else { throw error }
            switch Self.resolve(change, against: current, userId: userId, wasInterrupted: entry.wasInterrupted == true) {
            case .alreadySaved:
                savedVersions[expenseId] = current.version
                return
            case let .resend(edited):
                sendProgress = .writing
                try await expenses.update(edited)
                sendProgress = .written
            case .refused: throw error
            }
        }
        switch change {
        case let .saveExpense(expense, _, _), let .markRefunded(expense, _):
            savedVersions[expense.id] = try await expenses.fetchExpenses(ids: [expense.id]).first?.version
        case let .deleteExpense(expense, _): savedVersions[expense.id] = nil
        case .respondToShare, .repayment: break
        }
    }

    private enum ConflictResolution {
        case alreadySaved
        case resend(ExpenseRecord)
        case refused
    }

    /// A conflict can come from an earlier attempt whose answer was lost.
    private static func resolve(_ change: PendingChange, against current: ExpenseRecord, userId: UUID, wasInterrupted: Bool) -> ConflictResolution {
        switch change {
        case .saveExpense(var expense, true, _):
            guard current.createdBy == userId else { return .refused }
            // A create cut off by iOS reached the server; anything changed since is newer than it.
            if wasInterrupted || current.hasSameContent(as: expense) { return .alreadySaved }
            // An edit made while the first attempt's answer was lost rides on this create.
            expense.version = current.version
            return .resend(expense)
        case let .saveExpense(expense, false, _): return current.hasSameContent(as: expense) ? .alreadySaved : .refused
        case let .markRefunded(_, refunded): return current.isRefunded == refunded ? .alreadySaved : .refused
        case .deleteExpense, .respondToShare, .repayment: return .refused
        }
    }

    enum Delivery {
        case sent
        /// On the device until there's a connection.
        case kept
        /// Behind an earlier change to the same expense, so both reach the server in order.
        case behindEarlier
        /// Kept on the device while the slow send goes on; the queued copy finds the expense there, or sends it.
        case slow
    }

    /// Sends a change, or keeps it on the device when it can't go now. Throws when the server refused it.
    func submit(_ change: PendingChange, userId: UUID, failureEvent: String, timeout: Duration? = nil) async throws -> Delivery {
        if shouldQueue(change, userId: userId) {
            let offline = !isOnline()
            enqueue(change, userId: userId, announce: offline)
            return offline ? .kept : .behindEarlier
        }
        // Kept on the device while it's sent, so leaving Loam mid-save can't lose it.
        let send = { [self] in
            try await perform(change, userId: userId) {
                try await LoamErrorCapture.withCapture(failureEvent) {
                    try await change.send(to: makeExpenseRepository(), makeBalanceRepository(), userId: userId)
                }
            }
        }
        guard isEnabled() else {
            try await send()
            return .sent
        }
        do {
            guard try await Self.finishes(send, within: timeout) else {
                enqueue(change, userId: userId, stillSending: true)
                return .slow
            }
            OfflineSnapshot.apply(change, userId: userId)
            return .sent
        } catch where Self.shouldRetryLater(error) {
            enqueue(change, userId: userId, retrying: true)
            if Connectivity.neverReachedServer(error), self.userId == userId,
               let index = changes.lastIndex(where: { $0.change == change }) {
                changes[index].unsaved = .everything
                persist(userId)
            }
            return .kept
        }
    }

    /// False when `work` is still running after `timeout`; it is left to finish on its own.
    private static func finishes(_ work: @escaping () async throws -> Void, within timeout: Duration?) async throws -> Bool {
        guard let timeout else {
            try await work()
            return true
        }
        let race = TimeoutRace()
        return try await withCheckedThrowingContinuation { continuation in
            race.continuation = continuation
            Task {
                do {
                    try await work()
                    race.finish(.success(true))
                } catch {
                    race.finish(.failure(error))
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                race.finish(.success(false))
            }
        }
    }

    /// Resumes its continuation once, for whichever of the work or the timer ends first.
    @MainActor
    private final class TimeoutRace {
        var continuation: CheckedContinuation<Bool, Error>?

        func finish(_ result: Result<Bool, Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    /// Lost connections, cancelled requests, an expired session and a server that is briefly
    /// down or busy keep the change for the next try. Only a real refusal drops it.
    static func shouldRetryLater(_ error: Error) -> Bool {
        if Connectivity.isOfflineError(error) || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return true
        }
        if let error = error as? HTTPError {
            let status = error.response.statusCode
            return status == 401 || status == 408 || status == 429 || status >= 500
        }
        if error is AuthError { return true }
        if let error = error as? PostgrestError {
            // No code: a gateway or rate limit answered, not the database.
            guard let code = error.code else { return true }
            // PGRST0xx: the API can't reach the database; PGRST3xx: the session's token;
            // 08, 53, 57: connection, resources, shutdown or timeout;
            // 40001 and 40P01: a clash with another write that succeeds on a retry.
            return code.hasPrefix("PGRST0") || code.hasPrefix("PGRST3")
                || ["08", "53", "57"].contains(String(code.prefix(2))) || code == "40001" || code == "40P01"
        }
        return false
    }

    /// How long the server may keep failing a change before it is dropped with a message,
    /// so one change can't hold up everything behind it for good.
    static let retryLimit: TimeInterval = 24 * 60 * 60

    /// The server answered, or failed to, rather than the connection, the session or a cancellation.
    private static func isServerFailure(_ error: Error) -> Bool {
        if Connectivity.isOfflineError(error) || error is CancellationError || error is AuthError { return false }
        if let error = error as? URLError { return error.code != .cancelled }
        if let status = (error as? HTTPError)?.response.statusCode { return status != 401 }
        if let code = (error as? PostgrestError)?.code { return !code.hasPrefix("PGRST3") }
        return true
    }

    private func hasRetriedTooLong(_ entry: PendingChangeEntry, after error: Error) -> Bool {
        guard Self.isServerFailure(error), let since = entry.retryingSince else { return false }
        return Date().timeIntervalSince(since) > Self.retryLimit
    }

    /// Changes still on the device: queued, or being sent right now.
    func waitingCount(for userId: UUID) -> Int {
        load(userId)
        return changes.count + inFlight.values.filter { $0.userId == userId }.count
    }

    private func load(_ userId: UUID) {
        guard self.userId != userId else { return }
        self.userId = userId
        signedOutIds.remove(userId)
        savedVersions = [:]
        changes = OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.pendingChangesKey, userId: userId) ?? []
        recoverInterruptedSends(userId)
    }

    /// Changes whose send was cut off, by iOS ending Loam or a crash, join the queue in the order
    /// they were made. Ones still being sent in this launch are left to finish.
    private func recoverInterruptedSends(_ userId: UUID) {
        let running = Set(inFlight.values.filter { $0.userId == userId }.map(\.entry.id))
        let saved = OfflineCache.load([PendingChangeEntry].self, key: OfflineCache.inFlightKey, userId: userId) ?? []
        let queued = Set(changes.map(\.change))
        let interrupted = saved.filter { !running.contains($0.id) && !queued.contains($0.change) }.map { entry in
            var entry = entry
            entry.wasInterrupted = true
            return entry
        }
        guard !saved.isEmpty else { return }
        // They went straight to the server, so nothing queued for the same expense came first.
        changes = interrupted + changes
        persist(userId)
        persistInFlight(userId)
    }

    private func persistInFlight(_ userId: UUID) {
        let entries = inFlight.values.filter { $0.userId == userId }.map(\.entry).sorted { $0.queuedAt < $1.queuedAt }
        if entries.isEmpty {
            OfflineCache.remove(key: OfflineCache.inFlightKey, userId: userId)
        } else {
            OfflineCache.save(entries, key: OfflineCache.inFlightKey, userId: userId)
        }
    }

    private func persist(_ userId: UUID) {
        if changes.isEmpty {
            OfflineCache.remove(key: OfflineCache.pendingChangesKey, userId: userId)
            // Nothing is waiting any more, so a "not synced yet" reminder would be wrong.
            if !inFlight.values.contains(where: { $0.userId == userId }) { SyncNotifier.shared.clearWaitingReminder() }
        } else {
            OfflineCache.save(changes, key: OfflineCache.pendingChangesKey, userId: userId)
        }
    }
}
