// Unit tests for the pass-4 model switcher helpers.

import XCTest
@testable import YourOwnAI

final class ModelSwitcherTests: XCTestCase {
    func testParseRoundtrip() {
        let key = ModelSwitcherStore.key("profile-1", "gpt-4o")
        let parsed = ModelSwitcherStore.parse(key)
        XCTAssertEqual(parsed?.profileID, "profile-1")
        XCTAssertEqual(parsed?.model, "gpt-4o")
    }

    func testParseModelContainingPipePrefix() {
        // model ids with "|" keep everything after the first pipe
        let parsed = ModelSwitcherStore.parse("p|we|ird")
        XCTAssertEqual(parsed?.profileID, "p")
        XCTAssertEqual(parsed?.model, "we|ird")
    }

    func testParseRejectsMalformedKeys() {
        XCTAssertNil(ModelSwitcherStore.parse("nodelimiter"))
        XCTAssertNil(ModelSwitcherStore.parse("|model"))
        XCTAssertNil(ModelSwitcherStore.parse("profile|"))
    }

    func testContextLabelFormatting() {
        XCTAssertEqual(ModelSwitcherSheet.contextLabel(131_072), "131K")
        XCTAssertEqual(ModelSwitcherSheet.contextLabel(1_000_000), "1M")
        XCTAssertEqual(ModelSwitcherSheet.contextLabel(8192), "8.2K")
        XCTAssertEqual(ModelSwitcherSheet.contextLabel(512), "512")
    }

    func testProfileHueDeterministic() {
        XCTAssertEqual(profileHue("abc"), profileHue("abc"))
        XCTAssertNotEqual(profileHue("abc"), profileHue("abd"))
    }
}
