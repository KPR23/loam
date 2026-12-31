import Foundation
import Sentry

/// Sends stable operation labels only; never pass backend errors or user content here.
enum LoamErrorCapture {
    static func capture(_ event: String) {
        let error = NSError(
            domain: "Loam.ManualCapture.\(event)",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: event]
        )
        SentrySDK.capture(error: error)
    }

    @discardableResult
    static func withCapture<Value>(
        _ event: String,
        ignoring isExpected: (Error) -> Bool = { _ in false },
        operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch {
            if !isCancellation(error) && !isExpected(error) {
                capture(event)
            }
            throw error
        }
    }

    /// Cancelled requests, and ones that couldn't reach the server, aren't failures worth reporting.
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Connectivity.isOfflineError(error)
    }
}
