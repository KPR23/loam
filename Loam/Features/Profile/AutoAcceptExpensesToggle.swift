import SwiftUI

/// Preferences switch that accepts every expense someone shares with this account. The
/// database applies it to new shares and, when it is turned on, to the requests already waiting.
struct AutoAcceptExpensesToggle: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @State private var isOn = false
    @State private var hasLoaded = false
    @State private var loadedUserId: UUID?
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        Toggle(isOn: binding) {
            ListRow("Auto-accept expenses", symbol: "checkmark.circle")
        }
        .tint(HomeTheme.accentFill)
        .disabled(!hasLoaded || isSaving)
        .task(id: authSession.userId) { await load() }
        .errorToast($error)
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { newValue in Task { await save(newValue) } }
        )
    }

    private func load() async {
        // Reopening Profile keeps the switch as loaded; only another account loads it again.
        if loadedUserId != authSession.userId { hasLoaded = false }
        guard let userId = authSession.userId, !(hasLoaded && loadedUserId == userId), let settings = AccountSettingsRepository.current else { return }
        do {
            isOn = try await settings.autoAcceptsExpenses(userId: userId)
            hasLoaded = true
            loadedUserId = userId
        } catch {
            // Stays disabled; reopening Profile retries.
        }
    }

    private func save(_ enabled: Bool) async {
        guard let userId = authSession.userId, let settings = AccountSettingsRepository.current else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await settings.setAutoAcceptsExpenses(enabled)
            isOn = enabled
            // The server also accepted the requests already waiting.
            if enabled { await expenseStore.refreshUnlessSwitched(userId: userId) }
        } catch {
            LoamErrorCapture.capture("profile.auto_accept_failed")
            self.error = UserFacingError.message(for: error)
        }
    }
}
