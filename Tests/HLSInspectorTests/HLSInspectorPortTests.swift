import Network
import XCTest
@testable import HLSInspector

final class HLSInspectorPortTests: XCTestCase {
    /// Port 8765 taken (e.g. a second simulator) -> the proxy must fall back to a free port, not give up.
    func testFallsBackToAnyPortWhenPreferredIsTaken() throws {
        // Hold 8765 ourselves. If something else already holds it, this listener fails, which is just as good.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: HLSInspector.preferredPort)
        let blocker = try NWListener(using: parameters)
        let settled = expectation(description: "blocker settled")
        blocker.stateUpdateHandler = { state in
            if case .ready = state { settled.fulfill() }
            if case .failed = state { settled.fulfill() }
        }
        blocker.newConnectionHandler = { $0.cancel() }
        blocker.start(queue: .global())
        wait(for: [settled], timeout: 2)
        defer { blocker.cancel() }

        HLSInspector.start(logLevel: .none, dashboard: .localhost)
        let mapper = try XCTUnwrap(HLSInspector.shared.startIfNeeded(), "proxy did not start")
        XCTAssertNotEqual(mapper.port, HLSInspector.preferredPort.rawValue)
    }
}
