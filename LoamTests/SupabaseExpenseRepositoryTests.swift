import Supabase
import XCTest
@testable import Loam

/// The requests the repository's writes send, answered by a stubbed URL session.
final class SupabaseExpenseRepositoryTests: XCTestCase {
    private typealias Write = (rpc: String, send: () async throws -> Void)

    private let savedId = UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!
    private var session: URLSession!
    private var client: SupabaseClient!
    private var repository: SupabaseExpenseRepository!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
        client = SupabaseClient(
            supabaseURL: URL(string: "https://example.supabase.co")!,
            supabaseKey: "test-key",
            options: SupabaseClientOptions(
                // A fixed token keeps the client away from the signed-in session and its refreshes.
                auth: .init(storage: EmptyAuthStorage(), accessToken: { "test-token" }),
                global: .init(session: session)
            )
        )
        repository = SupabaseExpenseRepository(client: client)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        super.tearDown()
    }

    func testWritesSendOneRequestAndReadNothing() async throws {
        for write in writes() {
            StubURLProtocol.reset()
            StubURLProtocol.respond(200, "\"\(savedId)\"")

            try await write.send()

            XCTAssertEqual(StubURLProtocol.requests, ["POST \(write.rpc)"])
        }
    }

    func testBalancesOfAnotherAccountAreNeverReturned() async throws {
        let (me, stranger) = (TestUser.alice, TestUser.bob)
        StubURLProtocol.respond(200, "[]")
        let mine = try await SupabaseBalanceRepository(client: client, signedInUser: { me }).fetchHistory(for: me, personId: stranger)
        XCTAssertTrue(mine.isEmpty)

        // Someone else signs in while each request runs.
        let switching = SupabaseBalanceRepository(client: client, signedInUser: { StubURLProtocol.requests.isEmpty ? me : stranger })
        let loads: [() async throws -> Void] = [
            { _ = try await switching.fetchBalances(for: me) },
            { _ = try await switching.fetchHistory(for: me, personId: stranger) },
        ]
        for load in loads {
            StubURLProtocol.reset()
            for _ in 0..<3 { StubURLProtocol.respond(200, "[]") }
            do {
                try await load()
                XCTFail("Returned another account's balances")
            } catch is CancellationError {}
            XCTAssertFalse(StubURLProtocol.requests.isEmpty)
        }

        // And nothing is asked for once they have.
        StubURLProtocol.reset()
        do {
            _ = try await SupabaseBalanceRepository(client: client, signedInUser: { stranger }).fetchBalances(for: me)
            XCTFail("Asked for another account's balances")
        } catch is CancellationError {}
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testWritesThrowTheServersError() async {
        for write in writes() {
            StubURLProtocol.reset()
            StubURLProtocol.respond(400, #"{"code":"P0001","message":"Expense not found"}"#)

            do {
                try await write.send()
                XCTFail("\(write.rpc) should throw")
            } catch {
                XCTAssertEqual((error as? PostgrestError)?.code, "P0001", write.rpc)
            }
            XCTAssertEqual(StubURLProtocol.requests, ["POST \(write.rpc)"])
        }
    }

    private func writes() -> [Write] {
        let repository: SupabaseExpenseRepository = self.repository
        let expense = personalExpense(100)
        let rule = makeRule()
        let proposal = makeProposal()
        return [
            ("save_expense", { try await repository.create(expense) }),
            ("create_recurring_expense", { try await repository.createRecurringExpense(expense, rule: rule) }),
            ("save_expense", { try await repository.update(expense) }),
            ("mark_expense_refunded", { try await repository.markRefunded(id: expense.id, refunded: true, expectedVersion: 1) }),
            ("create_expense_edit_proposal", { try await repository.createEditProposal(proposal) }),
        ]
    }

    private func makeRule() -> RecurringRuleRecord {
        RecurringRuleRecord(
            ownerUserId: TestUser.alice,
            amountMinor: 100,
            category: .groceries,
            intervalUnit: .month,
            startDate: Date()
        )
    }

    private func makeProposal() -> ExpenseEditProposal {
        ExpenseEditProposal(
            expenseId: savedId,
            proposedBy: TestUser.bob,
            amountMinor: 100,
            category: .groceries,
            spentAt: Date(),
            paidBy: TestUser.alice,
            shares: [ExpenseShareRecord(userId: TestUser.alice, amountMinor: 100)]
        )
    }
}

private struct EmptyAuthStorage: AuthLocalStorage {
    func store(key: String, value: Data) throws {}
    func retrieve(key: String) throws -> Data? { nil }
    func remove(key: String) throws {}
}

/// Answers requests with the queued responses in order, and records each one as "METHOD name".
private final class StubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [(status: Int, body: String)] = []
    private static var recorded: [String] = []

    static var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        responses = []
        recorded = []
    }

    static func respond(_ status: Int, _ body: String) {
        lock.lock()
        defer { lock.unlock() }
        responses.append((status, body))
    }

    /// Records the request and takes its response. A request nobody expected gets a 500,
    /// which PostgREST doesn't retry.
    private static func answer(_ request: URLRequest) -> (status: Int, body: String) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append("\(request.httpMethod ?? "") \(request.url?.lastPathComponent ?? "")")
        return responses.isEmpty ? (500, "") : responses.removeFirst()
    }

    override static func canInit(with request: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let answer = Self.answer(request)
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
