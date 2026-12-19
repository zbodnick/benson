import XCTest
@testable import JarvisCore

final class CaptureRevisionTests: XCTestCase {
    func testOnlyExplicitDictationRevisionIsRecognized() {
        XCTAssertEqual(TextStep.dictationRevision("Replace my last dictation with See YOU at 3!"), "See YOU at 3!")
        XCTAssertEqual(TextStep.dictationRevision("replace my last dictation with"), "")
        XCTAssertNil(TextStep.dictationRevision("replace my last dictation without confirmation"))
        XCTAssertNil(TextStep.dictationRevision("make it thirty"))
        XCTAssertNil(TextStep.dictationRevision("what if I replace my last dictation with something"))
    }

    func testOnlyLatestCaptureCanPublishEvenIfOlderWarmupFinishesLast() {
        var revision = CaptureRevision()
        XCTAssertFalse(revision.matches(0))
        let warm = revision.begin()
        let fresh = revision.begin()
        XCTAssertFalse(revision.publish(warm))
        XCTAssertTrue(revision.publish(fresh))
        XCTAssertFalse(revision.publish(warm))
        XCTAssertFalse(revision.matches(warm))
        XCTAssertTrue(revision.matches(fresh))
    }

    func testStartingNewCaptureRevokesAllOldHandlesEvenIfPermissionDenied() {
        var revision = CaptureRevision()
        let first = revision.begin()
        XCTAssertTrue(revision.publish(first))
        XCTAssertTrue(revision.matches(first))
        let denied = revision.begin()
        XCTAssertFalse(revision.matches(first))
        XCTAssertFalse(revision.matches(denied))
        XCTAssertFalse(revision.publish(first))
    }
}
