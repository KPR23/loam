import Foundation
import LocalAuthentication

/// How this iPhone proves it's the owner: the biometric it has set up, or just the passcode.
enum DeviceUnlockMethod: Equatable {
    case faceID
    case touchID
    case opticID
    case passcode
    /// No passcode is set, so iOS can't lock anything.
    case unavailable

    var title: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .passcode, .unavailable: String(localized: "Passcode")
        }
    }

    var symbolName: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        case .passcode, .unavailable: "lock"
        }
    }
}

enum DeviceAuthenticationResult: Equatable {
    case success
    /// Cancelled or not recognized; the lock stays as it was.
    case failed
    /// The passcode was removed, so iOS can no longer check who's holding the phone.
    case unavailable
}

@MainActor
protocol DeviceAuthenticating {
    func unlockMethod() -> DeviceUnlockMethod
    func authenticate(reason: String) async -> DeviceAuthenticationResult
}

struct LocalDeviceAuthenticator: DeviceAuthenticating {
    func unlockMethod() -> DeviceUnlockMethod {
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) {
            switch context.biometryType {
            case .faceID: return .faceID
            case .touchID: return .touchID
            case .opticID: return .opticID
            case .none: break
            @unknown default: break
            }
        }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? .passcode : .unavailable
    }

    func authenticate(reason: String) async -> DeviceAuthenticationResult {
        // Falls back to the passcode when Face ID fails or isn't set up.
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .success : .failed
        } catch let error as LAError where error.code == .passcodeNotSet {
            return .unavailable
        } catch {
            return .failed
        }
    }
}
