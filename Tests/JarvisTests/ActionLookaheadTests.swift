import Foundation
import XCTest
@testable import JarvisCore

final class ActionLookaheadTests: XCTestCase, @unchecked Sendable {
    func testInFlightStepOverlapsPlanningButCannotConsumeFutureResult() async throws {
        let lane = ActionLookahead<String>()
        let work = try XCTUnwrap(lane.start(index: 1) { "prepared" })
        XCTAssertNil(lane.start(index: 2) { "unbounded" })
        await work.value
        XCTAssertNil(lane.take(index: 0))
        XCTAssertEqual(lane.take(index: 1), "prepared")
        XCTAssertNil(lane.take(index: 1))
        XCTAssertNil(lane.start(index: 1) { "replay" })
    }

    func testSlowPlanningDoesNotDelayDispatchOrReplaceNextPlan() async throws {
        let lane = ActionLookahead<Int>()
        let gate = AsyncStream<Void>.makeStream()
        let late = try XCTUnwrap(lane.start(index: 3) {
            for await _ in gate.stream {}
            return 3
        })
        XCTAssertNil(lane.take(index: 3))
        let next = try XCTUnwrap(lane.start(index: 4) { 4 })
        gate.continuation.finish()
        await late.value
        await next.value
        XCTAssertEqual(lane.take(index: 4), 4)
    }

    func testStopSealsRunAndDropsQueuedPlan() async throws {
        let lane = ActionLookahead<Int>()
        let work = try XCTUnwrap(lane.start(index: 1) { 1 })
        await work.value
        lane.close()
        XCTAssertNil(lane.take(index: 1))
        XCTAssertNil(lane.start(index: 2) { 2 })
    }

    func testOnlyImmediateFocusSuccessorCanWakeClickWait() async {
        let click = NextStepSignal()
        let wait = Task { await click.waitForFocus(until: .now + .seconds(5)) }
        click.resolve(bindsFocus: true)
        let ready = await wait.value
        XCTAssertTrue(ready)
        let other = NextStepSignal()
        other.resolve(bindsFocus: false)
        let elapsed = await other.waitForFocus(until: .now)
        XCTAssertFalse(elapsed)
        let interrupted = Task { await other.waitForFocus(until: .now + .seconds(5)) }
        interrupted.cancel()
        let cancelled = await interrupted.value
        XCTAssertFalse(cancelled)
    }

    #if os(macOS)
    func testTextPlanBindsExactPayloadNotCanonicalEquivalent() {
        let plan = InputInjector.TextPlan("é")
        XCTAssertTrue(plan.matches("é"))
        XCTAssertFalse(plan.matches("e\u{301}"))
        XCTAssertFalse(plan.matches("é\n"))
    }
    #endif
}
