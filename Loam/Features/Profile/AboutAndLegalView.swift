import SafariServices
import SwiftUI

/// The app's version and the legal pages.
struct AboutAndLegalView: View {
    @State private var webDestination: WebDestination?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    AboutAppView()
                } label: {
                    ListRow("About the app", symbol: "app.badge")
                }
                Button {
                    webDestination = .privacyPolicy
                } label: {
                    ListRow("Privacy Policy", symbol: "hand.raised")
                }
                .accessibilityHint("Opens Loam's privacy policy")
                Button {
                    webDestination = .termsOfUse
                } label: {
                    ListRow("Terms of Use", symbol: "doc.text")
                }
                .accessibilityHint("Opens Loam's terms of use")
            }
            .listRowCard()
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background)
        .navigationTitle("About & legal")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $webDestination) { destination in
            SafariView(url: destination.url)
                .ignoresSafeArea()
        }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: configuration)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// The app's version screen.
private struct AboutAppView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "app.badge")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(HomeTheme.secondary)
                    .accessibilityHidden(true)
                Text("Money, kept simple.")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                Text("Loam keeps track of what you spend and what you share. Split an expense with a friend and you both see who owes whom, so settling up is easy.\n\nOnly you and the friends you split an expense with can see it.\n\n\(ProfileView.version)")
                    .font(.body)
                    .foregroundStyle(HomeTheme.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(32)
            .padding(.top, 48)
        }
        .readableContentWidth()
        .background(HomeTheme.background)
        .navigationTitle("About the app")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Pages Profile opens in an in-app browser.
private enum WebDestination: String, Identifiable {
    case privacyPolicy
    case termsOfUse

    var id: String { rawValue }

    var url: URL {
        switch self {
        case .privacyPolicy:
            LegalPages.privacyPolicy
        case .termsOfUse:
            LegalPages.termsOfUse
        }
    }
}
