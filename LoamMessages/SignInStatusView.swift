import SwiftUI

/// A placeholder until the extension can send expenses.
struct SignInStatusView: View {
    let account: SignedInAccount?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: account == nil ? "person.crop.circle.badge.questionmark" : "person.crop.circle.badge.checkmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                if let account {
                    Text("Signed in as \(account.name)")
                } else {
                    Text("Open Loam to sign in.")
                }
            }
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
        }
    }
}
