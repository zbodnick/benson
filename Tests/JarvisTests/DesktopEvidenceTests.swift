import Foundation
import XCTest
@testable import JarvisCore

/// Deterministic desktop timeline. Advance evidence, not the wall clock.
@MainActor
private final class SimulatedDesktop {
    let start = ContinuousClock.now
    let changes = DesktopChanges()
    var handles = CaptureRevision()
    var taskID = UUID()
    var input: UInt64 = 0
    var age = 0
    var frame: UInt64 = 1
    var idleSequence: UInt64 = 1
    var idle = true
    var invalidatedAt = 0.0
    var available = true
    var policyMatches = true
    var focused = true
    var probes = 0
    var walks = 0
    var candidate: (DesktopEvidence, UInt64)?

    func sample() -> DesktopEvidence? {
        guard available, policyMatches else { return nil }
        return DesktopEvidence(
            taskID: taskID, instant: start + .milliseconds(age), changes: changes.current, input: input,
            frame: DesktopFrameEvidence(
                sequence: frame, idleSequence: idleSequence, invalidatedAt: invalidatedAt, idle: idle
            )
        )
    }

    func walk(during: () -> Void = {}) {
        walks += 1
        let generation = handles.begin()
        let start = sample()
        during()
        XCTAssertTrue(handles.publish(generation))
        candidate = start?.completingCapture(at: sample()).map { ($0, generation) }
    }

    func followUp(
        streamed: [String] = [], planned: [String] = [], duringProbe: () -> Void = {}
    ) async {
        let previous = candidate
        candidate = nil
        if let (evidence, generation) = previous,
           streamed.allSatisfy(DesktopEvidence.isReadOnly), planned.allSatisfy(DesktopEvidence.isReadOnly),
           await evidence.permitsReuse(sample: {
               self.handles.matches(generation) ? self.sample() : nil
           }, verifyFocus: {
               self.probes += 1
               duringProbe()
               return self.focused
           }) {
            return
        }
        if !Task.isCancelled { walk() }
    }
}

@MainActor
final class DesktopEvidenceTests: XCTestCase {
    private func stationary() -> SimulatedDesktop {
        let desktop = SimulatedDesktop()
        desktop.walk()
        desktop.idleSequence += 1
        desktop.age = 500
        return desktop
    }

    func testReadOnlyFollowUpProbesWithoutWalkingAndCannotRenewTheLease() async {
        let d = stationary()
        await d.followUp(streamed: ["wait_ms"], planned: ["wait_ms", "web_search", "fetch_url"])
        XCTAssertEqual(d.walks, 1)
        XCTAssertEqual(d.probes, 1)
        await d.followUp()
        XCTAssertEqual(d.walks, 2)
        XCTAssertEqual(d.probes, 1)
    }

    func testIdleDuringCaptureIsNotEvidenceAfterwardAndDoesNotResetTTL() async {
        let d = SimulatedDesktop()
        d.walk { d.idleSequence += 1 }
        await d.followUp()
        XCTAssertEqual(d.walks, 2)
        XCTAssertEqual(d.probes, 0)

        let slow = SimulatedDesktop()
        slow.walk { slow.age = 800 }
        slow.age = 1200
        slow.idleSequence += 1
        await slow.followUp()
        XCTAssertEqual(slow.walks, 2)

        let changed = SimulatedDesktop()
        changed.walk { changed.frame += 1 }
        XCTAssertNil(changed.candidate)
    }

    func testOnlyRegistrationCompletedWithinBudgetCanAttach() async {
        let ready = await DesktopRegistration.arm(until: .now + .seconds(30)) { 7 }
        XCTAssertEqual(ready, 7)
        let expired = await DesktopRegistration.arm(until: .now) {
            XCTFail("Expired registration should not start")
            return 8
        }
        XCTAssertNil(expired)

        // No timing assertions: the worker cannot finish before we release
        // it, and its result must never be returned to the observer owner.
        let release = PredictionReadiness()
        let late = await DesktopRegistration.arm(until: .now + .milliseconds(4)) {
            _ = await release.wait(until: .now + .seconds(30))
            return 9
        }
        release.finish()
        XCTAssertNil(late)
    }

    func testWorkspaceAndFocusRoundTripsInvalidateEvenAfterIdenticalPixels() async {
        let d = stationary()
        d.changes.workspaceChanged()
        d.changes.workspaceChanged()
        await d.followUp()
        XCTAssertEqual(d.walks, 2)
        d.idleSequence += 1
        d.changes.accessibilityChanged()
        d.changes.accessibilityChanged()
        await d.followUp()
        XCTAssertEqual(d.walks, 3)
        XCTAssertEqual(d.probes, 0)
    }

    func testRejectMissingOrContradictoryEvidenceBeforeAndDuringFocusProbe() async {
        let changes: [(SimulatedDesktop) -> Void] = [
            { $0.age = -1 }, { $0.age = 1200 }, { $0.taskID = UUID() },
            { $0.input += 1 }, { $0.policyMatches = false }, { _ = $0.handles.begin() },
            { $0.changes.workspaceChanged() }, { $0.changes.accessibilityChanged() },
            { $0.available = false }, { $0.idle = false }, { $0.idleSequence = 1 },
            { $0.frame = 0 }, { $0.frame += 1 }, { $0.invalidatedAt += 1 }
        ]
        for (index, change) in changes.enumerated() {
            let before = stationary()
            change(before)
            await before.followUp()
            XCTAssertEqual(before.walks, 2, "before \(index)")
            XCTAssertEqual(before.probes, 0, "before \(index)")
            let during = stationary()
            await during.followUp { change(during) }
            XCTAssertEqual(during.walks, 2, "during \(index)")
            XCTAssertEqual(during.probes, 1, "during \(index)")
        }
    }

    func testLiveFocusMismatchAndCancellationCannotReleaseOldObservation() async {
        let d = stationary()
        d.focused = false
        await d.followUp()
        XCTAssertEqual(d.probes, 1)
        XCTAssertEqual(d.walks, 2)

        let cancelled = stationary()
        let task = Task { @MainActor in
            let evidence = cancelled.sample()!
            cancelled.idleSequence += 1
            return await evidence.permitsReuse(sample: cancelled.sample) {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        let reused = await task.value
        XCTAssertFalse(reused)
    }

    func testMutatingOrUnknownOperationsOnEitherPathBlockReuse() async {
        for op in ["click", "type_text", "ax_set_value", "scroll", "hover", "clipboard_set", "cdp_eval",
                   "open_url", "shell", "applescript", "zoom", "clear_drawings", "new_tool"] {
            let stream = stationary()
            await stream.followUp(streamed: [op], planned: ["wait_ms"])
            XCTAssertEqual(stream.walks, 2, op)
            let batch = stationary()
            await batch.followUp(streamed: ["wait_ms"], planned: ["wait_ms", op])
            XCTAssertEqual(batch.walks, 2, op)
        }
    }

    func testNotificationFloodKeepsOnlyFixedWidthCounters() {
        let changes = DesktopChanges()
        DispatchQueue.concurrentPerform(iterations: 10_000) { _ in changes.accessibilityChanged() }
        XCTAssertEqual(changes.current.accessibility, 10_000)
        XCTAssertEqual(changes.current.workspace, 0)
    }
}
