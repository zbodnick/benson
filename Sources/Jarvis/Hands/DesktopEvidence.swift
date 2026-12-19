import Foundation

/// AX registration is optional. Don't join a blocked IPC when the deadline
/// wins: only a completed source can be returned to the main run loop.
enum DesktopRegistration {
    static func arm<Source: Sendable>(
        until deadline: ContinuousClock.Instant,
        _ operation: @escaping @Sendable () async -> Source?
    ) async -> Source? {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
        let ready = PredictionReadiness()
        let worker = Task.detached(priority: .userInitiated) {
            defer { ready.finish() }
            return await operation()
        }
        guard await ready.wait(until: deadline) else {
            worker.cancel()
            return nil
        }
        let source = await worker.value
        return !Task.isCancelled && ContinuousClock.now < deadline ? source : nil
    }
}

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
}

/// A single observation boundary, sampled before a fresh walk and again on
/// either side of the live focus probe. No AX handles, strings or pixels.
struct DesktopEvidence: Sendable {
    let taskID: UUID
    let instant: ContinuousClock.Instant
    let changes: DesktopChanges.Revision
    let input: UInt64
    let frame: DesktopFrameEvidence

    private func continuous(through current: Self) -> Bool {
        current.taskID == taskID && current.changes == changes && current.input == input
            && current.instant >= instant && current.instant < instant + .milliseconds(1200)
            && frame.sequence != 0 && current.frame.sequence == frame.sequence
            && current.frame.invalidatedAt == frame.invalidatedAt
    }

    /// Require a later idle event than the *end* of the walk, while charging
    /// the walk itself against the original deadline.
    func completingCapture(at end: Self?) -> Self? {
        guard let end, continuous(through: end), end.frame.idleSequence >= frame.idleSequence else { return nil }
        return Self(taskID: taskID, instant: instant, changes: changes, input: input, frame: end.frame)
    }

    private func unchanged(_ current: Self?) -> Bool {
        guard let current, continuous(through: current) else { return false }
        return current.frame.idle && current.frame.idleSequence > frame.idleSequence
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
