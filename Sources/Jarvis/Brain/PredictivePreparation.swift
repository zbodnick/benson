import Foundation

/// Timer comparisons intentionally erase punctuation. Executable plans must not:
/// even case, internal whitespace or the Unicode spelling of a path can matter.
struct DraftCommand: Equatable, Sendable {
    let text: String
    let fromOpenSession: Bool

    init(_ command: String, fromOpenSession: Bool) {
        text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fromOpenSession = fromOpenSession
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fromOpenSession == rhs.fromOpenSession && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

/// Cheap checks before waiting for in-flight work. Never sufficient to release a
/// result: the AX cache generation and actual window / focus must also be live.
struct PredictionContext: Equatable, Sendable {
    var pid: Int32
    var bundleID: String
    var appName: String
    var privacyEnabled: Bool
    var excludedApps: Set<String>
    var cdpPort: Int?
    var shellAllowed: Bool
    var backgroundMode: Bool
    var requireVoiceConfirmation: Bool
    var screens: [CGRect]
}

struct PredictionImage: Equatable, Sendable {
    var preferWindow: Bool
    var cursor: CGPoint
    var retinaCenter: CGPoint?
    var maxWidth: Int
    var wantsVision: Bool
    var nonVisual: Bool

    func covers(_ requested: Self) -> Bool {
        preferWindow == requested.preferWindow && cursor == requested.cursor
            && retinaCenter == requested.retinaCenter && maxWidth >= requested.maxWidth
            && wantsVision == requested.wantsVision && nonVisual == requested.nonVisual
    }
}

struct PredictionRequest: Sendable {
    let started: ContinuousClock.Instant
    let context: PredictionContext
    let image: PredictionImage
    let ringHash: UInt64

    // Bound age from the *start* of capture, not completion of a slow task.
    var deadline: ContinuousClock.Instant { started + .milliseconds(1400) }

    func matches(_ current: PredictionContext?, ringHash: UInt64, now: ContinuousClock.Instant) -> Bool {
        started <= now && now < deadline && context == current && self.ringHash == ringHash
    }

    enum Reuse: Equatable { case miss, contextOnly, full }

    /// Coalescing joins in-flight reads only. Always validate again before use.
    func canShare(with next: Self) -> Reuse {
        guard matches(next.context, ringHash: next.ringHash, now: next.started) else { return .miss }
        return image.covers(next.image) ? .full : .contextOnly
    }

    func reframed(_ newImage: PredictionImage) -> Self {
        Self(started: started, context: context, image: newImage, ringHash: ringHash)
    }

    func reuse(
        current: PredictionContext?, ringHash: UInt64, now: ContinuousClock.Instant,
        generationCurrent: Bool, focusCurrent: Bool, hasFrame: Bool, requested: PredictionImage
    ) -> Reuse {
        guard generationCurrent, focusCurrent, matches(current, ringHash: ringHash, now: now) else {
            return .miss
        }
        // Different grounding or resolution never invalidates the AX tree by
        // itself. Never treat an unavailable pixel hash as image validation.
        guard image.covers(requested), hasFrame ? ringHash != 0 : !requested.wantsVision else {
            return .contextOnly
        }
        return .full
    }
}

/// Tier 0 can consume just the AX read without waiting for CDP, JPEG encoding
/// or triage. A replacement crop can join the same read without extending its TTL.
struct PreparedRead<Value: Sendable>: Sendable {
    let task: Task<Value?, Never>
    private let readiness: PredictionReadiness

    init(_ operation: @escaping @MainActor @Sendable () async -> Value?) {
        let signal = PredictionReadiness()
        readiness = signal
        task = Task { @MainActor in
            defer { signal.finish() }
            guard !Task.isCancelled else { return nil }
            return await operation()
        }
    }

    func result(until deadline: ContinuousClock.Instant) async -> Value? {
        guard await readiness.wait(until: deadline) else { return nil }
        return await task.value
    }
}

/// One-shot notification for a capture or the first actionable draft result.
/// No payload: the caller still has to validate the result after suspension.
struct PredictionReadiness: Sendable {
    private let signal = AsyncStream<Void>.makeStream()

    func finish() { signal.continuation.finish() }

    func wait(until deadline: ContinuousClock.Instant) async -> Bool {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            finish()
        }
        defer { timeout.cancel() }
        for await _ in signal.stream {}
        return !Task.isCancelled && ContinuousClock.now < deadline
    }
}
