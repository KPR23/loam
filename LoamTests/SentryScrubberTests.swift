import Sentry
import XCTest
@testable import Loam

final class SentryScrubberTests: XCTestCase {
    func testQueriesAndScreenTitlesAreDropped() {
        let data = SentryScrubber.scrubbed([
            "url": "https://project.supabase.co/rest/v1/profile",
            "http.query": "select=avatar_path&id=eq.BFA87D17-0000-4000-8000-C720E15145C2",
            "title": "Philip",
            "method": "GET",
            "status_code": 200,
        ])
        XCTAssertEqual(Set(data.keys), ["url", "method", "status_code"])
        XCTAssertEqual(data["url"] as? String, "https://project.supabase.co/rest/v1/profile")
    }

    func testAccountIdsAreTakenOutOfAddresses() {
        XCTAssertEqual(
            SentryScrubber.withoutIds("https://api.revenuecat.com/v1/subscribers/bfa87d17-0000-4000-8000-c720e15145c2/offerings"),
            "https://api.revenuecat.com/v1/subscribers/<id>/offerings"
        )
        for anonymous in ["$RCAnonymousID:3b66a2bec8d64ddb", "%24RCAnonymousID%3A3b66a2bec8d64ddb"] {
            XCTAssertEqual(SentryScrubber.withoutIds("https://api.revenuecat.com/v1/subscribers/\(anonymous)"),
                           "https://api.revenuecat.com/v1/subscribers/<id>")
        }
    }

    func testTheCallbacksCleanWhatSentryStores() throws {
        let crumb = Breadcrumb(level: .info, category: "http")
        crumb.data = ["url": "https://example.com/bfa87d17-0000-4000-8000-c720e15145c2", "http.query": "id=eq.1"]
        let cleaned = try XCTUnwrap(SentryScrubber.scrub(crumb)?.data)
        XCTAssertEqual(cleaned as? [String: String], ["url": "https://example.com/<id>"])

        let request = SentryRequest()
        request.url = "https://example.com/bfa87d17-0000-4000-8000-c720e15145c2"
        request.queryString = "id=eq.1"
        request.fragment = "part"
        request.method = "GET"
        let event = Event()
        event.request = request
        let sent = try XCTUnwrap(SentryScrubber.scrub(event)?.request)
        XCTAssertEqual(sent.url, "https://example.com/<id>")
        XCTAssertNil(sent.queryString)
        XCTAssertNil(sent.fragment)
        XCTAssertEqual(sent.method, "GET")
    }

    func testDemoCountsLeaveNoTrace() {
        let address = "https://eu.i.posthog.com/" + DemoCount.path
        let crumb = Breadcrumb(level: .info, category: "http")
        crumb.data = ["url": address]
        XCTAssertNil(SentryScrubber.scrub(crumb))

        let event = Event()
        event.request = SentryRequest()
        event.request?.url = address
        XCTAssertNil(SentryScrubber.scrub(event))
    }
}
