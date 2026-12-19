// SidebarMotionTests — pure-function checks for the sidebar fly-in curve.

import XCTest
@testable import YourOwnAI

final class SidebarMotionTests: XCTestCase {
    /// easeOutBack must overshoot (>1) on the way out and land exactly at 1.
    func testEaseOutBackOvershootsAndSettles() {
        XCTAssertGreaterThan(Motion.SidebarRow.easeOutBack(0.7), 1.0)
        XCTAssertEqual(Motion.SidebarRow.easeOutBack(1.0), 1.0, accuracy: 1e-12)
        XCTAssertEqual(Motion.SidebarRow.easeOutBack(0.0), 0.0, accuracy: 1e-12)
    }

    /// Overshoot magnitude stays within the 8-12% band of the spec at peak.
    func testOvershootMagnitude() {
        var peak = 0.0
        var t = 0.0
        while t <= 1 {
            peak = max(peak, Motion.SidebarRow.easeOutBack(t))
            t += 0.001
        }
        XCTAssertGreaterThan(peak, 1.08, "expected the classic ~10% overshoot")
        XCTAssertLessThan(peak, 1.13, "overshoot must stay subtle")
    }

    /// Stagger caps at the first 10 rows.
    func testStaggerCap() {
        XCTAssertEqual(Motion.SidebarRow.delay(index: 0, reduceMotion: false), 0)
        XCTAssertEqual(
            Motion.SidebarRow.delay(index: 5, reduceMotion: false),
            5 * Motion.SidebarRow.stagger,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            Motion.SidebarRow.delay(index: 50, reduceMotion: false),
            9 * Motion.SidebarRow.stagger,
            accuracy: 1e-9
        )
        XCTAssertEqual(Motion.SidebarRow.delay(index: 5, reduceMotion: true), 0)
    }
}
