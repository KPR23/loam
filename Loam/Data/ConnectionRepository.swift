import Foundation

struct ConnectionInvitation: Equatable, Sendable {
    let code: String
    let expiresAt: Date
}
