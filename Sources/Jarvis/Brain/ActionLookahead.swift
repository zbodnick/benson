import Foundation

/// The model keeps planning while the current effect runs. A newly arrived
/// direct text dependency replaces a generic click wait with live focus checks.
/// One producer, one wait per click. No command or target is retained.
final class NextStepSignal: @unchecked Sendable {
    private let lock = NSLock()
    private let signal = AsyncStream<Void>.makeStream()
    private var focus = false

    var bindsFocus: Bool { lock.withLock { focus } }

    func resolve(bindsFocus: Bool) {
        // Non-text successors still require the original settle interval.
        guard bindsFocus else { return }
        lock.withLock { focus = true }
        signal.continuation.finish()
    }

    func waitForFocus(until deadline: ContinuousClock.Instant) async -> Bool {
        guard !Task.isCancelled else { return false }
        if bindsFocus { return true }
        guard ContinuousClock.now < deadline else { return false }
        let end = signal.continuation
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            end.finish()
        }
        defer { timer.cancel() }
        for await _ in signal.stream {}
        return !Task.isCancelled && bindsFocus
    }
}

/// At most one pending local plan per runner. No UI, captures or provider calls
/// in the producer. The consumer never waits on a miss and cannot consume a
/// result from a different step or a superseded run.
final class ActionLookahead<Plan: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (index: Int, task: Task<Void, Never>)?
    private var result: Plan?
    private var closed = false
    private var consumed = -1

    @discardableResult
    func start(index: Int, prepare: @escaping @Sendable () async -> Plan?) -> Task<Void, Never>? {
        lock.withLock {
            guard !closed, index > consumed, pending == nil else { return nil }
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled, let plan = await prepare(), !Task.isCancelled else { return }
                self?.publish(plan, at: index)
            }
            pending = (index, task)
            return task
        }
    }

    private func publish(_ plan: Plan, at index: Int) {
        lock.withLock {
            guard !closed, pending?.index == index, index > consumed else { return }
            result = plan
        }
    }

    func take(index: Int) -> Plan? {
        var cancel: Task<Void, Never>?
        defer { cancel?.cancel() }
        return lock.withLock {
            guard !closed, index > consumed else { return nil }
            consumed = index
            guard let work = pending, work.index <= index else { return nil }
            pending = nil
            cancel = work.task
            defer { result = nil }
            return work.index == index ? result : nil
        }
    }

    func close() {
        let task = lock.withLock {
            closed = true
            let task = pending?.task
            pending = nil
            result = nil
            return task
        }
        task?.cancel()
    }
}
