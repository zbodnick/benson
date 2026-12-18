import Foundation
import XCTest
@testable import JarvisCore

final class PredictivePreparationTests: XCTestCase {
    private let context = PredictionContext(
        pid: 7, bundleID: "com.example.editor", appName: "Editor",
        privacyEnabled: true, excludedApps: ["Mail"], cdpPort: 9222,
        shellAllowed: false, backgroundMode: true, requireVoiceConfirmation: true,
        screens: [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    )
    private let image = PredictionImage(
        preferWindow: false, cursor: CGPoint(x: 45, y: 100), retinaCenter: nil,
        maxWidth: 1280, wantsVision: true, nonVisual: false
    )
    private let start = ContinuousClock.now

    private var request: PredictionRequest {
        PredictionRequest(started: start, context: context, image: image, ringHash: 81)
    }

    private func reuse(
        _ requested: PredictionImage? = nil, generation: Bool = true, focus: Bool = true,
        hash: UInt64 = 81, hasFrame: Bool = true
    ) -> PredictionRequest.Reuse {
        request.reuse(
            current: context, ringHash: hash, now: start + .milliseconds(300),
            generationCurrent: generation, focusCurrent: focus, hasFrame: hasFrame, requested: requested ?? image
        )
    }

    func testDraftRequiresExactPayloadAndOrigin() {
        func draft(_ text: String) -> DraftCommand { DraftCommand(text, fromOpenSession: false) }
        XCTAssertEqual(draft("  open A/B\n"), draft("open A/B"))
        XCTAssertNotEqual(draft("open A/B"), draft("open a/b"))
        XCTAssertNotEqual(draft("write $1.50"), draft("write $150"))
        XCTAssertNotEqual(draft("type foo-bar"), draft("type foo bar"))
        XCTAssertNotEqual(draft("type foo  bar"), draft("type foo bar"))
        XCTAssertNotEqual(draft("type é"), draft("type e\u{301}"))
        XCTAssertNotEqual(draft("open A/B"), DraftCommand("open A/B", fromOpenSession: true))
    }

    func testSamePIDAndPixelsCannotSubstituteForFocusOrGeneration() {
        XCTAssertEqual(reuse(), .full)
        XCTAssertEqual(reuse(focus: false), .miss)
        XCTAssertEqual(reuse(generation: false), .miss)
        XCTAssertEqual(reuse(hash: 80), .miss)
        XCTAssertFalse(request.matches(nil, ringHash: 81, now: start))
    }

    func testPolicyAndAppChangesRejectAllLayers() {
        let changes: [(inout PredictionContext) -> Void] = [
            { $0.pid += 1 }, { $0.bundleID += ".other" }, { $0.appName += " Beta" },
            { $0.privacyEnabled.toggle() }, { $0.excludedApps.insert("Editor") },
            { $0.cdpPort = 9223 }, { $0.cdpPort = nil }, { $0.shellAllowed.toggle() },
            { $0.backgroundMode.toggle() }, { $0.requireVoiceConfirmation.toggle() },
            { $0.screens.removeAll() }
        ]
        for change in changes {
            var changed = context
            change(&changed)
            XCTAssertEqual(request.reuse(
                current: changed, ringHash: 81, now: start, generationCurrent: true,
                focusCurrent: true, hasFrame: true, requested: image
            ), .miss)
        }
    }

    func testExpirationIsBoundedFromCaptureStartNotCompletionOrReuse() {
        XCTAssertFalse(request.matches(context, ringHash: 81, now: start - .milliseconds(1)))
        XCTAssertTrue(request.matches(context, ringHash: 81, now: start + .milliseconds(1399)))
        XCTAssertFalse(request.matches(context, ringHash: 81, now: start + .milliseconds(1400)))
        let late = PredictionRequest(started: request.deadline, context: context, image: image, ringHash: 81)
        XCTAssertFalse(request.canShare(with: late))
    }

    func testSpeechRewriteCanSharePerceptionWithoutPromotingPlan() {
        let draft = DraftCommand("describe the chart", fromOpenSession: true)
        let final = DraftCommand("describe the chart in French", fromOpenSession: true)
        XCTAssertNotEqual(draft, final)
        var smaller = image
        smaller.maxWidth -= 100
        let next = PredictionRequest(started: start + .milliseconds(20), context: context, image: smaller, ringHash: 81)
        XCTAssertTrue(request.canShare(with: next))
        XCTAssertEqual(reuse(smaller), .full)
    }

    func testImageMismatchRetainsOnlyValidatedReadOnlyContext() {
        let changes: [(inout PredictionImage) -> Void] = [
            { $0.cursor.x += 1 }, { $0.preferWindow.toggle() }, { $0.retinaCenter = .zero },
            { $0.maxWidth += 1 }, { $0.wantsVision = false }, { $0.nonVisual = true }
        ]
        for change in changes {
            var changed = image
            change(&changed)
            XCTAssertEqual(reuse(changed), .contextOnly)
            XCTAssertEqual(reuse(changed, focus: false), .miss)
        }
        XCTAssertEqual(reuse(hasFrame: false), .contextOnly)
        let missingHash = PredictionRequest(started: start, context: context, image: image, ringHash: 0)
        XCTAssertEqual(missingHash.reuse(
            current: context, ringHash: 0, now: start, generationCurrent: true,
            focusCurrent: true, hasFrame: true, requested: image
        ), .contextOnly)
    }

    @MainActor
    func testReadinessHandlesEarlyCompletionAndExpiredOrCancelledWaits() async {
        let signal = PredictionReadiness()
        signal.finish()
        let ready = await signal.wait(until: .now + .seconds(30))
        XCTAssertTrue(ready)
        let expired = await signal.wait(until: .now - .seconds(1))
        XCTAssertFalse(expired)
        let wait = Task { await PredictionReadiness().wait(until: .now + .seconds(30)) }
        wait.cancel()
        let cancelled = await wait.value
        XCTAssertFalse(cancelled)
    }

    #if os(macOS)
    func testCancelledDraftNeverDeliversBufferedOrLateActions() {
        let bridge = SpeculativeStreamBridge()
        let step = ActionStep(op: "click")
        bridge.onStep(step)
        bridge.cancel()
        bridge.promote { _ in XCTFail("Cancelled plan escaped its buffer") }
        bridge.onStep(step)
    }

    func testPromotionReleasesOnlyBufferedAndSubsequentActions() {
        let bridge = SpeculativeStreamBridge()
        let received = expectation(description: "No UI: only a test callback receives actions")
        received.expectedFulfillmentCount = 2
        bridge.onStep(ActionStep(op: "click"))
        bridge.promote { _ in received.fulfill() }
        bridge.onStep(ActionStep(op: "scroll"))
        bridge.cancel()
        bridge.onStep(ActionStep(op: "click"))
        wait(for: [received], timeout: 0)
    }
    #endif
}
