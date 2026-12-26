import XCTest
@testable import Loam

final class PagedFetchTests: XCTestCase {
    /// A table behind a server that returns at most `cap` rows per request, ordered by value.
    private final class Server {
        var rows: [Int]
        let cap: Int
        let reportsCount: Bool
        var cursors: [Int?] = []

        init(rows: Int, cap: Int, reportsCount: Bool = true) {
            self.rows = Array(0..<rows)
            self.cap = cap
            self.reportsCount = reportsCount
        }

        func page(after last: Int?) -> (rows: [Int], remaining: Int?) {
            cursors.append(last)
            let left = rows.filter { row in last.map { row > $0 } ?? true }
            return (Array(left.prefix(cap)), reportsCount ? left.count : nil)
        }
    }

    private func fetch(_ server: Server) async throws -> [Int] {
        try await PagedFetch.all { server.page(after: $0) }
    }

    func testResultWithinTheCapTakesOneRequest() async throws {
        for count in [0, 1, 1000] {
            let server = Server(rows: count, cap: 1000)

            let rows = try await fetch(server)

            XCTAssertEqual(rows, server.rows)
            XCTAssertEqual(server.cursors.count, 1)
        }
    }

    func testReadsPastTheCapWhateverItIs() async throws {
        for cap in [1, 7, 500, 1000] {
            let server = Server(rows: 2345, cap: cap)

            let rows = try await fetch(server)

            XCTAssertEqual(rows, server.rows, "cap \(cap)")
            XCTAssertEqual(server.cursors.count, (2345 + cap - 1) / cap, "cap \(cap)")
        }
    }

    func testWithoutACountReadsUntilAnEmptyPage() async throws {
        let server = Server(rows: 25, cap: 10, reportsCount: false)

        let rows = try await fetch(server)

        XCTAssertEqual(rows, server.rows)
        XCTAssertEqual(server.cursors, [nil, 9, 19, 24])
    }

    func testDeletingAReadRowSkipsNothing() async throws {
        let server = Server(rows: 25, cap: 10)

        let rows = try await PagedFetch.all { (last: Int?) in
            if last != nil { server.rows.removeAll { $0 == 0 } }
            return server.page(after: last)
        }

        XCTAssertEqual(rows, Array(0..<25))
    }

    func testRowInsertedBetweenPagesDoesNotEndTheReadEarly() async throws {
        let server = Server(rows: 20, cap: 10)

        let rows = try await PagedFetch.all { (last: Int?) in
            if last == 9 { server.rows.append(20) }
            return server.page(after: last)
        }

        XCTAssertEqual(rows, Array(0...20))
    }

    func testAFailedPageFailsTheWholeRead() async {
        do {
            _ = try await PagedFetch.all { (last: Int?) -> (rows: [Int], remaining: Int?) in
                if last != nil { throw URLError(.timedOut) }
                return ([1], 2)
            }
            XCTFail("A partial result must not be returned")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }
}
