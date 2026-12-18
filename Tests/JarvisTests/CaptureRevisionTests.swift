import XCTest
@testable import JarvisCore

final class CaptureRevisionTests: XCTestCase {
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
