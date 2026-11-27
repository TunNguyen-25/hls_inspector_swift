import XCTest
@testable import HLSInspector

final class HLSDashboardTests: XCTestCase {
    func testDashboardFilesLoadFromPackageBundle() {
        for name in ["dashboard.html", "dashboard.css", "dashboard.js", "i18n.js"] {
            let file = HLSStore.dashboardFile(name)
            XCTAssertEqual(file?.0, 200, name)
            XCTAssertFalse(file?.2.isEmpty ?? true, name)
        }
        XCTAssertNil(HLSStore.dashboardFile("Package.swift"))
    }
}
