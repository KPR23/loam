import Foundation

/// A message for the toast about changes kept on the device.
struct OfflineNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        case savedOffline
        case wentOffline
        case synced
        case failed
    }

    let id = UUID()
    let kind: Kind
    let message: String

    // Each notice is new, so a second one restarts the toast's timer.
    static var savedOffline: OfflineNotice {
        OfflineNotice(kind: .savedOffline, message: String(localized: "Saved on this device. It will sync when you're back online."))
    }

    static var willRetry: OfflineNotice {
        OfflineNotice(kind: .savedOffline, message: String(localized: "Couldn't reach Loam. Saved on this device and trying again shortly."))
    }

    static var wentOffline: OfflineNotice {
        OfflineNotice(kind: .wentOffline, message: String(localized: "You're offline. Changes will sync when you're back online."))
    }

    static func synced(_ count: Int) -> OfflineNotice {
        OfflineNotice(kind: .synced, message: count == 1 ? String(localized: "Back online. Your change is synced.") : String(localized: "Back online. \(count) changes are synced."))
    }

    static func failed(_ message: String) -> OfflineNotice {
        OfflineNotice(kind: .failed, message: message)
    }

    @MainActor var toast: Toast {
        switch kind {
        case .savedOffline: .info(message)
        case .wentOffline: .warning(message)
        case .synced: .success(message)
        case .failed: .error(message)
        }
    }
}
