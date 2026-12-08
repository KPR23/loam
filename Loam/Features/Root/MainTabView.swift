import SwiftUI

struct MainTabView: View {
    enum AppTab: Hashable {
        case expenses
        case balances
        case activity
        case profile
    }

    private enum QuickAction: CaseIterable, Identifiable {
        case expense
        case repayment
        case receipt

        var id: Self { self }

        var label: LocalizedStringKey {
            switch self {
            case .expense: "Add expense"
            case .repayment: "Record repayment"
            case .receipt: "Scan receipt"
            }
        }

        var symbol: String {
            switch self {
            case .expense: "creditcard"
            case .repayment: RepaymentRecord.symbolName
            case .receipt: "doc.text.viewfinder"
            }
        }
    }

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var activityStore: ActivityStore
    @EnvironmentObject private var pushStore: PushNotificationStore
    @EnvironmentObject private var navigator: AppNavigator
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: AppTab = .expenses
    @State private var presentedAction: QuickAction?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    // The tab bar's labels grow with Dynamic Type, so the clearance above it does too.
    @ScaledMetric(relativeTo: .caption2) private var tabBarClearance = 62
    @State private var expensesReloadToken = 0
    @State private var showsAnalyticsPrompt = false
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                modernTabView
            } else {
                legacyTabView
            }
        }
        .overlay(alignment: .bottomTrailing) { quickActions }
        .tint(accentColor.color)
        .onChange(of: selection) { _, newValue in
            if newValue == .expenses {
                expensesReloadToken += 1
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .overlay(alignment: .top) { SplitwiseImportOverlay() }
        .onChange(of: selection, initial: true) { _, tab in
            // Opening Activity marks its events seen; elsewhere, pick up events that arrived meanwhile.
            activityStore.isInboxVisible = tab == .activity
            Task {
                if tab == .activity {
                    await activityStore.refresh(userId: authSession.userId)
                } else {
                    await activityStore.refreshBadgeCount(userId: authSession.userId)
                }
            }
        }
        .onChange(of: pushStore.pendingRoute, initial: true) { _, route in
            guard let route else { return }
            selection = route.recurringReminder == nil ? .activity : .expenses
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await activityStore.refreshBadgeCount(userId: authSession.userId) } }
        }
        .onChange(of: navigator.pendingScreen, initial: true) { _, screen in
            guard let screen else { return }
            navigator.pendingScreen = nil
            show(screen)
        }
        .task(id: authSession.userId) {
            guard let userId = authSession.userId,
                  !authSession.usesDemoMode,
                  Telemetry.isAnalyticsAvailable,
                  !Telemetry.hasAnsweredAnalyticsPrompt(for: userId)
            else { return }
            showsAnalyticsPrompt = true
        }
        .sheet(item: $presentedAction) { action in
            switch action {
            case .expense, .receipt:
                AddExpenseView(startsWithReceiptScan: action == .receipt) {
                    selection = .expenses
                }
            case .repayment:
                RepaymentSheet()
            }
        }
        .sheet(isPresented: $showsAnalyticsPrompt) {
            AnalyticsConsentSheet { granted in
                if let userId = authSession.userId {
                    Telemetry.setAnalyticsConsent(granted, for: userId)
                }
                showsAnalyticsPrompt = false
            }
        }
    }

    private var recurringReminderRoute: NotificationRoute? {
        guard selection == .expenses, presentedAction == nil, !showsAnalyticsPrompt,
              let route = pushStore.pendingRoute, route.recurringReminder != nil else { return nil }
        return route
    }

    /// The system menu, so it gets the Liquid Glass material, morph and haptics for free. A tab can't open a menu
    /// (tapping one only selects it), which is why the button floats above the tab bar instead of sitting in it.
    private var quickActions: some View {
        Menu {
            ForEach(QuickAction.allCases) { action in
                Button {
                    presentedAction = action
                } label: {
                    Label(action.label, systemImage: action.symbol)
                }
            }
        } label: {
            quickActionsLabel
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Add")
        .accessibilityIdentifier("quickActions")
        .padding(.trailing, 16)
        // The native tab bar occupies the lower edge of the safe area. In the regular width (iPad) it
        // moves to the top, so only a small margin is needed.
        .padding(.bottom, horizontalSizeClass == .regular ? 16 : tabBarClearance)
    }

    @ViewBuilder
    private var quickActionsLabel: some View {
        let plus = Image(systemName: "plus")
            .font(.system(size: 22, weight: .semibold))
            .frame(width: 54, height: 54)
        if #available(iOS 26.0, *) {
            plus
                .foregroundStyle(.white)
                .glassEffect(.regular.tint(HomeTheme.accentFill).interactive(), in: .circle)
        } else {
            plus
                .foregroundStyle(.white)
                .background(HomeTheme.accentFill, in: Circle())
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        }
    }

    /// A screen Siri was asked to open.
    private func show(_ screen: LoamScreen) {
        switch screen {
        case .expenses: selection = .expenses
        case .balances: selection = .balances
        case .activity: selection = .activity
        case .profile: selection = .profile
        case .newExpense:
            presentedAction = .expense
        }
    }

    @available(iOS 18.0, *)
    @ViewBuilder
    private var modernTabView: some View {
        if #available(iOS 26.0, *) {
            TabView(selection: $selection) { mainTabs }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            TabView(selection: $selection) { mainTabs }
        }
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<AppTab>
    private var mainTabs: some TabContent<AppTab> {
        Tab(value: AppTab.expenses) {
            HomeView(
                arcReloadToken: expensesReloadToken,
                onAddExpense: { presentedAction = .expense },
                recurringReminderRoute: recurringReminderRoute
            )
        } label: {
            tabLabel("Expenses", systemImage: "creditcard")
        }

        Tab(value: AppTab.balances) {
            BalancesView()
        } label: {
            tabLabel("Balances", systemImage: "person.2")
        }

        Tab(value: AppTab.activity) {
            ActivityView()
        } label: {
            tabLabel("Activity", systemImage: "bell")
        }
        .badge(activityStore.badgeCount)

        Tab(value: AppTab.profile) {
            ProfileView()
        } label: {
            tabLabel("Profile", systemImage: "person")
        }
    }

    /// The bar draws every symbol filled. Liquid Glass gives the bar its own material, so icons can stand
    /// alone; earlier systems draw no bar background, so titles stay.
    @available(iOS 18.0, *)
    @ViewBuilder
    private func tabLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if #available(iOS 26.0, *) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    private var legacyTabView: some View {
        TabView(selection: $selection) {
            HomeView(
                arcReloadToken: expensesReloadToken,
                onAddExpense: { presentedAction = .expense },
                recurringReminderRoute: recurringReminderRoute
            )
                .tabItem {
                    Label("Expenses", systemImage: "creditcard")
                }
                .tag(AppTab.expenses)

            BalancesView()
                .tabItem {
                    Label("Balances", systemImage: "person.2")
                }
                .tag(AppTab.balances)

            ActivityView()
                .tabItem {
                    Label("Activity", systemImage: "bell")
                }
                .tag(AppTab.activity)
                .badge(activityStore.badgeCount)

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person")
                }
                .tag(AppTab.profile)
        }
    }
}

#Preview {
    MainTabView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
        .environmentObject(BalanceStore())
        .environmentObject(ActivityStore())
        .environmentObject(PushNotificationStore.shared)
        .environmentObject(AppLock())
        .environmentObject(AppNavigator())
}
