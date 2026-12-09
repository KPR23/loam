import SwiftUI

/// Shown when the app has no sign-in to share.
struct SignInStatusView: View {
    var needsRefresh = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(needsRefresh ? "Open Loam to refresh your sign-in." : "Open Loam to sign in.")
            }
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
        }
    }
}
