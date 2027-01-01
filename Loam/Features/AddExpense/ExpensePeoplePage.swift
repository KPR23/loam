import SwiftUI

/// Searching for people and adding friends, one step in from the expense form.
struct ExpensePeoplePage: View {
    let userId: UUID
    let partners: [SplitPartnerOption]
    /// People the expense was saved with, who stay listed once deselected.
    let keptPartnerIds: Set<UUID>
    @Binding var selectedPartnerIds: Set<UUID>
    let onNext: () -> Void

    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var connectionStore: ConnectionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Presents from this page rather than the form under it.
    @State private var showsPaywall = false
    @State private var showsAddFriend = false

    var body: some View {
        Form {
            SplitPeopleSections(
                myUserId: userId,
                availablePartners: partners,
                recentPartners: SplitPartnerOption.recent(available: partners, myUserId: userId, seedingFrom: expenseStore.expenses),
                keptPartnerIds: keptPartnerIds,
                selectedPartnerUserIds: $selectedPartnerIds,
                showsPaywall: $showsPaywall,
                showsAddFriend: $showsAddFriend
            )
        }
        .listSectionSpacing(FieldTileMetrics.spacing)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .readableContentWidth(AdaptiveLayout.formColumnWidth)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selectedPartnerIds.isEmpty {
                SplitNextButton(onTap: onNext)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // It would cover a checkbox; scrolling the list hides the keyboard too.
        .hidesFloatingKeyboardButton()
        .splitPeopleSheets(selectedPartnerUserIds: $selectedPartnerIds, showsPaywall: $showsPaywall, showsAddFriend: $showsAddFriend)
        .task { await connectionStore.refresh(userId: userId) }
    }
}
