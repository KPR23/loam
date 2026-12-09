import Foundation
import Supabase

/// Who is signed in to the app, read from the session it keeps in the shared keychain group.
struct SignedInAccount {
    let userId: UUID
    let accessToken: String
    /// The app renews the session, never the extension: two refreshes with the same refresh token
    /// would make the server revoke it and sign the app out.
    let isExpired: Bool

    /// Reads the saved session as it is, without a Supabase client, which would refresh an expired token.
    static var current: SignedInAccount? {
        guard let data = try? SharedAuthStorage.forExtension().retrieve(key: SupabaseConfig.sessionStorageKey),
              let session = try? JSONDecoder().decode(Session.self, from: data) else { return nil }
        return SignedInAccount(userId: session.user.id, accessToken: session.accessToken, isExpired: session.isExpired)
    }
}
