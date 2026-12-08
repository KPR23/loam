import Foundation
import Supabase

/// Who is signed in to the app, read from the session it keeps in the shared keychain group.
struct SignedInAccount {
    /// The display name, or the email of an account that has none.
    let name: String

    /// Reads the saved session as it is, without a Supabase client. A client refreshes an expired
    /// token as soon as it starts, and a second process doing that beside the app can end up with the
    /// session removed, which signs the app out.
    static var current: SignedInAccount? {
        guard let data = try? SharedAuthStorage.forExtension().retrieve(key: SupabaseConfig.sessionStorageKey),
              let user = (try? JSONDecoder().decode(Session.self, from: data))?.user else { return nil }
        let displayName = user.userMetadata["full_name"]?.stringValue ?? ""
        return SignedInAccount(name: displayName.isEmpty ? user.email ?? "" : displayName)
    }
}
