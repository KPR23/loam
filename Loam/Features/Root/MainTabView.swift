import SwiftUI

struct MainTabView: View {
    enum AppTab: Hashable {
        case expenses
        case balances
        case activity
        case profile
        case add
    }

    private enum QuickAction: CaseIterable, Identifiable {
        case expense
        case repayment
        case receipt

        var id: Self { self }

        var title: String {
            switch self {
            case .expense: String(localized: "Add expense")
            case .repayment: String(localized: "Record repayment")
            case .receipt: String(localized: "Scan receipt")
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
    /// Counts taps on the Add tab; each one opens its menu.
    @State private var addMenuRequests = 0
    @State private var presentedAction: QuickAction?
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

    /// The Add tab is never selected: tapping it opens a menu over the tab the member is on.
    private var tabSelection: Binding<AppTab> {
        Binding {
            selection
        } set: { tab in
            if tab == .add {
                LoamFeedback.tap()
                addMenuRequests += 1
            } else {
                selection = tab
            }
        }
    }

    @available(iOS 17.4, *)
    private var addMenuItems: [SystemMenuAnchor.Item] {
        QuickAction.allCases.map { action in
            SystemMenuAnchor.Item(title: action.title, systemImage: action.symbol) {
                presentedAction = action
            }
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

    /// From iOS 26 the tab bar sets one tab apart at its trailing end, and Loam gives that slot to adding.
    /// Earlier systems draw a role tab inline with the others, so they keep the button in Home's list.
    private static var usesAddTab: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    @available(iOS 18.0, *)
    @ViewBuilder
    private var modernTabView: some View {
        if #available(iOS 26.0, *) {
            TabView(selection: tabSelection) {
                mainTabs
                Tab(value: AppTab.add, role: addTabRole) {
                    Color.clear
                } label: {
                    tabLabel("Add", systemImage: "plus")
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // A tab can't hold a menu, so one hangs from an invisible button. The system opens the menu above its
            // source, so the source sits at the top edge of the Add tab. How far it sits above or below that edge
            // sets how close the menu opens to the tab bar.
            .overlay(alignment: .bottomTrailing) {
                SystemMenuAnchor(items: addMenuItems, requests: addMenuRequests)
                    .frame(width: 62, height: 1)
                    .padding(.trailing, 21)
                    // The tab's 62pt circle spans 21pt to 83pt above the screen's bottom edge. The source reaches
                    // 2pt into its top on purpose, so the menu opens close to the tab.
                    .padding(.bottom, 21 + 62 - 2)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        } else {
            TabView(selection: $selection) { mainTabs }
        }
    }

    /// iOS 27 has a `.prominent` role for the separated slot at the end of the tab bar. On iOS 26 only the search
    /// role gets it. Xcode 26 can't build against the iOS 27 SDK, so the compiler check keeps it building there.
    @available(iOS 26.0, *)
    private var addTabRole: TabRole {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return .search
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<AppTab>
    private var mainTabs: some TabContent<AppTab> {
        Tab(value: AppTab.expenses) {
            HomeView(
                arcReloadToken: expensesReloadToken,
                showsAddExpenseButton: !Self.usesAddTab,
                onAddExpense: { presentedAction = .expense },
                onRecordRepayment: { presentedAction = .repayment },
                onScanReceipt: { presentedAction = .receipt },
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
                onRecordRepayment: { presentedAction = .repayment },
                onScanReceipt: { presentedAction = .receipt },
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
