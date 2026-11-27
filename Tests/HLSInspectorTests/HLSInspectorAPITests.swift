import XCTest
@testable import HLSInspector

final class HLSInspectorAPITests: XCTestCase {
    func testRoutes() throws {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "cdn.example.com"
        components.path = "/live/a.m3u8"
        let url = components.url!
        var failed = HLSExchangeRecord(id: 7, method: "GET", url: url, requestHeaders: [])
        failed.error = "timed out"
        let session = HLSStore.Session(id: 2, url: url, startedAt: Date(), lastActivity: Date(), records: [failed])
        let api = { HLSStore.api($0, sessions: [session], now: Date()) }

        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: api("/__inspector").body) as? [[String: Any]])
        XCTAssertEqual(list.first?["id"] as? Int, 2)
        XCTAssertEqual(list.first?["failed"] as? Int, 1)
        XCTAssertEqual(list.first?["active"] as? Bool, true)

        let detail = try XCTUnwrap(JSONSerialization.jsonObject(with: api("/__inspector/sessions/2").body) as? [String: Any])
        let records = try XCTUnwrap(detail["records"] as? [[String: Any]])
        XCTAssertEqual(records.first?["error"] as? String, "timed out")

        let log = String(decoding: api("/__inspector/records/7").body, as: UTF8.self)
        XCTAssertTrue(log.hasPrefix("┌─ #7 ❌ ERR GET"))

        XCTAssertTrue(String(decoding: api("/__inspector/records/7/curl").body, as: UTF8.self).hasPrefix("curl -v 'https://cdn.example.com/live/a.m3u8'"))
        XCTAssertEqual(api("/__inspector/records/7/playlist").status, 404) // no playlist body recorded
        XCTAssertTrue(String(decoding: api("/__inspector/sessions/2/log").body, as: UTF8.self).hasPrefix("Session #2"))
        XCTAssertEqual(api("/__inspector/ui").type, "text/html; charset=utf-8")
        XCTAssertTrue(String(decoding: api("/__inspector/ui?x=1").body, as: UTF8.self).contains("/__inspector/ui/dashboard.js"))
        XCTAssertEqual(api("/__inspector/ui/dashboard.css").type, "text/css; charset=utf-8")
        XCTAssertEqual(api("/__inspector/ui/dashboard.js").status, 200)
        XCTAssertEqual(api("/__inspector/ui/Info.plist").status, 404) // only the dashboard files

        XCTAssertEqual(api("/__inspector/sessions/9").status, 404)
        XCTAssertEqual(api("/__inspector/nope").status, 404)
    }
}
