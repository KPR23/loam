import Security
import Supabase
import XCTest
@testable import Loam

final class SharedAuthStorageTests: XCTestCase {
    private let key = "sb-test-auth-token"
    private let session = Data("session".utf8)
    private let newer = Data("newer session".utf8)

    private var shared = FakeAuthStorage()
    private var legacy = FakeAuthStorage()

    private var storage: MigratingAuthStorage {
        MigratingAuthStorage(shared: shared, legacy: legacy)
    }

    func testExistingSessionMovesToTheSharedGroup() throws {
        legacy.values[key] = session

        XCTAssertEqual(try storage.retrieve(key: key), session)
        XCTAssertEqual(shared.values[key], session)
        XCTAssertNil(legacy.values[key])
        XCTAssertEqual(try storage.retrieve(key: key), session)
    }

    func testReadsDuringTheMoveAllFindTheSession() {
        for _ in 0..<200 {
            shared = FakeAuthStorage()
            legacy = FakeAuthStorage()
            legacy.values[key] = session
            let storage = self.storage

            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                XCTAssertEqual(try? storage.retrieve(key: key), session)
            }
        }
    }

    func testSharedSessionWinsOverAnOldCopy() throws {
        legacy.values[key] = session
        shared.values[key] = newer

        XCTAssertEqual(try storage.retrieve(key: key), newer)
        XCTAssertEqual(shared.values[key], newer)
    }

    func testFailedCopyKeepsTheSessionForTheNextLaunch() throws {
        legacy.values[key] = session
        shared.rejectsWrites = true

        XCTAssertEqual(try storage.retrieve(key: key), session)
        XCTAssertEqual(legacy.values[key], session)
    }

    func testNothingSavedReadsAsSignedOut() {
        XCTAssertNil(try? storage.retrieve(key: key))
        XCTAssertNil(shared.values[key])
    }

    func testStoringDropsTheOldCopy() throws {
        legacy.values[key] = session

        try storage.store(key: key, value: newer)

        XCTAssertEqual(shared.values[key], newer)
        XCTAssertNil(legacy.values[key])
    }

    func testSigningOutRemovesBothCopies() throws {
        shared.values[key] = newer
        legacy.values[key] = session

        try storage.remove(key: key)

        XCTAssertNil(shared.values[key])
        XCTAssertNil(legacy.values[key])
        XCTAssertNil(try? storage.retrieve(key: key))
    }

    /// The same move against the real keychain and the app's entitlements, which only a signed build has, so CI skips it.
    func testSessionMovesBetweenTheAppsKeychainGroups() throws {
        let own = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "LOAM_APP_KEYCHAIN_GROUP") as? String)
        let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "LOAM_SHARED_KEYCHAIN_GROUP") as? String)
        let legacy = KeychainLocalStorage(service: "app.loam.tests", accessGroup: own)
        let shared = KeychainLocalStorage(service: "app.loam.tests", accessGroup: group)
        try? legacy.remove(key: key)
        try? shared.remove(key: key)
        do {
            try legacy.store(key: key, value: session)
        } catch {
            throw XCTSkip("This build has no keychain entitlements: \(error)")
        }
        defer {
            try? legacy.remove(key: key)
            try? shared.remove(key: key)
        }

        let storage = MigratingAuthStorage(shared: shared, legacy: legacy)

        XCTAssertEqual(try storage.retrieve(key: key), session)
        XCTAssertEqual(try shared.retrieve(key: key), session)
        XCTAssertNil(try? legacy.retrieve(key: key))
    }
}

/// Behaves like the keychain: a missing item throws.
private final class FakeAuthStorage: AuthLocalStorage, @unchecked Sendable {
    struct Failure: Error {}

    var values: [String: Data] = [:]
    var rejectsWrites = false
    private let lock = NSLock()

    func store(key: String, value: Data) throws {
        if rejectsWrites { throw Failure() }
        lock.withLock { values[key] = value }
    }

    func retrieve(key: String) throws -> Data? {
        guard let value = lock.withLock({ values[key] }) else { throw Failure() }
        return value
    }

    func remove(key: String) throws {
        guard lock.withLock({ values.removeValue(forKey: key) }) != nil else { throw Failure() }
    }
}
