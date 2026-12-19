import Foundation
import XCTest
@testable import JarvisCore

final class DictationSessionTests: XCTestCase {
    func testNamedIntentCannotFallThroughToPlainDictation() {
        for command in ["dictate into the chat hello", "type  into\tthe chat hello"] {
            XCTAssertEqual(WakeAndSTTManager.parseLiveDictation(from: command),
                           LiveDictationMatch(targetBox: "chat", body: "hello"))
        }
        XCTAssertNil(WakeAndSTTManager.parseLiveDictation(from: "dictate into the unknown field hello"))
        XCTAssertNil(WakeAndSTTManager.parseLiveDictation(from: "type in the search bar"))
    }

    func testNamedTargetMustBeTheRequestedInputNotAnIncidentalLabel() {
        XCTAssertTrue(DictationField.matches("chat box", role: "AXTextArea", label: "Chat…"))
        XCTAssertTrue(DictationField.matches("search bar", role: "SearchField", label: ""))
        XCTAssertTrue(DictationField.matches("search bar", role: "TextField/SearchField", label: "(unlabeled)"))
        XCTAssertTrue(DictationField.matches("chat", role: "TextArea/ContentEditable", label: "Chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "TextField/SearchField", label: "Chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "TextField/SecureTextField", label: "Chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "TextField", label: "Search chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "SearchField", label: "Chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "TextArea", label: ""))
        XCTAssertFalse(DictationField.matches("chat", role: "Button", label: "Chat"))
        XCTAssertFalse(DictationField.matches("chat", role: "AXSecureTextField", label: "Chat"))
    }

    func testHeldWordFlushesOnceEvenIfEOSRepeats() {
        let id = UUID()
        var capture = LiveDictationCapture(id: id, targetBox: "chat")
        let partial = LiveDictationMatch(targetBox: "chat", body: "hello wor")
        let final = LiveDictationMatch(targetBox: "chat", body: "hello world")
        XCTAssertEqual(capture.update(partial, includeLast: false), .append(id, "hello"))
        XCTAssertEqual(capture.update(final, includeLast: true), .append(id, " world"))
        XCTAssertEqual(capture.update(final, includeLast: true), .none)
    }

    func testDeclineOrRetargetConsumesRestOfUtterance() {
        let id = UUID()
        let intended = LiveDictationMatch(targetBox: "chat", body: "hello world")
        var rejected = LiveDictationCapture(id: nil, targetBox: "chat")
        XCTAssertEqual(rejected.update(intended, includeLast: true), .none)
        for revision in [nil, LiveDictationMatch(targetBox: nil, body: "text"),
                         LiveDictationMatch(targetBox: "search", body: "text")] {
            var capture = LiveDictationCapture(id: id, targetBox: "chat")
            XCTAssertEqual(capture.update(revision, includeLast: false), .cancel(id))
            XCTAssertNil(capture.id)
            XCTAssertEqual(capture.update(intended, includeLast: true), .none)
        }
    }

    func testDrasticASRShrinkDoesNotReplayOrTrap() {
        let words = "one two three four five six seven".components(separatedBy: " ")
        let result = WakeAndSTTManager.liveDictationSuffixWords(
            committed: words, updated: ["changed", "partial"], commitLimit: 2
        )
        XCTAssertTrue(result.newWords.isEmpty)
        XCTAssertEqual(result.nextCommitted, words)
    }

    @MainActor
    func testFinishBeforeBindingDrainsEveryAcceptedChunkOnOneTarget() async {
        let session = DictationSession()
        let id = UUID()
        var bindCount = 0
        var completions: [[String]?] = []
        let worker = session.start(id: id, interrupted: { false }) {
            bindCount += 1
            return "field\(bindCount)"
        } insert: { field, chunk in
            "\(field):\(chunk)"
        } complete: { completions.append($0) }

        // No suspension before EOS: reproduces the old last-task cancellation bug.
        session.append("hello", id: id)
        session.append(" world", id: id)
        session.finish(id: id)
        session.append(" too late", id: id)
        session.finish(id: id)
        XCTAssertEqual(session.id, id)
        await worker.value
        XCTAssertEqual(bindCount, 1)
        XCTAssertEqual(completions, [["field1:hello", "field1: world"]])
        XCTAssertNil(session.id)
    }

    @MainActor
    func testCancelledDrainCannotAffectNewSession() async {
        let session = DictationSession()
        let first = UUID(), second = UUID()
        let entered = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        var writes: [String] = []
        var completions: [[String]?] = []
        let oldWorker = session.start(id: first, interrupted: { false }) {
            "old"
        } insert: { _, chunk in
            writes.append(chunk)
            entered.continuation.finish()
            for await _ in gate.stream {}
            return chunk // Late receipt, even if the editor ignored cancellation.
        } complete: { completions.append($0) }
        session.append("started", id: first)
        session.append("queued", id: first)
        session.finish(id: first)
        for await _ in entered.stream {}
        let newWorker = session.start(id: second, interrupted: { false }) {
            "new"
        } insert: { field, chunk in
            writes.append(chunk)
            return field
        } complete: { completions.append($0) }
        gate.continuation.finish()
        await oldWorker.value
        session.cancel(id: first)
        session.append("stale", id: first)
        session.finish(id: first)
        XCTAssertEqual(session.id, second)
        session.append("fresh", id: second)
        session.finish(id: second)
        await newWorker.value
        XCTAssertEqual(writes, ["started", "fresh"])
        XCTAssertEqual(completions, [["new"]])
    }

    @MainActor
    func testExplicitStopDuringBindingDropsFinalChunkAndFeedback() async {
        let session = DictationSession()
        let id = UUID()
        let worker = session.start(id: id, interrupted: { false }) {
            session.cancel()
            return "field"
        } insert: { _, text in
            XCTFail("stop must discard buffered input")
            return text
        } complete: { _ in XCTFail("stop must suppress completion") }
        session.append("final", id: id)
        session.finish(id: id)
        await worker.value
        XCTAssertNil(session.id)
    }

    @MainActor
    func testHardwareTakeoverDuringWriteSuppressesQueuedTextAndSuccess() async {
        let session = DictationSession()
        let id = UUID()
        var revision = 0
        var writes: [String] = []
        let worker = session.start(id: id, interrupted: { revision != 0 }) {
            "field"
        } insert: { _, text in
            writes.append(text)
            revision += 1
            return text
        } complete: { _ in XCTFail("hardware takeover must suppress completion") }
        session.append("first", id: id)
        session.append("second", id: id)
        session.finish(id: id)
        await worker.value
        XCTAssertEqual(writes, ["first"])
        XCTAssertNil(session.id)
    }

    @MainActor
    func testEmptyCaptureHasNoSuccessOrJournal() async {
        let session = DictationSession()
        let id = UUID()
        let worker = session.start(id: id, interrupted: { false }) {
            "field"
        } insert: { _, text in
            XCTFail("empty delta must be ignored")
            return text
        } complete: { _ in XCTFail("nothing to record") }
        session.append("", id: id)
        session.finish(id: id)
        await worker.value
        XCTAssertNil(session.id)
    }

    @MainActor
    func testStaleFinalReceiptCannotPublishSuccess() async {
        let session = DictationSession()
        let id = UUID()
        var completions: [[String]?] = []
        let worker = session.start(id: id, interrupted: { false }) {
            "field"
        } insert: { _, text in
            text
        } validateLast: { receipt in
            XCTAssertEqual(receipt, " last")
            return false
        } complete: { completions.append($0) }
        session.append("first", id: id)
        session.append(" last", id: id)
        session.finish(id: id)
        await worker.value
        XCTAssertEqual(completions, [nil])
    }

    @MainActor
    func testMissingTargetAndUnverifiedEditFailClosedWithoutRetry() async {
        for target in [nil, "field"] {
            let session = DictationSession()
            let id = UUID()
            var writes: [String] = []
            var completions: [[String]?] = []
            let worker = session.start(id: id, interrupted: { false }) {
                target
            } insert: { _, text -> String? in
                writes.append(text)
                return nil
            } complete: { completions.append($0) }
            session.append("first", id: id)
            session.append("second", id: id)
            session.finish(id: id)
            await worker.value
            XCTAssertEqual(writes, target == nil ? [] : ["first"])
            XCTAssertEqual(completions, [nil])
            XCTAssertNil(session.id)
        }
    }
}
