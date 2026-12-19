import XCTest
@testable import JarvisCore

final class ExpectedEffectsTests: XCTestCase {
    func testLocalTypeChecksOnlyPayloadForChaining() {
        XCTAssertEqual(JarvisOrchestrator.localTypePayload("type hello"), "hello")
        XCTAssertEqual(JarvisOrchestrator.localTypePayload("Type High  effort!"), "High  effort!")
        for command in ["type ", "type into the chat hi", "type in a box", "type hello then press enter",
                        "type hello and click Send", "type hi; open Mail", "dictate hello"] {
            XCTAssertNil(JarvisOrchestrator.localTypePayload(command), command)
        }
    }

    func testReturnPermissionIsNotInferredFromPayloadAndIsConsumedOnce() {
        typealias Chain = ExpectedEffects<Int>
        XCTAssertTrue(Chain.isReturn(["cmd+Enter"]))
        XCTAssertTrue(Chain.isReturn(["shift", "return"]))
        XCTAssertFalse(Chain.isReturn(["cmd", "a"]))
        XCTAssertTrue(Chain.isReturn(["kp_enter"]))
        XCTAssertFalse(Chain.explicitSubmit("type send it tomorrow", searchField: false))
        XCTAssertFalse(Chain.explicitSubmit("send Alex a message, actually just draft it", searchField: false))
        XCTAssertFalse(Chain.explicitSubmit("search for trains\ncancel", searchField: true))
        XCTAssertFalse(Chain.explicitSubmit("search for trains but never press Enter", searchField: true))
        XCTAssertFalse(Chain.explicitSubmit("search for trains without submitting", searchField: true))
        XCTAssertFalse(Chain.explicitSubmit("search for trains, dont hit return", searchField: true))
        XCTAssertFalse(Chain.explicitSubmit("search for trains\rhold on", searchField: true))
        XCTAssertFalse(Chain.explicitSubmit("Search the site for trains", searchField: false))
        XCTAssertTrue(Chain.explicitSubmit("Search the site for trains", searchField: true))
        var effects = Chain()
        effects.verified(14)
        effects.consumeSubmit()
        effects.observedDesktop()
        XCTAssertTrue(effects.submitted)
        XCTAssertNil(effects.edit)
        effects.verified(15)
        XCTAssertFalse(effects.submitted)
    }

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
