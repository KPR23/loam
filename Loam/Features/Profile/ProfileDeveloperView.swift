#if DEBUG
import SwiftUI

struct ProfileDeveloperView: View {
    @AppStorage(SplitLayout.key) private var splitLayout = SplitLayout.summary
    @AppStorage(AddPersonPlacement.key) private var addPlacement = AddPersonPlacement.secondary
    @AppStorage(SplitPeopleStyle.key) private var peopleStyle = SplitPeopleStyle.screen
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @State private var showClearAllExpensesConfirm = false
    @Bindable private var appIcons = AppIconStore.shared
    var body: some View {
        List {
                if authSession.isTestAccountActive {
                    Section("Test account active") {
                        if authSession.canReturnToMainAccount {
                            Button {
                                Task { await authSession.switchBackToMainAccount() }
                            } label: {
                                HStack {
                                    Text(returnToMainAccountTitle)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arrow.uturn.backward")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }

                        ForEach(TestAccount.configured.filter { $0 != authSession.activeTestAccount }) { account in
                            Button {
                                Task { await authSession.switchToTestAccount(account) }
                            } label: {
                                HStack {
                                    Text("Switch to \(account.displayName)")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arrow.left.arrow.right")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Text("You are viewing the app as a test persona.")
                            .font(.footnote)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    .listCardRow()
                } else if SupabaseConfig.allowsTestAccounts,
                          !TestAccount.configured.isEmpty {
                    Section("Test accounts") {
                        ForEach(TestAccount.configured) { account in
                            Button {
                                Task { await authSession.switchToTestAccount(account) }
                            } label: {
                                HStack {
                                    Text(account.displayName)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arrow.left.arrow.right")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Text("Each persona uses its own real Supabase Auth session and backend data, like a separate device.")
                            .font(.footnote)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    .listCardRow()
                } else {
                    Section("Test accounts") {
                        Text(testAccountsUnavailableMessage)
                            .font(.footnote)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    .listCardRow()
                }

                Section("Developer") {
                    Picker("Split people picker", selection: $peopleStyle) {
                        Text("List with shares").tag(SplitPeopleStyle.list)
                        Text("Avatar strip").tag(SplitPeopleStyle.avatars)
                        Text("Separate screen").tag(SplitPeopleStyle.screen)
                    }
                    if peopleStyle == .screen {
                        Picker("Split layout", selection: $splitLayout) {
                            Text("Summary card").tag(SplitLayout.summary)
                            Text("Quick selection").tag(SplitLayout.quick)
                        }
                        Picker("Add person button", selection: $addPlacement) {
                            Text("Button below search").tag(AddPersonPlacement.secondary)
                            Text("Navigation bar").tag(AddPersonPlacement.toolbar)
                            Text("Above contacts").tag(AddPersonPlacement.row)
                            Text("Next to Save").tag(AddPersonPlacement.bottom)
                        }
                    }
                    Toggle("Unlock all app icons", isOn: $appIcons.unlocksAllIcons)
                    Button("Clear expenses I created", role: .destructive) {
                        showClearAllExpensesConfirm = true
                    }
                    .confirmationDialog("Clear expenses you created?", isPresented: $showClearAllExpensesConfirm, titleVisibility: .visible) {
                        Button("Clear mine", role: .destructive) {
                            guard let userId = authSession.userId else { return }
                            Task { await expenseStore.clearAllExpenses(userId: userId) }
                        }
                    } message: {
                        Text(clearExpensesConfirmationMessage)
                    }
                }
                .listCardRow()
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Developer")
    }
    private var returnToMainAccountTitle: String {
        if let name = authSession.savedMainAccountDisplayName, !name.isEmpty {
            return String(localized: "Back to \(name)")
        }
        return String(localized: "Back to my account")
    }

    private var testAccountsUnavailableMessage: String {
        if SupabaseConfig.environment != .testing {
            return String(localized: "Disabled outside the Debug testing configuration.")
        }
        if !SupabaseConfig.allowsTestAccounts {
            return String(localized: "The active Supabase URL does not match the allowlisted test project.")
        }
        return String(localized: "Add the Julia and Philip ID, email, and password variables to Secrets.xcconfig.")
    }

    private var clearExpensesConfirmationMessage: String {
        if SupabaseConfig.isConfigured {
            return String(localized: "Deletes synced expenses and recurring rules you created. Shared expenses created by others stay. This can’t be undone.")
        }
        return String(localized: "Deletes local demo expenses and recurring rules you created. This can’t be undone.")
    }
}
#endif
