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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: AppTab = .expenses
    @State private var showsQuickActions = false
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
        .accessibilityHidden(showsQuickActions)
        .overlay {
            if showsQuickActions {
                Color.black.opacity(0.14)
                    .ignoresSafeArea()
                    .onTapGesture { showsQuickActions = false }
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottomTrailing) { quickActions }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0.24), value: showsQuickActions)
        .tint(accentColor.color)
        .onChange(of: selection) { _, newValue in
            if newValue == .expenses {
                expensesReloadToken += 1
            }
            showsQuickActions = false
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

    private var quickActions: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if showsQuickActions {
                quickActionMenu
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottomTrailing)
                        .combined(with: .offset(y: 12))
                        .combined(with: .opacity))
            }

            Button {
                LoamFeedback.tap()
                showsQuickActions.toggle()
            } label: {
                Image(systemName: reduceMotion && showsQuickActions ? "xmark" : "plus")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(!reduceMotion && showsQuickActions ? 45 : 0))
                    .frame(width: 54, height: 54)
                    .background(HomeTheme.accentFill, in: Circle())
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsQuickActions ? Text("Close") : Text("Add"))
            .accessibilityIdentifier("quickActions")
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { showsQuickActions = false }
        .padding(.trailing, 16)
        // The native tab bar occupies the lower edge of the safe area. In the regular width (iPad) it
        // moves to the top, so only a small margin is needed.
        .padding(.bottom, horizontalSizeClass == .regular ? 16 : tabBarClearance)
    }

    private var quickActionMenu: some View {
        VStack(spacing: 2) {
            ForEach(QuickAction.allCases) { action in
                Button {
                    LoamFeedback.tap()
                    showsQuickActions = false
                    presentedAction = action
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: action.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accentColor.color)
                            .frame(width: 32, height: 32)
                            .background(accentColor.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        Text(action.label)
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 234)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.1), lineWidth: 1) }
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
    }

    /// A screen Siri was asked to open.
    private func show(_ screen: LoamScreen) {
        showsQuickActions = false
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
