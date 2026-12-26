import Supabase
import XCTest
@testable import Loam

/// The requests the repository's writes send, answered by a stubbed URL session.
final class SupabaseExpenseRepositoryTests: XCTestCase {
    private typealias Write = (rpc: String, send: () async throws -> Void)

    private let savedId = UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!
    private var session: URLSession!
    private var repository: SupabaseExpenseRepository!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
        repository = SupabaseExpenseRepository(client: SupabaseClient(
            supabaseURL: URL(string: "https://example.supabase.co")!,
            supabaseKey: "test-key",
            options: SupabaseClientOptions(
                // A fixed token keeps the client away from the signed-in session and its refreshes.
                auth: .init(storage: EmptyAuthStorage(), accessToken: { "test-token" }),
                global: .init(session: session)
            )
        ))
    }

    override func tearDown() {
        session.invalidateAndCancel()
        super.tearDown()
    }

    func testDiscardingWritesSendOneWriteAndReadNothing() async throws {
        for write in discardingWrites() {
            StubURLProtocol.reset()
            StubURLProtocol.respond(200, "\"\(savedId)\"")

            try await write.send()

            XCTAssertEqual(StubURLProtocol.requests, ["POST \(write.rpc)"])
        }
    }

    func testDiscardingWritesThrowTheWritesError() async {
        for write in discardingWrites() {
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

    func testReturningExpenseWritesReadTheRowBack() async throws {
        let repository: SupabaseExpenseRepository = self.repository
        let expense = personalExpense(100)
        let rule = makeRule()
        let writes: [(rpc: String, send: () async throws -> ExpenseRecord)] = [
            ("save_expense", { try await repository.create(expense) }),
            ("create_recurring_expense", { try await repository.createRecurringExpense(expense, rule: rule) }),
            ("save_expense", { try await repository.update(expense) }),
            ("mark_expense_refunded", { try await repository.markRefunded(id: expense.id, refunded: true, expectedVersion: 1) }),
        ]
        for write in writes {
            StubURLProtocol.reset()
            StubURLProtocol.respond(200, "\"\(savedId)\"")
            StubURLProtocol.respond(200, """
            {"id":"\(savedId)","amount_minor":100,"currency":"PLN","category":"groceries",
             "spent_at":"2026-09-07","paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)"}
            """)

            let saved = try await write.send()

            XCTAssertEqual(saved.id, savedId)
            XCTAssertEqual(StubURLProtocol.requests, ["POST \(write.rpc)", "GET expense"])
        }
    }

    func testCreatingAnEditProposalReadsItBack() async throws {
        StubURLProtocol.respond(200, "\"\(savedId)\"")
        StubURLProtocol.respond(200, """
        {"id":"\(savedId)","expense_id":"\(savedId)","proposed_by":"\(TestUser.bob)","status":"pending",
         "amount_minor":100,"category":"groceries","spent_at":"2026-09-07","paid_by":"\(TestUser.alice)","shares":[]}
        """)

        let saved = try await repository.createEditProposal(makeProposal(), expenseId: savedId)

        XCTAssertEqual(saved.id, savedId)
        XCTAssertEqual(StubURLProtocol.requests, ["POST create_expense_edit_proposal", "GET expense_edit_proposal"])
    }

    private func discardingWrites() -> [Write] {
        let repository: SupabaseExpenseRepository = self.repository
        let expense = personalExpense(100)
        let rule = makeRule()
        let proposal = makeProposal()
        let savedId = self.savedId
        return [
            ("save_expense", { try await repository.createDiscardingResult(expense) }),
            ("create_recurring_expense", { try await repository.createRecurringExpenseDiscardingResult(expense, rule: rule) }),
            ("save_expense", { try await repository.updateDiscardingResult(expense) }),
            ("mark_expense_refunded", { try await repository.markRefundedDiscardingResult(id: expense.id, refunded: true, expectedVersion: 1) }),
            ("create_expense_edit_proposal", { try await repository.createEditProposalDiscardingResult(proposal, expenseId: savedId) }),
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
