import XCTest
@testable import JarvisCore

final class ExpectedEffectsTests: XCTestCase {
    func testStreamEditRequiresReceiptForPostStreamSubmit() {
        var effects = ExpectedEffects<Int>()
        effects.verified(12)
        effects.record(op: "type_text", failed: false, point: nil, mutatingUI: true)
        effects.record(op: "wait_ms", failed: false, point: nil, mutatingUI: false)
        effects.observedDesktop()
        for op in ["key", "hotkey", "click", "ax_press", "ocr_click", "replace_selection"] {
            XCTAssertEqual(effects.prerequisite(for: op), 12)
        }
        effects.record(op: "key", failed: false, point: nil, mutatingUI: true)
        XCTAssertNil(effects.prerequisite(for: "key"))
    }

    func testClickEvidenceOnlyReusedUntilNextMutationOrRefresh() {
        var effects = ExpectedEffects<Int>()
        let point = CGPoint(x: 18, y: 42)
        effects.record(op: "click", failed: false, point: point, mutatingUI: true)
        XCTAssertEqual(effects.focusPoint, point)
        effects.verified(33)
        XCTAssertNil(effects.focusPoint)
        effects.record(op: "ocr_click", failed: false, point: point, mutatingUI: true)
        effects.observedDesktop()
        XCTAssertNil(effects.focusPoint)
    }

    func testFailedStepRequiresReobservationAndDoesNotConsumeEdit() {
        var effects = ExpectedEffects<Int>()
        effects.verified(1)
        effects.record(op: "click", failed: true, point: .zero, mutatingUI: true)
        XCTAssertTrue(effects.needsObservation)
        XCTAssertNil(effects.focusPoint)
        effects.observedDesktop()
        XCTAssertFalse(effects.needsObservation)
        XCTAssertEqual(effects.prerequisite(for: "key"), 1)
    }
}
