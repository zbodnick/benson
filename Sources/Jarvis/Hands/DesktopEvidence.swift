import Foundation

/// Notifications may arrive on different queues. Never retain their payloads.
/// A workspace transition also revokes the observer registration (PID reuse).
final class DesktopChanges: @unchecked Sendable {
    struct Revision: Equatable, Sendable {
        var workspace: UInt64 = 0
        var accessibility: UInt64 = 0
    }

    private let lock = NSLock()
    private var revision = Revision()

    var current: Revision { lock.withLock { revision } }

    func workspaceChanged() { lock.withLock { revision.workspace &+= 1 } }
    func accessibilityChanged() { lock.withLock { revision.accessibility &+= 1 } }
}

/// Content-free evidence from the live ring. A complete frame (even one with
/// the same dHash) or an explicit invalidation breaks continuity.
struct DesktopFrameEvidence: Sendable {
    let sequence: UInt64
    let idleSequence: UInt64
    let invalidatedAt: Double
    let idle: Bool

    func confirms(_ earlier: Self) -> Bool {
        idle && sequence != 0 && sequence == earlier.sequence
            && idleSequence > earlier.idleSequence && invalidatedAt == earlier.invalidatedAt
    }
}

/// A single observation boundary, sampled before a fresh walk and again on
/// either side of the live focus probe. No AX handles, strings or pixels.
struct DesktopEvidence: Sendable {
    let taskID: UUID
    let instant: ContinuousClock.Instant
    let changes: DesktopChanges.Revision
    let input: UInt64
    let frame: DesktopFrameEvidence

    private func unchanged(_ current: Self?) -> Bool {
        guard let current else { return false }
        return current.taskID == taskID && current.changes == changes && current.input == input
            && current.instant >= instant && current.instant < instant + .milliseconds(1200)
            && current.frame.confirms(frame)
    }

    /// A change while waiting on AX must also revoke a hit. The sampler
    /// returns nil for lost ownership, policy changes or superseded handles.
    @MainActor
    func permitsReuse(sample: () -> Self?, verifyFocus: () async -> Bool) async -> Bool {
        guard !Task.isCancelled, unchanged(sample()), await verifyFocus() else { return false }
        return !Task.isCancelled && unchanged(sample())
    }

    // Closed list, checked independently on streamed steps and the final
    // plan. For instance cdp_eval can mutate, even if the screen looks idle.
    static func isReadOnly(_ op: String) -> Bool {
        switch op {
        case "wait_ms", "web_search", "fetch_url": true
        default: false
        }
    }
}
