import Foundation
import Supabase

enum SupabaseClientProvider {
    enum Device: String, CaseIterable {
        case main
        #if DEBUG
        case julia
        case philip
        #endif
    }

    private static let lock = NSLock()
    private static var selectedDevice: Device = .main

    static var activeDevice: Device {
        lock.lock()
        defer { lock.unlock() }
        return selectedDevice
    }

    static var shared: SupabaseClient? {
        client(for: activeDevice)
    }

    static func activate(_ device: Device) {
        lock.lock()
        selectedDevice = device
        lock.unlock()
    }

    static func client(for device: Device) -> SupabaseClient? {
        switch device {
        case .main:
            return mainClient
        #if DEBUG
        case .julia:
            return juliaClient
        case .philip:
            return philipClient
        #endif
        }
    }

    private static let mainClient = makeClient(storageSuffix: nil)
    #if DEBUG
    private static let juliaClient = makeClient(storageSuffix: "loam-testing-julia")
    private static let philipClient = makeClient(storageSuffix: "loam-testing-philip")
    #endif

    private static func makeClient(storageSuffix: String?) -> SupabaseClient? {
        guard SupabaseConfig.isConfigured,
              let url = URL(string: SupabaseConfig.url) else {
            return nil
        }

        let storageKey = storageSuffix.map { "\(SupabaseConfig.sessionStorageKey)-\($0)" }
            ?? SupabaseConfig.sessionStorageKey

        return SupabaseClient(
            supabaseURL: url,
            supabaseKey: SupabaseConfig.anonKey,
            options: SupabaseClientOptions(auth: authOptions(storageKey: storageKey))
        )
    }

    private static func authOptions(storageKey: String) -> SupabaseClientOptions.AuthOptions {
        #if DEBUG
        // The Keychain refuses writes from the unsigned builds CI makes, so a UI-test run keeps the session in memory.
        if LaunchEnvironment.isUITesting {
            return .init(
                storage: InMemoryAuthStorage(),
                storageKey: storageKey,
                emitLocalSessionAsInitialSession: true
            )
        }
        #endif
        return .init(
            storage: SharedAuthStorage.forApp(),
            storageKey: storageKey,
            emitLocalSessionAsInitialSession: true
        )
    }
}

#if DEBUG
extension TestAccount {
    /// The client that keeps this account's session apart from the main one.
    var device: SupabaseClientProvider.Device {
        switch self {
        case .julia: .julia
        case .philip: .philip
        }
    }
}

private final class InMemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }

    func retrieve(key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func remove(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = nil
    }
}
#endif
