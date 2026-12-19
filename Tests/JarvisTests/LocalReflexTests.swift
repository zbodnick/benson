import XCTest
@testable import JarvisCore

final class LocalReflexTests: XCTestCase {
    private typealias Event = LocalReflex.Event
    private let start = CGPoint(x: 100, y: 90)
    private let end = CGPoint(x: 380, y: 230)

    /// Replay against a fake clock + pointer, including the real slice,
    /// correction and cleanup logic. No system events or permission prompts.
    private final class Replay {
        var clock = 10.0
        var point = CGPoint(x: -170, y: 255)
        var trace: [Event] = []
        var sleeps: [UInt32] = []
        var stopped: GestureOutcome?
        var onSleep: (Replay) -> Void = { _ in }
        var onPost: (Replay, Event) -> Void = { _, _ in }
        var reject: (Event) -> Bool = { _ in false }
        var missing = false
        var sampleOffset = 0.0

        func run(_ gesture: LocalReflex.Gesture, preserve: Bool = false) -> GestureOutcome {
            LocalReflex(now: { self.clock }, observe: {
                self.missing ? nil : .init(point: self.point, time: self.clock + self.sampleOffset)
            }, stop: { self.stopped }, sleep: {
                self.clock += Double($0) / 1_000_000
                self.sleeps.append($0)
                self.onSleep(self)
            }, send: { event in
                guard !self.reject(event) else { return false }
                self.trace.append(event)
                switch event {
                case let .move(p), let .drag(p, _), let .restore(p), let .down(p, _, _): self.point = p
                default: break
                }
                self.onPost(self, event)
                return true
            }).run(gesture, preserveCursor: preserve)
        }
    }

    func testCancelAtEverySleepBoundaryReleasesOnceAndNeverRestores() {
        let gestures: [LocalReflex.Gesture] = [
            .drag(start, end), .click(start, count: 2, right: true),
            .move(start, durationMs: 38, dwellUs: 140_000),
            .scroll(start, x: -71, y: 3200, steps: 12, delayUs: 11_000)
        ]
        for gesture in gestures {
            for preserve in [false, true] {
                let normal = Replay()
                let saved = normal.point
                XCTAssertEqual(normal.run(gesture, preserve: preserve), .completed)
                XCTAssertTrue(normal.sleeps.allSatisfy { (1...8_000).contains($0) })
                XCTAssertEqual(normal.trace.last == .restore(saved), preserve)
                for cut in normal.sleeps.indices {
                    let r = Replay()
                    var expected: [Event] = []
                    r.onSleep = { state in
                        guard state.sleeps.count == cut + 1 else { return }
                        state.stopped = .cancelled
                        expected = state.trace
                        var held = false
                        for event in state.trace {
                            if case .down = event { held = true }
                            if case .up = event { held = false }
                        }
                        if held { expected.append(.up(state.point)) }
                    }
                    XCTAssertEqual(r.run(gesture, preserve: preserve), .cancelled)
                    XCTAssertEqual(r.trace, expected, "unexpected event after cut \(cut)")
                }
            }
        }
    }

    func testTakeoverAndForegroundLossBeatCorrectionAndReleaseAtLivePoint() {
        let userPoint = CGPoint(x: -20, y: 84)
        for reason in [GestureOutcome.takeover, .wrongForeground, .cancelled] {
            let r = Replay()
            r.onPost = { state, event in
                if case .drag = event {
                    state.point = userPoint
                    state.stopped = reason
                }
            }
            XCTAssertEqual(r.run(.drag(start, end), preserve: true), reason)
            XCTAssertEqual(r.trace, [.move(start), .down(start, right: false, count: 1),
                                     .drag(CGPoint(x: 120, y: 100), from: start), .up(userPoint)])
        }
    }

    func testSmallObservableDragDriftCorrectsOnceFromActualPoint() {
        let r = Replay()
        let first = CGPoint(x: 120, y: 100)
        let drift = CGPoint(x: 123, y: 98)
        r.onPost = { state, event in
            if state.trace.count == 3, case .drag = event { state.point = drift }
        }
        XCTAssertEqual(r.run(.drag(start, end), preserve: true), .completed)
        XCTAssertEqual(r.trace[3], .drag(first, from: drift))
        XCTAssertEqual(r.trace.count, 19) // move + down + 14 slices + correction + up + restore
        XCTAssertEqual(r.trace[17], .up(end))
    }

    func testDriftBudgetAndMissingFeedbackFailClosed() {
        for offset in [3.0, 30.0] {
            let r = Replay()
            r.onPost = { state, event in
                if case .move = event { state.point.x += offset }
            }
            XCTAssertEqual(r.run(.click(start, count: 1, right: false), preserve: true), .drift)
            XCTAssertEqual(r.trace, Array(repeating: .move(start), count: offset > 8 ? 1 : 2))
        }
        let repeated = Replay()
        repeated.onPost = { state, event in
            if case .drag = event, state.trace.count.isMultiple(of: 2) == false { state.point.x += 3 }
        }
        XCTAssertEqual(repeated.run(.drag(start, end), preserve: true), .drift)
        XCTAssertEqual(repeated.trace.count, 8)
        XCTAssertEqual(repeated.trace.last, .up(repeated.point))

        for missing in [true, false] {
            let r = Replay()
            r.onPost = { state, event in
                if case .drag = event {
                    state.missing = missing
                    state.sampleOffset = -0.05
                    state.point = .zero // stale data must not drive even cleanup
                }
            }
            XCTAssertEqual(r.run(.drag(start, end), preserve: true), .unavailable)
            XCTAssertEqual(r.trace.last, .up(CGPoint(x: 120, y: 100)))
            XCTAssertEqual(r.trace.count, 4)
        }
    }

    func testNoDispatchOnInvalidInitialStateOrOversizedRequest() {
        for reason in [GestureOutcome.cancelled, .takeover, .wrongForeground] {
            let r = Replay()
            r.stopped = reason
            XCTAssertEqual(r.run(.drag(start, end)), reason)
            XCTAssertEqual(r.trace, [])
        }
        let r = Replay()
        r.missing = true
        XCTAssertEqual(r.run(.drag(start, end)), .unavailable)
        r.missing = false
        r.sampleOffset = 0.1
        XCTAssertEqual(r.run(.drag(start, end)), .unavailable)
        r.sampleOffset = 0
        XCTAssertEqual(r.run(.drag(start, CGPoint(x: CGFloat.nan, y: 0))), .invalid)
        XCTAssertEqual(r.run(.move(start, durationMs: .max)), .invalid)
        XCTAssertEqual(r.run(.scroll(start, x: .min, y: 0, steps: 3, delayUs: 5_000)), .invalid)
        XCTAssertEqual(r.run(.scroll(start, x: 1, y: 0, steps: .max, delayUs: 1)), .invalid)
        XCTAssertEqual(r.trace, [])
    }

    func testDeadlineAndDispatchFailureDoNotReplay() {
        let r = Replay()
        r.onPost = { state, event in
            if case .down = event { state.clock += 1 }
        }
        XCTAssertEqual(r.run(.click(start, count: 2, right: false), preserve: true), .timedOut)
        XCTAssertEqual(r.trace, [.move(start), .down(start, right: false, count: 1), .up(start)])
        for failDown in [true, false] {
            let failed = Replay()
            failed.reject = { event in
                if case .down = event { return failDown }
                if case .drag = event { return !failDown }
                return false
            }
            XCTAssertEqual(failed.run(.drag(start, end), preserve: true), .dispatchFailed)
            XCTAssertEqual(failed.trace, failDown ? [.move(start)] : r.trace)
        }
    }

    func testWheelTotalsAndStopWithoutChasingPointer() {
        let wheel = LocalReflex.Gesture.scroll(nil, x: -7, y: 3200, steps: 12, delayUs: 11_000)
        let normal = Replay()
        XCTAssertEqual(normal.run(wheel, preserve: true), .completed)
        var dx: Int32 = 0, dy: Int32 = 0
        for event in normal.trace {
            guard case let .scroll(x, y) = event else { return XCTFail("unexpected movement") }
            XCTAssertTrue(x <= 0 && y > 0)
            dx += x
            dy += y
        }
        XCTAssertEqual(dx, -7)
        XCTAssertEqual(dy, 3200)
        let r = Replay()
        r.onSleep = { $0.point.x += 3 }
        XCTAssertEqual(r.run(wheel), .drift)
        XCTAssertEqual(r.trace, [normal.trace[0]])
    }
}
