import AuthenticationServices
import Supabase
import XCTest
@testable import Loam

/// Deletes and edits with Undo, against demo (local) storage.
@MainActor
final class UndoableChangeTests: LocalStorageTestCase {
    let me = TestUser.alice
    let partner = TestUser.bob

    override func setUp() async throws {
        try await super.setUp()
        ToastCenter.shared.expireCurrent()
    }

    private func savedExpense(id: UUID) async throws -> ExpenseRecord? {
        try await LocalExpenseRepository().fetchExpenses(ids: [id]).first
    }

    private func tapUndo() throws {
        let toast = try XCTUnwrap(ToastCenter.shared.current)
        XCTAssertEqual(toast.action?.title, "Undo")
        ToastCenter.shared.performAction(of: toast.id)
    }

    func testDeleteHidesTheExpenseAndDeletesItWhenTheToastEnds() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1250, currency: "PLN", category: .groceries, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        await store.deleteWithUndo(id: expense.id, userId: me)

        XCTAssertTrue(store.expenses.isEmpty)
        XCTAssertEqual(store.summary.totalMine.amountMinor, 0)
        let kept = try await savedExpense(id: expense.id)
        XCTAssertNotNil(kept, "Deleted before Undo ran out")

        ToastCenter.shared.expireCurrent()
        await store.settleStagedChanges()

        let deleted = try await savedExpense(id: expense.id)
        XCTAssertNil(deleted)
        XCTAssertTrue(store.expenses.isEmpty)
    }

    func testUndoingADeleteKeepsTheExpense() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1250, currency: "PLN", category: .groceries, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        await store.deleteWithUndo(id: expense.id, userId: me)
        try tapUndo()
        await store.settleStagedChanges()
        await store.refresh(userId: me)

        XCTAssertEqual(store.expenses.map(\.id), [expense.id])
        XCTAssertEqual(store.summary.totalMine.amountMinor, 1250)
        let kept = try await savedExpense(id: expense.id)
        XCTAssertNotNil(kept)
    }

    func testAnotherUndoableChangeSavesTheFirstOne() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .groceries, title: "First", note: nil, spentAt: Date(), userId: me)
        try await store.addPersonal(amountMinor: 2000, currency: "PLN", category: .groceries, title: "Second", note: nil, spentAt: Date(), userId: me)
        let first = try XCTUnwrap(store.expenses.first { $0.title == "First" })
        let second = try XCTUnwrap(store.expenses.first { $0.title == "Second" })

        await store.deleteWithUndo(id: first.id, userId: me)
        await store.deleteWithUndo(id: second.id, userId: me)
        try tapUndo()
        await store.settleStagedChanges()

        let firstSaved = try await savedExpense(id: first.id)
        let secondSaved = try await savedExpense(id: second.id)
        XCTAssertNil(firstSaved, "The replaced toast's delete never saved")
        XCTAssertNotNil(secondSaved)
        XCTAssertEqual(store.expenses.map(\.id), [second.id])
    }

    func testUndoingAnEditPutsTheOriginalBack() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.update(expenseId: expense.id, amountMinor: 1200, category: .dining, note: nil, spentAt: Date(), userId: me, splitMode: .equal, paidBy: me, partnerUserIds: [], undoable: true)
        XCTAssertEqual(store.expenses.first?.amountMinor, 1200)
        let unsaved = try await savedExpense(id: expense.id)
        XCTAssertEqual(unsaved?.amountMinor, 1000, "Saved before Undo ran out")

        try tapUndo()
        XCTAssertEqual(store.expenses.first?.amountMinor, 1000)
        await store.settleStagedChanges()
        let saved = try await savedExpense(id: expense.id)
        XCTAssertEqual(saved?.amountMinor, 1000)
    }

    func testUndoingASplitKeepsTheExpensePersonal() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.applySplit(to: expense.id, userId: me, splitMode: .equal, paidBy: me, partnerUserIds: [partner], undoable: true)
        XCTAssertEqual(store.expenses.first?.isShared, true)

        try tapUndo()
        await store.settleStagedChanges()
        await store.refresh(userId: me)
        XCTAssertEqual(store.expenses.first?.isShared, false)
    }

    func testAnotherEditSavesTheOneWaitingOnUndoFirst() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.update(expenseId: expense.id, amountMinor: 1200, category: .dining, title: "Lunch", note: nil, spentAt: Date(), userId: me, splitMode: .equal, paidBy: me, partnerUserIds: [], undoable: true)
        try await store.update(expenseId: expense.id, amountMinor: 1300, category: .dining, title: "Lunch", note: nil, spentAt: Date(), userId: me, splitMode: .equal, paidBy: me, partnerUserIds: [], undoable: true)
        ToastCenter.shared.expireCurrent()
        await store.settleStagedChanges()

        let saved = try await savedExpense(id: expense.id)
        XCTAssertEqual(saved?.amountMinor, 1300)
        XCTAssertEqual(saved?.title, "Lunch")
        XCTAssertNil(store.lastError)
    }
}

final class UserFacingErrorTests: XCTestCase {
    func testOfflineErrorsSayWhatToDo() {
        XCTAssertEqual(UserFacingError.message(for: URLError(.notConnectedToInternet)), UserFacingError.offline)
        XCTAssertEqual(UserFacingError.message(for: URLError(.networkConnectionLost)), UserFacingError.offline)
    }

    func testCancellationsShowNothing() {
        XCTAssertNil(UserFacingError.message(for: CancellationError()))
        XCTAssertNil(UserFacingError.message(for: URLError(.cancelled)))
    }

    func testSupabaseAuthErrorsGetAMessageInsteadOfRecursing() {
        XCTAssertNotNil(UserFacingError.message(for: AuthError.sessionMissing))
    }

    func testAppleSignInErrors() {
        XCTAssertNil(UserFacingError.message(for: ASAuthorizationError(.canceled)))
        XCTAssertEqual(UserFacingError.message(for: ASAuthorizationError(.failed)), "Sign in with Apple didn't finish. Try again.")
    }

    func testKnownBackendReasonsAreReworded() {
        XCTAssertEqual(UserFacingError.message(postgrestCode: "P0001", text: "Expense changed. Refresh and try again."), "This expense changed. Refresh and try again.")
        XCTAssertEqual(UserFacingError.message(postgrestCode: "P0001", text: "Not authenticated"), UserFacingError.sessionExpired)
    }

    func testUnknownBackendTextNeverReachesTheScreen() {
        XCTAssertEqual(UserFacingError.message(postgrestCode: "XX000", text: "duplicate key value violates constraint \"expense_pkey\""), UserFacingError.fallback)
        XCTAssertEqual(UserFacingError.message(postgrestCode: "42501", text: "new row violates row-level security policy"), "You don't have permission to do that.")
    }

    func testStatusCodesMapToShortSentences() {
        XCTAssertEqual(UserFacingError.message(status: 503), "Loam is having trouble right now. Try again shortly.")
        XCTAssertEqual(UserFacingError.message(status: 401), UserFacingError.sessionExpired)
    }

    func testLoamsOwnErrorsKeepTheirWording() {
        XCTAssertEqual(UserFacingError.message(for: BalanceRepositoryError.exceedsDebt), "That payment is larger than the confirmed debt.")
        XCTAssertEqual(UserFacingError.message(for: ExpenseRepositoryError.notFound), "This expense is no longer available.")
    }
}

@MainActor
final class UpdatingToastTests: XCTestCase {
    private let center = ToastCenter.shared

    override func setUp() async throws {
        center.expireCurrent()
        center.setUpdating(false)
    }

    override func tearDown() async throws {
        center.expireCurrent()
        center.setUpdating(false)
    }

    func testAnotherToastShowsOverItWithoutEndingIt() throws {
        center.setUpdating(true)
        XCTAssertEqual(center.visible?.message, "Updating your data…")

        center.show(.warning("Offline"))
        XCTAssertEqual(center.visible?.message, "Offline")

        center.expireCurrent()
        XCTAssertEqual(center.visible?.message, "Updating your data…")
    }

    func testEndingTheUpdateLeavesAnUndoToastInPlace() {
        var committed = false
        center.show(.undoable("Deleted", undo: {}, commit: { committed = true }))
        center.setUpdating(true)
        center.setUpdating(false)

        XCTAssertEqual(center.visible?.message, "Deleted")
        XCTAssertFalse(committed)
    }

    func testItCanBeSwipedAway() throws {
        center.setUpdating(true)

        center.dismiss(try XCTUnwrap(center.visible).id)

        XCTAssertNil(center.visible)
    }
}

@MainActor
final class ToastWindowTests: XCTestCase {
    func testOnlyTheShownToastTakesTouches() {
        let window = ToastWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let replaced = UUID(), shown = UUID()
        window.toastFrames = [
            replaced: CGRect(x: 0, y: 700, width: 400, height: 80),
            shown: CGRect(x: 0, y: 600, width: 400, height: 60),
        ]
        window.visibleToast = shown

        XCTAssertTrue(window.takesTouch(at: CGPoint(x: 200, y: 630)))
        XCTAssertFalse(window.takesTouch(at: CGPoint(x: 200, y: 750)))

        window.visibleToast = nil

        XCTAssertFalse(window.takesTouch(at: CGPoint(x: 200, y: 630)))
    }
}

@MainActor
final class ToastPlacementTests: XCTestCase {
    /// An iPhone screen without its safe areas.
    private let area = CGRect(x: 0, y: 59, width: 393, height: 759)

    func testItClearsTheTabBarWhenNoBarShows() {
        XCTAssertEqual(ToastPlacement.bottomPadding(in: area, above: nil), 64)
    }

    func testItSitsAboveTheAskLoamBar() {
        // 22 points of content centered in a 48-point bar that starts at 700.
        let bar = CGRect(x: 21, y: 713, width: 351, height: 22)
        XCTAssertEqual(area.maxY - ToastPlacement.bottomPadding(in: area, above: bar), 692)
    }

    func testABarBehindTheKeyboardDoesNotRaiseIt() {
        let aboveKeyboard = CGRect(x: 0, y: 59, width: 393, height: 423)
        let bar = CGRect(x: 21, y: 700, width: 351, height: 48)
        XCTAssertEqual(ToastPlacement.bottomPadding(in: aboveKeyboard, above: bar), 64)
    }

    func testABarNotLaidOutYetIsIgnored() {
        XCTAssertEqual(ToastPlacement.bottomPadding(in: area, above: .zero), 64)
    }

    func testAReplacedBarDoesNotClearTheNewOne() {
        let obstacle = ToastObstacle()
        let old = UUID(), new = UUID()
        let frame = CGRect(x: 21, y: 700, width: 351, height: 48)
        obstacle.report(.zero, from: old)
        obstacle.report(frame, from: new)

        obstacle.clear(from: old)
        XCTAssertEqual(obstacle.frame, frame)

        obstacle.clear(from: new)
        XCTAssertNil(obstacle.frame)
    }
}
