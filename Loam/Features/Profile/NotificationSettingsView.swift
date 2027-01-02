import SwiftUI
import UIKit

struct NotificationSettingsView: View {
    @EnvironmentObject private var pushStore: PushNotificationStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            permissionSection
            Section {
                ForEach(NotificationCategory.allCases) { category in
                    Toggle(isOn: binding(for: category)) {
                        ListRow(Text(category.title), mark: ListMark(.icon(category.symbolName)), detail: Text(category.detail))
                    }
                    .tint(HomeTheme.accentFill)
                }
            } header: {
                Text("Notify me about")
            }
            .listRowCard()
            .disabled(pushStore.permission != .allowed || pushStore.preferencesState != .loaded)

            if pushStore.preferencesState == .failed {
                Section {
                    Text("Couldn't load your notification settings.")
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await pushStore.loadPreferences() } }
                }
                .listCardRow()
            }
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await pushStore.refreshPermission()
            if pushStore.preferencesState != .loaded { await pushStore.loadPreferences() }
        }
        // Coming back from iOS Settings, where the permission may have changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await pushStore.refreshPermission() } }
        }
    }

    @ViewBuilder
    private var permissionSection: some View {
        switch pushStore.permission {
        case .notDetermined:
            Section {
                Button("Allow notifications") { Task { await pushStore.requestPermission() } }
            }
            .listCardRow()
        case .denied:
            Section {
                ListRow("Notifications are off for Loam", symbol: "bell.slash")
                    .listRowInsets(HomeTheme.rowInsets)
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            .listCardRow()
        case .allowed, .unknown:
            EmptyView()
        }
    }

    private func binding(for category: NotificationCategory) -> Binding<Bool> {
        Binding(
            get: { pushStore.preferences[category] },
            set: { enabled in Task { await pushStore.setPreference(category, enabled: enabled) } }
        )
    }
}
