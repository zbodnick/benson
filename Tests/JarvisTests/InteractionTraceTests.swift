import Foundation
import XCTest
@testable import JarvisCore

final class InteractionTraceTests: XCTestCase {
    func testVoiceStagesCanOverlapAndOnlyReadbackCounts() throws {
        let t = ContinuousClock.now
        let speech = InteractionTrace.Speech(commit: t + .milliseconds(300), endpoint: t)
        let ready = t + .milliseconds(380)
        let trace = InteractionTrace(.voice, at: ready, speech: speech)
        trace.record(.ax, since: ready, at: ready + .milliseconds(15))
        trace.record(.frame, since: ready, at: ready + .milliseconds(20))
        trace.response(ms: 75, usd: nil)
        trace.count(.attempted, at: ready + .milliseconds(55))
        trace.count(.attempted, at: ready + .milliseconds(60))
        trace.count(.verifiedEdit, at: ready + .milliseconds(68))
        trace.outcome(.planned)
        let sample = try XCTUnwrap(trace.seal(cancelled: false, at: ready + .milliseconds(95)))
        XCTAssertEqual(sample.endpointToCommitMs, 300)
        XCTAssertEqual(sample.commitToReadyMs, 80)
        XCTAssertEqual(sample.firstAttemptMs, 55)
        XCTAssertEqual(sample.lastVerifiedEditMs, 68)
        XCTAssertEqual(sample.elapsedMs, 95)
        XCTAssertEqual(sample.counts["attempted"], 2)
        XCTAssertEqual(sample.stagesRun["ax"], 1)
        XCTAssertNil(sample.reportedUSD)
        XCTAssertNil(trace.seal(cancelled: false))
    }

    func testCancelledDoesNotEraseAmbiguousWriteOrInventVerification() throws {
        let start = ContinuousClock.now
        let trace = InteractionTrace(.dictation, at: start)
        trace.count(.attempted, at: start)
        trace.outcome(.uncertain)
        trace.outcome(.local)
        trace.stopping(at: start + .milliseconds(10))
        trace.stopping(at: start + .milliseconds(20))
        let sample = try XCTUnwrap(trace.seal(cancelled: true, at: start + .milliseconds(35)))
        XCTAssertEqual(sample.stopToDrainMs, 25)
        XCTAssertEqual(sample.end, .uncertain)
        XCTAssertNil(sample.lastVerifiedEditMs)
        XCTAssertNil(sample.endpointToCommitMs)
    }

    func testTaskScopeAndConcurrentUpdates() async throws {
        let trace = InteractionTrace(.command, at: .now)
        await InteractionTrace.$current.withValue(trace) {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<100 { group.addTask { InteractionTrace.current?.count(.turn) } }
            }
        }
        XCTAssertNil(InteractionTrace.current)
        let sample = try XCTUnwrap(trace.seal(cancelled: false))
        XCTAssertEqual(sample.counts["turn"], 100)
        XCTAssertNil(sample.firstAttemptMs)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "source", "end", "elapsedMs", "counts", "stagesRun", "stagesMs"])
    }
}

extension InteractionTraceTests: @unchecked Sendable {}
