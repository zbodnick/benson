import XCTest
@testable import JarvisCore

final class LocalEffectTests: XCTestCase, @unchecked Sendable {
    func testActivationWaitsForActualPIDAndStopsAtFirstMatch() async {
        XCTAssertFalse(LocalEffect.activated(nil, frontPID: nil))
        XCTAssertFalse(LocalEffect.activated(0, frontPID: 0))
        var samples: [Int32?] = [nil, 41, 42, 43]
        let outcome = await EffectOutcome.observe(interval: .zero) {
            LocalEffect.activated(42, frontPID: samples.removeFirst()) ? .matched : .pending
        }
        XCTAssertEqual(outcome, .observed)
        XCTAssertEqual(samples, [43])
    }

    func testUnchangedContextLossDeadlineAndCancellationDoNotPass() async {
        var reads = 0
        let invalid = await EffectOutcome.observe {
            reads += 1
            return .invalid
        }
        XCTAssertEqual(invalid, .uncertain)
        XCTAssertEqual(reads, 1)
        let timeout = await EffectOutcome.observe(budget: .milliseconds(5)) { .pending }
        XCTAssertEqual(timeout, .uncertain)
        let late = await EffectOutcome.observe(budget: .milliseconds(5)) {
            try? await Task.sleep(for: .milliseconds(10))
            return .matched
        }
        XCTAssertEqual(late, .uncertain)
        let cancelled = await Task {
            await EffectOutcome.observe {
                withUnsafeCurrentTask { $0?.cancel() }
                return .matched
            }
        }.value
        XCTAssertEqual(cancelled, .uncertain)
    }

    func testWindowIdentityNotTitleOrGeometryDeterminesTransition() {
        let before = WindowEvidence(pid: 7, focused: 1, windows: [1, 2])
        XCTAssertFalse(before.confirms(.cycle, after: before))
        XCTAssertTrue(before.confirms(.cycle, after: WindowEvidence(pid: 7, focused: 2)))
        XCTAssertFalse(before.confirms(.newWindow, after: WindowEvidence(pid: 7, focused: 2, dialog: false)))
        let newWindow = WindowEvidence(pid: 7, focused: 3, dialog: false)
        XCTAssertTrue(before.confirms(.newWindow, after: newWindow))
        XCTAssertFalse(before.confirms(.dialog, after: newWindow))
        XCTAssertTrue(before.confirms(.dialog, after: WindowEvidence(pid: 7, focused: 3, dialog: true)))
        XCTAssertFalse(before.confirms(.dialog, after: WindowEvidence(pid: 7, focused: 3)))
        XCTAssertFalse(before.confirms(.dialog, after: WindowEvidence(pid: 8, focused: 3, dialog: true)))
        let unknown = WindowEvidence(pid: 7, focused: 1)
        XCTAssertFalse(unknown.confirms(.newWindow, after: newWindow))
    }

    func testTilingNeedsMatchingWindowPositionAndSize() {
        let target = CGRect(x: -800, y: 24, width: 800, height: 876)
        let before = WindowEvidence(pid: 7, focused: 1)
        func matches(_ frame: CGRect?, window: Int = 1) -> Bool {
            before.confirms(.layout, after: WindowEvidence(pid: 7, focused: window, frame: frame), target: target)
        }
        XCTAssertTrue(matches(target))
        XCTAssertTrue(matches(target.offsetBy(dx: 1, dy: 0)))
        XCTAssertFalse(matches(target, window: 2))
        XCTAssertFalse(matches(target.offsetBy(dx: 800, dy: 0)))
        XCTAssertFalse(matches(CGRect(origin: target.origin, size: CGSize(width: 1600, height: 876))))
        XCTAssertFalse(matches(nil))
    }

    func testNavigationRequiresExactDestinationInAddressedTab() {
        let url = "https://example.org/Doc?query=private#section"
        XCTAssertTrue(LocalEffect.matchesDestination("EXAMPLE.org", observed: "https://example.org/"))
        XCTAssertTrue(LocalEffect.matchesTab(url, id: "B", tabs: [("A", "about:blank"), ("B", url)]))
        XCTAssertFalse(LocalEffect.matchesTab(url, id: "B", tabs: [("A", url)]))
        XCTAssertFalse(LocalEffect.matchesTab(url, id: "B", tabs: [("B", url), ("B", url)]))
        for wrong in ["http://example.org/Doc?query=private#section", "https://example.org/doc?query=private#section",
                      "https://example.org/Doc?query=private", "https://example.org/Doc?query=other#section",
                      "https://example.org.evil/Doc?query=private#section", "https://example.org:8080/Doc?query=private#section",
                      "https://user@example.org/Doc?query=private#section", "about:blank"] {
            XCTAssertFalse(LocalEffect.matchesDestination(url, observed: wrong))
        }
        XCTAssertFalse(LocalEffect.matchesDestination(url, observed: nil))
    }

    func testOnlyTargetedShortcutsRequestProbesAndMenuAliasesShareGuard() {
        XCTAssertEqual(LocalEffect.shortcut(["command", "M"]), LocalEffect.menu("Window > Minimize"))
        XCTAssertEqual(LocalEffect.shortcut(["⌘", "n"]), LocalEffect.menu("File > New Window"))
        XCTAssertEqual(LocalEffect.shortcut(["cmd", "o"]), LocalEffect.menu("File > Open…"))
        XCTAssertEqual(LocalEffect.shortcut(["cmd", "grave"])?.kind, .cycle)
        XCTAssertEqual(LocalEffect.menu("Window > Open recent").kind, .menu)
        for keys in [["m"], ["shift", "n"], ["cmd", "c"], ["cmd", "shift", "n"], ["return"]] {
            XCTAssertNil(LocalEffect.shortcut(keys))
        }
    }

    func testUnconfirmedStreamOrBatchCutsSuffixAndBlocksReplayOnFreshDesktop() {
        let effect = LocalEffect.menu("File > New Window")
        for outcome in [EffectOutcome.dispatched, .uncertain, .observed] {
            for streamed in [true, false] {
                var effects = ExpectedEffects<Int>()
                var dispatched: [String] = []
                func run(_ steps: [String]) {
                    for op in steps {
                        guard !effects.needsObservation else { break }
                        dispatched.append(op)
                        effects.record(op: op, failed: false, point: nil, mutatingUI: true,
                                       unconfirmedEffect: op == "ax_menu" ? outcome.unconfirmed(effect) : nil)
                    }
                }
                if streamed { run(["ax_menu", "click"]); run(["hotkey"]) }
                else { run(["ax_menu", "click", "hotkey"]) }
                XCTAssertEqual(dispatched, outcome == .observed ? ["ax_menu", "click", "hotkey"] : ["ax_menu"])
                XCTAssertEqual(effects.needsObservation, outcome != .observed)
                effects.observedDesktop()
                XCTAssertFalse(effects.needsObservation)
                XCTAssertEqual(effects.wouldReplay(LocalEffect(.newWindow)), outcome != .observed)
                XCTAssertFalse(effects.wouldReplay(LocalEffect(.cycle)))
            }
        }
    }

    func testShortcutReturnStopsSuffixAndRemainsConsumedAcrossObservation() {
        var effects = ExpectedEffects<Int>()
        effects.verified(1)
        effects.consumeSubmit()
        let submit = LocalEffect(.submit)
        effects.record(op: "local", failed: false, point: nil, mutatingUI: true,
                       unconfirmedEffect: EffectOutcome.dispatched.unconfirmed(submit))
        XCTAssertTrue(effects.needsObservation)
        effects.observedDesktop()
        XCTAssertTrue(effects.submitted)
        XCTAssertTrue(effects.wouldReplay(submit))
        effects.verified(2)
        XCTAssertFalse(effects.submitted)
        XCTAssertFalse(effects.wouldReplay(submit))
    }

    func testFeedbackDoesNotContainSensitiveTargets() {
        for effect in [LocalEffect(.navigation, target: "https://example.org?private"), LocalEffect.menu("File > Private")] {
            let feedback = [EffectOutcome.observed, .dispatched, .uncertain].map { $0.detail(for: effect) }
            XCTAssertEqual(Set(feedback).count, 3)
            XCTAssertFalse(feedback.joined().lowercased().contains("private"))
            XCTAssertFalse(feedback.joined().contains("https://"))
        }
    }
}
