import Foundation

/// Reads every row of a query whose response the server may cap (PostgREST's `max_rows`).
enum PagedFetch {
    /// `page` returns rows in a total, unchanging order, starting after `last`, along with how many rows
    /// match from there on. A result that fits in one response costs one request.
    ///
    /// Pages continue from a row rather than an offset, so a row deleted between two pages cannot make the
    /// next one skip another. The cap is never assumed: reading stops once a page holds everything that
    /// was left, or comes back empty.
    static func all<Row>(
        isolation: isolated (any Actor)? = #isolation,
        page: (_ last: Row?) async throws -> (rows: [Row], remaining: Int?)
    ) async throws -> [Row] {
        var result: [Row] = []
        while true {
            let response = try await page(result.last)
            result += response.rows
            if response.rows.isEmpty || response.remaining.map({ response.rows.count >= $0 }) == true {
                return result
            }
        }
    }
}
