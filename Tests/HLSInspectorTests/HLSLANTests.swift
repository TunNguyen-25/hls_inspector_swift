import XCTest
@testable import HLSInspector

final class HLSLANTests: XCTestCase {
    func testAuthorize() {
        let auth = { HLSLAN.authorize(target: $0, headers: $1, token: "abc") }

        guard case .granted(let cookie?) = auth("/__inspector/ui?t=abc", []) else { return XCTFail("query token") }
        XCTAssertTrue(cookie.hasPrefix("hlsi_token=abc; Path=/__inspector;"))

        XCTAssertEqual(auth("/__inspector/sessions/1", [("Cookie", "x=1; hlsi_token=abc")]), .granted(setCookie: nil))
        XCTAssertEqual(auth("/__inspector/ui", []), .denied)
        XCTAssertEqual(auth("/__inspector/ui?t=wrong", []), .denied)
        XCTAssertEqual(auth("/__inspector", [("Cookie", "hlsi_token=abcd")]), .denied)
    }

    func testLocalAddressesAreIPv4() {
        for ip in HLSLAN.localIPv4Addresses() {
            XCTAssertEqual(ip.split(separator: ".").count, 4, ip)
        }
    }
}
