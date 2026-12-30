import StoreKit
import SwiftUI
import UIKit

struct MainTabView: View {
    enum AppTab: Hashable {
        case expenses
        case balances
        case activity
        case profile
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
    @State private var expensesReloadToken = 0
    @State private var showsAnalyticsPrompt = false
    /// The release notes to show once after an update.
    @State private var whatsNewUpdate: WhatsNewUpdate?
    @State private var hasShownWhatsNew = false
    @State private var homeHasSheetOpen = false
    @State private var showAsk = false
    #if ASK_LOAM
    @StateObject private var tabBarHiders = TabBarHiders()
    #endif
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                modernTabView
            } else {
                legacyTabView
            }
        }
        #if ASK_LOAM
        .environment(\.tabBarHiders, tabBarHiders)
        #endif
        .tint(accentColor.color)
        .background { newExpenseShortcut }
        .onChange(of: horizontalSizeClass) {
            // A wide window has no Add expense tab, so a form open in it closes with the tab.
            if selection == .addExpense, !showsAddTab { selection = lastContentTab }
        }
        .onChange(of: selection) { _, newValue in
            if newValue == .expenses {
                expensesReloadToken += 1
            }
            if newValue != .addExpense {
                lastContentTab = newValue
            }
        }
        // Opening Add expense gets a firmer tap than moving between tabs.
        .sensoryFeedback(trigger: selection) { _, newValue in
            newValue == .addExpense ? .impact(weight: .medium) : .selection
        }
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
        .task(id: canAskForReview) {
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
        .task(id: isAddingExpense) {
            // An expense just added may have unlocked an app icon. The pause lets the save reach the server.
            guard !isAddingExpense, !authSession.usesDemoMode, let userId = authSession.userId else { return }
            try? await Task.sleep(for: .seconds(3))
            // Test accounts can be switched during the pause.
            guard !Task.isCancelled, authSession.userId == userId else { return }
            await AppIconStore.shared.refresh(userId: userId)
        }
        .task(id: whatsNewIsReady) {
            await showWhatsNewIfDue()
        }
        .sheet(isPresented: $showAddExpense) {
            AddExpenseView()
        }
        #if ASK_LOAM
        .sheet(isPresented: $showAsk) {
            AskLoamView()
                .presentationDetents([.medium, .large])
        }
        #endif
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

    private var recurringReminderRoute: NotificationRoute? {
        guard selection == .expenses, !showAddExpense, !showsAnalyticsPrompt,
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
        authSession.userId != nil && !authSession.usesDemoMode && !showsAnalyticsPrompt && !showAddExpense && !showAsk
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

    /// Asks for a rating once a person is back on Home after something went well. The pause lets a
    /// toast or sheet from that moment finish first; leaving Home or opening a sheet cancels it.
    private var canAskForReview: Bool {
        scenePhase == .active && selection == .expenses && !showAddExpense && !showsAnalyticsPrompt && !showAsk && !homeHasSheetOpen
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
            guard !showAddExpense, !showsAnalyticsPrompt else { return }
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

    #if ASK_LOAM
    /// The Ask Loam bar comes and goes with the tab bar, which every page of the Add expense tab hides.
    private var showsAskBar: Bool {
        selection != .addExpense && tabBarHiders.isEmpty
    }
    #endif

    /// The add form is open, as a sheet or as its own tab.
    private var isAddingExpense: Bool { showAddExpense || selection == .addExpense }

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
        case .expenses: selection = .expenses
        case .balances: selection = .balances
        case .activity: selection = .activity
        case .profile: selection = .profile
        case .newExpense:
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
                    #if ASK_LOAM
                    // Sits above the tab bar and slides into it while the bar is minimized.
                    .askLoamBar(isShown: showsAskBar) { showAsk = true }
                    #endif
            } else {
                TabView(selection: $selection) {
                    mainTabs
                    Tab(value: AppTab.addExpense, role: addExpenseTabRole) {
                        AddExpenseView(onClose: closeAddExpenseTab)
                            .id(addExpenseFormID)
                    } label: {
                        tabLabel("Add expense", systemImage: "plus")
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
                #if ASK_LOAM
                // Sits above the tab bar and slides into it while the bar is minimized.
                .askLoamBar(isShown: showsAskBar) { showAsk = true }
                #endif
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
        .tint(HomeTheme.accentFill)
        .buttonBorderShape(.capsule)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<AppTab>
    private var mainTabs: some TabContent<AppTab> {
        Tab(value: AppTab.expenses) {
            HomeView(
                arcReloadToken: expensesReloadToken,
                showsAddExpenseButton: !showsAddTab,
                onAddExpense: openAddExpense,
                recurringReminderRoute: recurringReminderRoute,
                hasSheetOpen: $homeHasSheetOpen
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
    /// alone; earlier systems draw no bar background, so titles stay. A sidebar, and the bar at the top of
    /// a wide window, always need their titles.
    @available(iOS 18.0, *)
    @ViewBuilder
    private func tabLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if #available(iOS 26.0, *) {
            if isRegularWidth {
                Label(title, systemImage: systemImage)
            } else {
                Label(title, systemImage: systemImage)
                    .labelStyle(.iconOnly)
            }
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    private var legacyTabView: some View {
        TabView(selection: $selection) {
            HomeView(
                arcReloadToken: expensesReloadToken,
                onAddExpense: openAddExpense,
                recurringReminderRoute: recurringReminderRoute,
                hasSheetOpen: $homeHasSheetOpen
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

#if ASK_LOAM
@available(iOS 26.0, *)
private extension View {
    /// Adds the Ask Loam bar to a tab view. iOS 26.0 has no switch for the accessory, but drops one with no content.
    @ViewBuilder
    func askLoamBar(isShown: Bool, action: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isShown) { AskLoamAccessory(action: action) }
        } else {
            tabViewBottomAccessory {
                if isShown { AskLoamAccessory(action: action) }
            }
        }
    }
}

/// The Ask Loam bar. Expanded it reads like a text field above the tab bar; inline, in the
/// minimized bar, there is only room for the name.
@available(iOS 26.0, *)
private struct AskLoamAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // The brand coral reads on both light and dark glass, so one original-color asset covers both.
                Image(decorative: "LoamMark")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                if placement == .inline {
                    Text("Ask Loam AI")
                        .fontWeight(.medium)
                } else {
                    Text("Ask about your spending")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask Loam AI")
        .keepsToastsAbove(isInTabBar: placement == .inline)
    }
}
#endif

extension View {
    /// Hides the tab bar while this screen shows, and the Ask Loam bar with it. Use it instead of
    /// `toolbar(.hidden, for: .tabBar)`, which leaves the Ask Loam bar behind.
    func hidesTabBar(_ isHidden: Bool = true) -> some View {
        toolbar(isHidden ? .hidden : .automatic, for: .tabBar)
        #if ASK_LOAM
            .modifier(TabBarHidingReporter(isHidden: isHidden))
        #endif
    }
}

#if ASK_LOAM
/// The screens hiding the tab bar right now.
@MainActor
private final class TabBarHiders: ObservableObject {
    @Published private var ids: Set<UUID> = []

    var isEmpty: Bool { ids.isEmpty }

    func set(_ id: UUID, isHiding: Bool) {
        guard ids.contains(id) != isHiding else { return }
        if isHiding { ids.insert(id) } else { ids.remove(id) }
    }
}

private struct TabBarHidersKey: EnvironmentKey {
    static let defaultValue: TabBarHiders? = nil
}

private extension EnvironmentValues {
    var tabBarHiders: TabBarHiders? {
        get { self[TabBarHidersKey.self] }
        set { self[TabBarHidersKey.self] = newValue }
    }
}

private struct TabBarHidingReporter: ViewModifier {
    @Environment(\.tabBarHiders) private var hiders
    @State private var id = UUID()
    @State private var isOnScreen = false
    let isHidden: Bool

    func body(content: Content) -> some View {
        content
            .background(TransitionStartObserver { isOnScreen = $0 })
            .onChange(of: isHidden && isOnScreen) { _, isHiding in hiders?.set(id, isHiding: isHiding) }
            // Also covers a screen removed without a transition, such as when the window's width changes.
            .onDisappear {
                isOnScreen = false
                hiders?.set(id, isHiding: false)
            }
    }
}

/// Reports a screen coming and going as its transition starts, when the tab bar moves too. SwiftUI's
/// `onDisappear` waits for the end of the transition, which would bring the Ask Loam bar back late.
private struct TransitionStartObserver: UIViewControllerRepresentable {
    let onChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onChange = onChange
    }

    final class Controller: UIViewController {
        var onChange: ((Bool) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            report(false)
        }

        /// UIKit can call these while SwiftUI is updating its views, when state must not change.
        private func report(_ isOnScreen: Bool) {
            DispatchQueue.main.async { [weak self] in self?.onChange?(isOnScreen) }
        }
    }
}
#endif
