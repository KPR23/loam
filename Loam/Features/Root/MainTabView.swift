import StoreKit
import SwiftUI

struct MainTabView: View {
    enum AppTab: Hashable {
        case expenses
        case balances
        case statistics
        /// The Add expense form, set apart at the end of the tab bar on iOS 26 and later.
        case addExpense
    }

    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var activityStore: ActivityStore
    @EnvironmentObject private var pushStore: PushNotificationStore
    @EnvironmentObject private var navigator: AppNavigator
    @Environment(\.scenePhase) private var scenePhase
    /// Regular on iPad (unless the window is narrow) and on a foldable iPhone's inner screen.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.requestReview) private var requestReview
    @State private var selection: AppTab = .expenses
    @State private var showAddExpense = false
    /// The tab to return to when the Add expense tab is cancelled.
    @State private var lastContentTab: AppTab = .expenses
    /// A new value gives the Add expense tab a fresh, empty form.
    @State private var addExpenseFormID = UUID()
    @State private var showsAnalyticsPrompt = false
    /// The release notes to show once after an update.
    @State private var whatsNewUpdate: WhatsNewUpdate?
    @State private var hasShownWhatsNew = false
    @State private var homeHasSheetOpen = false
    @State private var panel: MainPanel?
    @AppStorage("loam.statistics") private var statistics = false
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
        .environment(\.loamPanel, $panel)
        .onChange(of: statistics) {
            if !statistics {
                if selection == .statistics { selection = .expenses }
                if lastContentTab == .statistics { lastContentTab = .expenses }
            }
        }
        .background { newExpenseShortcut }
        .onChange(of: horizontalSizeClass) {
            // A wide window has no Add expense tab, so a form open in it closes with the tab.
            if selection == .addExpense, !showsAddTab { selection = lastContentTab }
        }
        .onChange(of: selection) { _, newValue in
            if newValue != .addExpense {
                lastContentTab = newValue
            }
        }
        // Opening Add expense gets a firmer tap than moving between tabs.
        .sensoryFeedback(trigger: selection) { _, newValue in
            newValue == .addExpense ? .impact(weight: .medium) : .selection
        }
        .overlay(alignment: .top) { SplitwiseImportOverlay() }
        .onChange(of: panel, initial: true) { _, tab in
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
            if route.recurringReminder != nil {
                panel = nil
                selection = .expenses
            } else if canPresentPanel {
                panel = .activity
            }
        }
        .onChange(of: canPresentPanel) { _, ready in
            if ready, let route = pushStore.pendingRoute, route.recurringReminder == nil { panel = .activity }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await activityStore.refreshBadgeCount(userId: authSession.userId) } }
        }
        .onChange(of: navigator.pendingScreen, initial: true) { _, screen in
            guard let screen else { return }
            navigator.pendingScreen = nil
            show(screen)
        }
        .task(id: ReviewTrigger(tab: selection, isBusy: showAddExpense || showsAnalyticsPrompt || panel != nil || homeHasSheetOpen || whatsNewUpdate != nil, isActive: scenePhase == .active)) {
            await askForReviewIfGoodMoment()
        }
        .task(id: authSession.userId) {
            guard let userId = authSession.userId,
                  !authSession.usesDemoMode,
                  Telemetry.isAnalyticsAvailable,
                  !Telemetry.hasAnsweredAnalyticsPrompt(for: userId)
            else { return }
            showsAnalyticsPrompt = true
        }
        .task(id: whatsNewIsReady) {
            await showWhatsNewIfDue()
        }
        .sheet(isPresented: $showAddExpense) {
            AddExpenseView()
        }
        .sheet(item: $panel) { destination in
            switch destination {
            case .activity:
                ActivityView()
                    .presentationDetents([.large, .medium])
                    .presentationDragIndicator(.visible)
            case .profile:
                ProfileView()
            case .ask:
                AskLoamView()
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $whatsNewUpdate) { update in
            WhatsNewView(update: update) { whatsNewUpdate = nil }
                // Recorded once the sheet is on screen, so one that couldn't open over a child tab's sheet comes back next launch.
                .onAppear { WhatsNew.markSeen() }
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

    private var canPresentPanel: Bool {
        !showAddExpense && !showsAnalyticsPrompt && !homeHasSheetOpen && whatsNewUpdate == nil
    }

    private var recurringReminderRoute: NotificationRoute? {
        guard selection == .expenses, panel == nil, !showAddExpense, !showsAnalyticsPrompt,
              let route = pushStore.pendingRoute, route.recurringReminder != nil else { return nil }
        return route
    }

    /// Shows what's new once after an update, after the analytics question and never over another sheet.
    /// The pause lets Home settle first; anything that makes the moment busy cancels it, and the task
    /// starts again when the app is free.
    private func showWhatsNewIfDue() async {
        guard whatsNewIsReady, let update = pendingWhatsNew() else { return }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, whatsNewIsReady else { return }
        hasShownWhatsNew = true
        whatsNewUpdate = update
    }

    private var whatsNewIsReady: Bool {
        authSession.userId != nil && !authSession.usesDemoMode && !showsAnalyticsPrompt && !showAddExpense && panel == nil
            && pushStore.pendingRoute == nil && navigator.pendingScreen == nil && scenePhase == .active
            && !hasShownWhatsNew
    }

    /// Releases nobody announced still move the recorded version forward, so a later one compares against it.
    private func pendingWhatsNew() -> WhatsNewUpdate? {
        if LaunchEnvironment.isUITesting {
            return LaunchEnvironment.showsWhatsNew ? WhatsNewUpdate(releases: Array(WhatsNew.releases.suffix(1))) : nil
        }
        guard let update = WhatsNew.pendingUpdate() else {
            WhatsNew.markSeen()
            return nil
        }
        return update
    }

    private struct ReviewTrigger: Equatable {
        let tab: AppTab
        let isBusy: Bool
        let isActive: Bool
    }

    /// Asks for a rating once a person is back on Home after something went well. The pause lets a
    /// toast or sheet from that moment finish first; leaving Home or opening a sheet cancels it.
    private var canAskForReview: Bool {
        scenePhase == .active && selection == .expenses && !showAddExpense && !showsAnalyticsPrompt && panel == nil && !homeHasSheetOpen
            && whatsNewUpdate == nil && !authSession.usesDemoMode
    }

    private func askForReviewIfGoodMoment() async {
        guard canAskForReview else { return }
        let version = ReviewPrompt.currentVersion
        guard ReviewPrompt.standard.shouldAsk(version: version) else { return }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, canAskForReview, ToastCenter.shared.current == nil,
              ReviewPrompt.standard.shouldAsk(version: version) else { return }
        ReviewPrompt.standard.markAsked(version: version)
        requestReview()
    }

    /// Wide windows get a sidebar instead of the bottom tab bar, and adding moves out of the bar.
    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    /// Only the bottom tab bar has the Add expense tab. In a wide window adding sits in Home's list and at
    /// the foot of the sidebar instead, and opens as a sheet.
    private var showsAddTab: Bool {
        Self.usesAddExpenseTab && !isRegularWidth
    }

    /// ⌘N with a hardware keyboard, wherever the member is. The button only carries the shortcut, so it
    /// takes no space, taps or VoiceOver focus.
    private var newExpenseShortcut: some View {
        // No label, so UI tests looking for the "Add expense" button never find this one.
        Button {
            guard panel == nil, !showAddExpense, !showsAnalyticsPrompt else { return }
            openAddExpense()
        } label: {
            EmptyView()
        }
        .keyboardShortcut("n", modifiers: .command)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func openAddExpense() {
        if showsAddTab {
            guard selection != .addExpense else { return }
            selection = .addExpense
        } else {
            showAddExpense = true
        }
    }

    /// Cancel goes back to the tab the form was opened from; Save goes to Expenses to show the new expense.
    /// Either way the next visit starts with an empty form. A save finishes asynchronously, so if something else
    /// (say, a notification) has moved to another tab meanwhile, that tab stays.
    private func closeAddExpenseTab(saved: Bool) {
        if selection == .addExpense {
            selection = saved ? .expenses : lastContentTab
        }
        addExpenseFormID = UUID()
    }

    /// A screen Siri was asked to open.
    private func show(_ screen: LoamScreen) {
        switch screen {
        case .expenses:
            panel = nil
            selection = .expenses
        case .balances:
            panel = nil
            selection = .balances
        case .activity: panel = .activity
        case .profile: panel = .profile
        case .newExpense:
            panel = nil
            if !showsAddTab { selection = .expenses }
            openAddExpense()
        }
    }

    /// From iOS 26 the tab bar sets one tab apart at its trailing end, and Loam gives that slot to Add expense.
    /// Earlier systems draw a role tab inline with the others, so they keep the button in Home's list.
    static var usesAddExpenseTab: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// iOS 27 has a `.prominent` role for the separated slot. On iOS 26 only the search role gets it, so the Add
    /// tab borrows that role, which means Loam can't also have a real search tab there. Xcode 26 can't build
    /// against the iOS 27 SDK, so the compiler check keeps it building there.
    @available(iOS 26.0, *)
    private var addExpenseTabRole: TabRole {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return .search
    }

    @available(iOS 18.0, *)
    @ViewBuilder
    private var modernTabView: some View {
        // Wide windows get the sidebar style; compact ones keep the plain bottom tab bar exactly as it was, since
        // the sidebar style changes how the set-apart Add expense tab is exposed to accessibility. Crossing the
        // size class rebuilds the tabs, but the selection lives here and survives.
        if #available(iOS 26.0, *) {
            if isRegularWidth {
                TabView(selection: $selection) { mainTabs }
                    .tabViewStyle(.sidebarAdaptable)
                    .tabViewSidebarBottomBar { sidebarAddButton }
                    .tabBarMinimizeBehavior(.onScrollDown)
            } else {
                TabView(selection: $selection) {
                    mainTabs
                    Tab(value: AppTab.addExpense, role: addExpenseTabRole) {
                        AddExpenseView(onClose: closeAddExpenseTab)
                            .id(addExpenseFormID)
                    } label: {
                        Label("Add expense", systemImage: "plus")
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            }
        } else if isRegularWidth {
            TabView(selection: $selection) { mainTabs }
                .tabViewStyle(.sidebarAdaptable)
                .tabViewSidebarBottomBar { sidebarAddButton }
        } else {
            TabView(selection: $selection) { mainTabs }
        }
    }

    /// Adding from the sidebar.
    @available(iOS 18.0, *)
    private var sidebarAddButton: some View {
        Button(action: openAddExpense) {
            Label("Add expense", systemImage: "plus")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<AppTab>
    private var mainTabs: some TabContent<AppTab> {
        Tab(value: AppTab.expenses) {
            HomeView(
                showsAddExpenseButton: !showsAddTab,
                onAddExpense: openAddExpense,
                recurringReminderRoute: recurringReminderRoute,
                hasSheetOpen: $homeHasSheetOpen
            )
        } label: {
            Label("Home", systemImage: "house")
        }

        Tab(value: AppTab.balances) {
            BalancesView()
        } label: {
            Label("Balances", systemImage: "person.2")
        }

        if statistics {
            Tab(value: AppTab.statistics) {
                SpendingStatistics()
            } label: {
                Label("Statistics", systemImage: "chart.bar")
            }
        }
    }

    private var legacyTabView: some View {
        TabView(selection: $selection) {
            HomeView(
                onAddExpense: openAddExpense,
                recurringReminderRoute: recurringReminderRoute,
                hasSheetOpen: $homeHasSheetOpen
            )
                .tabItem {
                    Label("Home", systemImage: "house")
                }
                .tag(AppTab.expenses)

            BalancesView()
                .tabItem {
                    Label("Balances", systemImage: "person.2")
                }
                .tag(AppTab.balances)

            if statistics {
                SpendingStatistics()
                    .tabItem { Label("Statistics", systemImage: "chart.bar") }
                    .tag(AppTab.statistics)
            }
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

enum MainPanel: String, Identifiable {
    case ask, activity, profile
    var id: String { rawValue }
}

extension EnvironmentValues {
    @Entry var loamPanel: Binding<MainPanel?> = .constant(nil)
}

struct MainTools: ToolbarContent {
    @Environment(\.loamPanel) private var panel
    @EnvironmentObject private var auth: AuthSession
    @EnvironmentObject private var activity: ActivityStore

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { panel.wrappedValue = .ask } label: {
                Label("Ask Loam", systemImage: "sparkles")
            }
            Button { panel.wrappedValue = .activity } label: {
                Image(systemName: "bell")
                    .overlay(alignment: .topTrailing) {
                        if activity.badgeCount > 0 {
                            Text(activity.badgeCount > 99 ? "99+" : String(activity.badgeCount))
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 3)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(.red, in: Capsule())
                                .offset(x: 8, y: -6)
                        }
                    }
            }
            .accessibilityLabel("Activity")
            .accessibilityValue(activity.badgeCount > 0 ? String(activity.badgeCount) : "")
            Button { panel.wrappedValue = .profile } label: {
                AvatarView(userId: auth.userId, size: 28)
            }
            .accessibilityLabel("Profile")
        }
    }
}
