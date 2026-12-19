// M0 smoke tests: prove the Rust core links and the test host boots.
// Sandbox runtime behavior is verified on-device; these tests never boot it.

import XCTest
@testable import YourOwnAI

final class YoaCoreSmokeTests: XCTestCase {
    func testCoreVersionReportsCrate() {
        let version = YoaCoreService.shared.core.coreVersion()
        XCTAssertTrue(version.hasPrefix("yoa-core v"), "unexpected core version: \(version)")
    }
}
