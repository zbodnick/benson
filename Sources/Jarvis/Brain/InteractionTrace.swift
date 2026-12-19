import Foundation

/// Opt-in, process-local timings. Only closed enums and numeric measurements
/// cross the output boundary. In particular, never serialize an ActionStep.
final class InteractionTrace: @unchecked Sendable {
    enum Source: String, Codable { case command, voice, dictation, automatic, preparation, draft }
    enum End: String, Codable { case unfinished, cancelled, uncertain, local, planned, ignored, verifiedDictation, prepared }
    enum Stage: String, Codable {
        case ax, frame, confirmation, settle, execution, localLookup, verification
    }
    enum Count: String, Codable {
        case turn, modelRequest, preparedPlan, reusedAX, reusedFrame, attempted, verifiedEdit
        case failedStep, rejectedDraft, lookaheadStarted, lookaheadUsed, observedEffect, uncertainEffect
    }
    struct Speech: Sendable {
        let commit: ContinuousClock.Instant
        let endpoint: ContinuousClock.Instant?
    }
    struct Sample: Encodable {
        let version = 1
        let source: Source
        var end: End = .unfinished
        var elapsedMs = 0
        var endpointToCommitMs: Int?
        var commitToReadyMs: Int?
        var firstAttemptMs: Int?
        var lastVerifiedEditMs: Int?
        var lastObservedEffectMs: Int?
        var stopToDrainMs: Int?
        var stagesMs: [String: Int] = [:]
        var stagesRun: [String: Int] = [:]
        var counts: [String: Int] = [:]
        var reportedUSD: Double?
        var reportedPlannerMs: Int?
    }

    @TaskLocal static var current: InteractionTrace?
    @TaskLocal static var speech: Speech?
    static let enabled = ProcessInfo.processInfo.environment["BENSON_TIMINGS"] == "1"
    private static let output = DispatchQueue(label: "benson.timings", qos: .utility)

    static func begin(_ source: Source, at start: ContinuousClock.Instant = .now) -> InteractionTrace? {
        guard enabled else { return nil }
        return InteractionTrace(source, at: start, speech: speech)
    }

    private let lock = NSLock()
    private var sample: Sample
    private let start: ContinuousClock.Instant
    private var stop: ContinuousClock.Instant?
    private var sealed = false

    init(_ source: Source, at start: ContinuousClock.Instant, speech: Speech? = nil) {
        self.start = start
        sample = Sample(source: source)
        if let speech {
            sample.commitToReadyMs = Self.ms(speech.commit, start)
            if let endpoint = speech.endpoint {
                sample.endpointToCommitMs = Self.ms(endpoint, speech.commit)
            }
        }
    }

    private static func ms(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Int {
        let parts = a.duration(to: b).components
        return max(0, Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000))
    }

    func count(_ event: Count, at now: ContinuousClock.Instant = .now) {
        lock.withLock {
            guard !sealed else { return }
            sample.counts[event.rawValue, default: 0] += 1
            switch event {
            case .attempted where sample.firstAttemptMs == nil: sample.firstAttemptMs = Self.ms(start, now)
            case .verifiedEdit: sample.lastVerifiedEditMs = Self.ms(start, now)
            case .observedEffect: sample.lastObservedEffectMs = Self.ms(start, now)
            default: break
            }
        }
    }

    func record(_ stage: Stage, since began: ContinuousClock.Instant, at now: ContinuousClock.Instant = .now) {
        lock.withLock {
            guard !sealed else { return }
            sample.stagesMs[stage.rawValue, default: 0] += Self.ms(began, now)
            sample.stagesRun[stage.rawValue, default: 0] += 1
        }
    }

    func response(ms: Int, usd: Double?) {
        lock.withLock {
            guard !sealed else { return }
            sample.reportedPlannerMs = (sample.reportedPlannerMs ?? 0) + max(0, ms)
            if let usd, usd.isFinite, usd >= 0 { sample.reportedUSD = (sample.reportedUSD ?? 0) + usd }
        }
    }

    func stopping(at now: ContinuousClock.Instant = .now) {
        lock.withLock { if stop == nil { stop = now } }
    }

    func outcome(_ end: End) {
        lock.withLock {
            guard !sealed, sample.end != .uncertain else { return }
            sample.end = end
        }
    }

    func seal(cancelled: Bool, at now: ContinuousClock.Instant = .now) -> Sample? {
        lock.withLock {
            guard !sealed else { return nil }
            sealed = true
            if cancelled && sample.end != .uncertain { sample.end = .cancelled }
            if let stop { sample.stopToDrainMs = Self.ms(stop, now) }
            sample.elapsedMs = Self.ms(start, now)
            return sample
        }
    }

    func finish(cancelled: Bool = Task.isCancelled) {
        guard Self.enabled, let sample = seal(cancelled: cancelled) else { return }
        Self.output.async {
            guard let json = try? JSONEncoder().encode(sample) else { return }
            var record = Data("BENSON_TIMING ".utf8)
            record.append(json)
            record.append(10)
            try? FileHandle.standardError.write(contentsOf: record)
        }
    }
}
