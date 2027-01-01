import Foundation

/// Something counted without an account or device ID. Its own ID is random and used once, and it carries
/// only the day, since the exact time could be matched to when an account signed in.
struct DemoCount: Codable, Equatable {
    /// PostHog's address for a single event. The SDK uses others, so only demo counts go here.
    static let path = "i/v0/e/"

    let id: UUID
    let event: String
    let properties: [String: Bool]
    let date: Date

    func body(projectToken: String) -> [String: Any] {
        let options = ["$process_person_profile": false, "$geoip_disable": true]
        return [
            "api_key": projectToken,
            "uuid": id.uuidString.lowercased(),
            "event": event,
            "distinct_id": id.uuidString.lowercased(),
            "timestamp": date.formatted(.iso8601.year().month().day()) + "T00:00:00Z",
            "properties": properties.merging(options) { $1 },
        ]
    }
}

/// How many people try the demo, and how many of them then sign in. Most who leave never get to the
/// analytics question, so both are sent without it, at most one of each per install. What someone did
/// in the demo stays on the device until they have an account and opt in, like `OnboardingProgress`.
@MainActor
final class DemoReport {
    static let shared = DemoReport()

    private struct Saved: Codable {
        var hasTried = false
        var hasSignedIn = false
        var tourStep = 0
        var addedExpense = false
        var isReported = false
        /// Not sent yet, such as after trying the demo offline.
        var waiting: [DemoCount] = []
    }

    private static let key = "loam.demoReport"

    private let defaults: UserDefaults
    private let send: (DemoCount) async -> Bool
    /// The last round of sending, which waits for the ones before it.
    private(set) var sending: Task<Void, Never>?
    private var saved: Saved {
        didSet { defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key) }
    }

    /// `send` returns false when the count should be tried again later.
    init(defaults: UserDefaults = .standard, send: @escaping (DemoCount) async -> Bool = Telemetry.send) {
        self.defaults = defaults
        self.send = send
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    func started() {
        guard !saved.hasTried else { return }
        saved.hasTried = true
        count("demo started")
    }

    func reached(_ step: DemoTour.Step) {
        saved.tourStep = max(saved.tourStep, step.rawValue + 1)
    }

    func addedExpense() {
        saved.addedExpense = true
    }

    /// Only the first sign-in after the demo counts. `fromDemo` is false for someone who left the demo and signed in later.
    func signedIn(createdAt: Date, at signInDate: Date?, fromDemo: Bool) {
        guard saved.hasTried, !saved.hasSignedIn else { return }
        saved.hasSignedIn = true
        // The server sets both times, so an account made by this sign-in has them together.
        let isNewAccount = signInDate.map { $0.timeIntervalSince(createdAt) < 60 } ?? false
        count("demo converted", ["new_account": isNewAccount, "from_demo": fromDemo])
    }

    /// What the person did in the demo, once, for an account that opted in.
    func takeSummary() -> ProductEvent? {
        guard saved.hasTried, !saved.isReported else { return nil }
        saved.isReported = true
        return .demoTried(tourStep: saved.tourStep, addedExpense: saved.addedExpense)
    }

    func sendWaiting() {
        let previous = sending
        sending = Task {
            await previous?.value
            await sendAll()
        }
    }

    private func sendAll() async {
        while let next = saved.waiting.first {
            guard await send(next) else { return }
            saved.waiting.removeAll { $0.id == next.id }
        }
    }

    private func count(_ event: String, _ properties: [String: Bool] = [:]) {
        saved.waiting.append(DemoCount(id: UUID(), event: event, properties: properties, date: Date()))
        sendWaiting()
    }
}
