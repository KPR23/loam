import AuthenticationServices
import SwiftUI

/// The one way into an account, on the sign-in screen and at the end of the demo.
struct AppleSignInButton: View {
    @EnvironmentObject private var authSession: AuthSession
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SignInWithAppleButton(.continue) { request in
            request.requestedScopes = [.fullName, .email]
            request.nonce = authSession.prepareAppleSignInNonce()
        } onCompletion: { result in
            Task { await finish(result) }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(height: 58)
        .clipShape(Capsule())
        // The button doesn't restyle itself when the appearance changes.
        .id(colorScheme)
    }

    private func finish(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                authSession.lastError = String(localized: "Sign in with Apple didn't finish. Try again.")
                return
            }
            await authSession.signInWithApple(credential: credential)
        case .failure(let error):
            // Simulator / no capability: fall back to demo for Phase 0.
            if !SupabaseConfig.isConfigured {
                authSession.signInDemo()
            } else {
                authSession.lastError = UserFacingError.message(for: error)
            }
        }
    }
}

struct SignInLegalNotice: View {
    var body: some View {
        Text(notice)
            .font(.footnote)
            .foregroundStyle(HomeTheme.secondary)
            .tint(HomeTheme.text)
            .multilineTextAlignment(.center)
    }

    private var notice: LocalizedStringKey {
        "By continuing, you agree to Loam's [Terms](\(LegalPages.termsOfUse.absoluteString)) and [Privacy Policy](\(LegalPages.privacyPolicy.absoluteString))."
    }
}
