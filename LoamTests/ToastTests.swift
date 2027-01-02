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

        try await store.update(expenseId: expense.id, amountMinor: 1200, category: .dining, note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [], undoable: true)
        XCTAssertEqual(store.expenses.first?.amountMinor, 1200)
        XCTAssertTrue(store.historyWrites(for: expense.id, userId: me).previews.isEmpty, "A personal edit has no history row")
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

        try await store.applySplit(to: expense.id, userId: me, paidBy: me, partnerUserIds: [partner], undoable: true)
        XCTAssertEqual(store.expenses.first?.isShared, true)
        XCTAssertEqual(store.historyWrites(for: expense.id, userId: me).previews.map(\.kind), [.edited])

        try tapUndo()
        XCTAssertTrue(store.historyWrites(for: expense.id, userId: me).previews.isEmpty)
        await store.settleStagedChanges()
        await store.refresh(userId: me)
        XCTAssertEqual(store.expenses.first?.isShared, false)
    }

    func testSplitPreviewIsReplacedByOneSavedHistoryRow() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, category: .dining, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)
        let activity = ActivityStore()
        let revision = store.historyRevision

        try await store.applySplit(to: expense.id, userId: me, paidBy: me, partnerUserIds: [partner], undoable: true)
        XCTAssertEqual(store.historyWrites(for: expense.id, userId: me).previews.map(\.kind), [.edited])
        let before = try await activity.history(forExpense: expense.id, userId: me)
        XCTAssertTrue(before.isEmpty)

        await store.settleStagedChanges()
        XCTAssertGreaterThan(store.historyRevision, revision)
        XCTAssertTrue(store.historyWrites(for: expense.id, userId: me).previews.isEmpty)
        let after = try await activity.history(forExpense: expense.id, userId: me)
        XCTAssertEqual(after.map(\.kind), [.edited])
    }

    func testHistoryFoldsOfflineEditsAndHidesAmbiguousSends() {
        let shared = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        var edited = shared
        edited.title = "Dinner"
        let create = PendingChangeEntry(change: .saveExpense(shared, isNew: true, rule: nil))
        let folded = ExpenseHistoryWrites(queued: [create], staged: edited)
        XCTAssertEqual(folded.previews.map(\.kind), [.shared])
        let edit = PendingChangeEntry(change: .saveExpense(edited, isNew: false, rule: nil))
        let sending = ExpenseHistoryWrites(sending: [edit], staged: edited)
        XCTAssertTrue(sending.isSending)
        XCTAssertEqual(sending.previews.map(\.kind), [.edited])
        let retry = PendingChange.enqueue(edit.change, into: [], retrying: true)
        let waiting = ExpenseHistoryWrites(queued: retry)
        XCTAssertTrue(waiting.previews.isEmpty)
        XCTAssertNotEqual(waiting, ExpenseHistoryWrites(), "Draining a retry still has to reload history")
    }

    func testASentChangeStaysInTheHistoryUntilItLoads() {
        let expense = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        let edit = PendingChangeEntry(change: .saveExpense(expense, isNew: false, rule: nil))
        var shown = ExpenseHistoryWrites(staged: expense)
        shown.follow(ExpenseHistoryWrites())
        XCTAssertTrue(shown.previews.isEmpty, "Undo removes the row at once")

        shown.follow(ExpenseHistoryWrites(sending: [edit]))
        shown.follow(ExpenseHistoryWrites())
        XCTAssertEqual(shown.previews.map(\.kind), [.edited], "Saved, but the history that lists it hasn't loaded")
        // Nor after the next attempt to load it.
        shown.follow(ExpenseHistoryWrites())
        XCTAssertEqual(shown.previews.map(\.kind), [.edited])
    }

    func testAnEditAfterAnUnansweredSendShowsInTheHistory() {
        var expense = sharedExpense(1000, shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500),
            ExpenseShareRecord(userId: partner, amountMinor: 500)
        ])
        let unanswered = PendingChange.enqueue(.saveExpense(expense, isNew: true, rule: nil), into: [], retrying: true)
        XCTAssertTrue(ExpenseHistoryWrites(queued: unanswered).previews.isEmpty)
        expense.title = "Dinner"
        let edited = PendingChange.enqueue(.saveExpense(expense, isNew: false, rule: nil), into: unanswered)
        XCTAssertEqual(edited.first?.mayHaveBeenSent, true, "Deleting it still has to reach the server")
        XCTAssertEqual(ExpenseHistoryWrites(queued: edited).previews.map(\.kind), [.edited], "The server may already list the split")
    }

    func testPersonalRefundAndItsUndoBeforeSyncLeaveNoHistoryPreview() {
        let expense = personalExpense(1000)
        let refund = PendingChange.enqueue(.markRefunded(expense, refunded: true), into: [])
        XCTAssertEqual(ExpenseHistoryWrites(queued: refund).previews.map(\.kind), [.refunded])
        let undone = PendingChange.enqueue(.markRefunded(expense, refunded: false), into: refund)
        XCTAssertTrue(ExpenseHistoryWrites(queued: undone).previews.isEmpty)
        let markedAgain = PendingChange.enqueue(.markRefunded(expense, refunded: true), into: undone)
        XCTAssertEqual(ExpenseHistoryWrites(queued: markedAgain).previews.map(\.kind), [.refunded])
    }

    func testAnotherEditSavesTheOneWaitingOnUndoFirst() async throws {
        let store = ExpenseStore()
        try await store.addPersonal(amountMinor: 1000, currency: "PLN", category: .dining, note: nil, spentAt: Date(), userId: me)
        let expense = try XCTUnwrap(store.expenses.first)

        try await store.update(expenseId: expense.id, amountMinor: 1200, category: .dining, title: "Lunch", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [], undoable: true)
        try await store.update(expenseId: expense.id, amountMinor: 1300, category: .dining, title: "Lunch", note: nil, spentAt: Date(), userId: me, paidBy: me, partnerUserIds: [], undoable: true)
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

    func testAnAmountTheBackendCannotStoreSaysSo() {
        XCTAssertEqual(
            UserFacingError.message(postgrestCode: "22003", text: "value \"12345678901299\" is out of range for type integer"),
            "That amount is too large."
        )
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

    func testToastsWithAnActionStaySevenSeconds() {
        center.show(.undoable("Deleted", undo: {}, commit: {}))
        XCTAssertEqual(center.currentDuration, 7)

        center.showError("Couldn't save", action: Toast.Action(title: "Retry") {})
        XCTAssertEqual(center.currentDuration, 7)

        center.showError("Couldn't save the photo")
        XCTAssertEqual(center.currentDuration, 4)
    }

    func testUndoRunsOnceBeforeItsAnimationEndsAndCannotCommit() {
        var calls = 0
        let toast = Toast.undoable("Deleted", undo: { calls += 1 }, commit: { XCTFail("Already undone") })
        center.show(toast)

        center.performAction(of: toast.id)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(center.current)
        XCTAssertEqual(center.activated?.id, toast.id)
        XCTAssertEqual(center.visible?.id, toast.id)

        center.performAction(of: toast.id)
        center.expireCurrent()
        XCTAssertEqual(calls, 1)
        XCTAssertNil(center.visible)
    }

    func testNewToastFromActionInterruptsTheAnimation() {
        let next = Toast.success("Saved")
        let retry = Toast.error("Failed", action: Toast.Action(title: "Retry") { [center] in center.show(next) })
        center.show(retry)

        center.performAction(of: retry.id)

        XCTAssertNil(center.activated)
        XCTAssertEqual(center.current?.id, next.id)
        XCTAssertEqual(center.visible?.id, next.id)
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
    private let aboveKeyboard = CGRect(x: 0, y: 59, width: 393, height: 423)

    private func padding(in area: CGRect? = nil, bar: CGRect? = nil, isOverSheet: Bool = false, dialog: CGRect? = nil) -> CGFloat {
        ToastPlacement.bottomPadding(
            in: area ?? self.area,
            around: .init(bar: bar, isOverSheet: isOverSheet, dialog: dialog, windowBottom: 852, bottomSafeArea: 34)
        )
    }

    func testItClearsTheTabBarWhenNoBarShows() {
        XCTAssertEqual(padding(), 64)
    }

    func testItTakesThePlaceOfTheAskLoamBar() {
        // 22 points of content centered in the native 48-point glass.
        let bar = CGRect(x: 21, y: 713, width: 351, height: 22)
        let bottom = area.maxY - padding(bar: bar)
        XCTAssertEqual(bottom, 748)
        let accessory = ToastPlacement.accessoryFrame(in: area, around: .init(bar: bar))
        XCTAssertTrue(ToastPlacement.coversAskBar(accessory: accessory, toastBottom: bottom))
        XCTAssertFalse(ToastPlacement.coversAskBar(accessory: accessory, toastBottom: bottom - 56))
        XCTAssertFalse(ToastPlacement.coversAskBar(accessory: nil, toastBottom: bottom))
    }

    func testItMatchesTheAccessoryBesideAnIPadSidebar() {
        let area = CGRect(x: 0, y: 24, width: 1024, height: 1000)
        let bar = CGRect(x: 300, y: 913, width: 700, height: 22)
        let glass = ToastPlacement.accessoryFrame(in: area, around: .init(bar: bar))
        XCTAssertEqual(glass, CGRect(x: 300, y: 900, width: 700, height: 48))
        XCTAssertEqual(area.maxY - padding(in: area, bar: bar), 948)
    }

    func testToastKeepsItsExpandedAccessoryPositionAfterTheBarMinimizes() {
        let expanded = ToastSurroundings.Reading(bar: CGRect(x: 21, y: 713, width: 351, height: 22))
        let minimized = ToastSurroundings.Reading(isBarInTabBar: true)
        let frame = ToastPlacement.accessoryFrame(in: area, around: expanded)
        XCTAssertEqual(
            ToastPlacement.bottomPadding(in: area, around: minimized, expandedAccessory: frame),
            ToastPlacement.bottomPadding(in: area, around: expanded)
        )
    }

    func testABarBehindTheKeyboardDoesNotRaiseIt() {
        XCTAssertEqual(padding(in: aboveKeyboard, bar: CGRect(x: 21, y: 700, width: 351, height: 48)), 64)
    }

    func testABarNotLaidOutYetIsIgnored() {
        XCTAssertEqual(padding(bar: .zero), 64)
        XCTAssertEqual(padding(bar: .zero, isOverSheet: true), 8)
    }

    func testOverASheetItGoesDownToTheEdge() {
        XCTAssertEqual(padding(isOverSheet: true), 8)
    }

    func testOverASheetItKeepsItsMarginWithoutAHomeIndicator() {
        let area = CGRect(x: 0, y: 20, width: 375, height: 647)
        let reading = ToastSurroundings.Reading(isOverSheet: true, windowBottom: 667, bottomSafeArea: 0)
        XCTAssertEqual(ToastPlacement.bottomPadding(in: area, around: reading), 20)
    }

    func testOverASheetItSitsAboveTheSheetsBar() {
        let bar = CGRect(x: 0, y: 738, width: 393, height: 80)
        XCTAssertEqual(area.maxY - padding(bar: bar, isOverSheet: true), 730)
    }

    func testOverASheetItClearsTheHideKeyboardButton() {
        XCTAssertEqual(padding(in: aboveKeyboard, isOverSheet: true), 72)
    }

    func testOnlyADialogInTheWayRaisesIt() {
        XCTAssertEqual(padding(dialog: CGRect(x: 60, y: 340, width: 273, height: 170)), 64)
        XCTAssertEqual(area.maxY - padding(dialog: CGRect(x: 8, y: 600, width: 377, height: 218)), 592)
    }

    func testATallToastMovesAboveACenteredAlertOnlyIfItFits() {
        let reading = ToastSurroundings.Reading(
            dialog: CGRect(x: 60, y: 340, width: 273, height: 170), windowBottom: 852, bottomSafeArea: 34
        )
        XCTAssertEqual(area.maxY - ToastPlacement.bottomPadding(in: area, around: reading, toastHeight: 260), 332)
        XCTAssertEqual(ToastPlacement.bottomPadding(in: area, around: reading, toastHeight: 300), 64)
    }
}

@MainActor
final class ToastSurroundingsTests: XCTestCase {
    /// Presents without the animation and the window scene the real thing needs.
    private final class Screen: UIViewController {
        var presented: UIViewController?
        var isLeaving = false
        override var presentedViewController: UIViewController? { presented }
        override var isBeingDismissed: Bool { isLeaving }
    }

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    private let root = Screen()
    private let surroundings = ToastSurroundings()

    override func setUp() async throws {
        window.rootViewController = root
        window.addSubview(root.view)
        surroundings.appWindow = window
    }

    @discardableResult
    private func addBar(at y: CGFloat, to screen: UIViewController) -> UUID {
        let bar = UIView(frame: CGRect(x: 0, y: y, width: 393, height: 48))
        screen.view.addSubview(bar)
        let id = UUID()
        surroundings.attach(bar, as: id)
        surroundings.setBar(id, isShown: true)
        return id
    }

    private func present(_ screen: UIViewController, from presenter: Screen) {
        presenter.presented = screen
        window.addSubview(screen.view)
    }

    func testABarUnderASheetDoesNotCount() {
        addBar(at: 700, to: root)
        XCTAssertEqual(surroundings.read().bar?.minY, 700)
        XCTAssertFalse(surroundings.read().isOverSheet)

        let sheet = Screen()
        present(sheet, from: root)
        XCTAssertNil(surroundings.read().bar)
        XCTAssertTrue(surroundings.read().isOverSheet)

        addBar(at: 760, to: sheet)
        XCTAssertEqual(surroundings.read().bar?.minY, 760)

        present(Screen(), from: sheet)
        XCTAssertNil(surroundings.read().bar)
    }

    func testAClosingSheetNoLongerCounts() {
        addBar(at: 700, to: root)
        let sheet = Screen()
        present(sheet, from: root)
        sheet.isLeaving = true

        XCTAssertFalse(surroundings.read().isOverSheet)
        XCTAssertEqual(surroundings.read().bar?.minY, 700)
    }

    func testAnAlertLeavesTheScreenUnderItInCharge() {
        addBar(at: 700, to: root)
        present(UIAlertController(title: "Delete?", message: nil, preferredStyle: .alert), from: root)

        XCTAssertFalse(surroundings.read().isOverSheet)
        XCTAssertNotNil(surroundings.read().dialog)
        XCTAssertEqual(surroundings.read().bar?.minY, 700)
    }

    func testABarSlidingIntoTheTabBarIsReported() {
        let bar = addBar(at: 700, to: root)
        XCTAssertFalse(surroundings.read().isBarInTabBar)

        surroundings.setBar(bar, isShown: true, isInTabBar: true)
        XCTAssertTrue(surroundings.read().isBarInTabBar)
    }

    func testAReplacedBarDoesNotHideTheNewOne() {
        let old = addBar(at: 600, to: root)
        let new = addBar(at: 700, to: root)

        surroundings.setBar(old, isShown: false)
        XCTAssertEqual(surroundings.read().bar?.minY, 700)

        surroundings.setBar(new, isShown: false)
        XCTAssertNil(surroundings.read().bar)
    }
}
