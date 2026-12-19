import Foundation

/// Completion means dispatch, not that the application accepted the gesture.
/// Any stop can be partial. Never replay the request to recover.
public enum GestureOutcome: Error, Equatable, Sendable {
    case completed, cancelled, takeover, wrongForeground, unavailable, drift, timedOut, invalid, dispatchFailed
}

/// Synchronous, deterministic state machine. Only the adapter reads the clock,
/// polls the pointer, sleeps or posts events. No AX, screenshots or model calls.
struct LocalReflex {
    enum Gesture: Sendable {
        case move(CGPoint, durationMs: Int, dwellUs: UInt32 = 0)
        case drag(CGPoint, CGPoint)
        case click(CGPoint, count: Int, right: Bool)
        case scroll(CGPoint?, x: Int32, y: Int32, steps: Int, delayUs: UInt32)
    }

    enum Event: Equatable {
        case move(CGPoint)
        case down(CGPoint, right: Bool, count: Int)
        case drag(CGPoint, from: CGPoint)
        case up(CGPoint)
        case scroll(x: Int32, y: Int32)
        case restore(CGPoint)
    }

    struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }

    let now: () -> TimeInterval
    let observe: () -> Sample?
    let stop: () -> GestureOutcome?
    let sleep: (UInt32) -> Void
    let send: (Event) -> Bool

    static func glideDuration(distance: CGFloat, maxMs: Int) -> Int {
        guard distance >= 18, maxMs > 0 else { return 0 }
        let floorMs = min(12, maxMs)
        if distance >= 578 { return maxMs }
        let fraction = (distance - 18) / 560
        return floorMs + Int((fraction * CGFloat(maxMs - floorMs)).rounded())
    }

    private static func valid(_ p: CGPoint) -> Bool {
        abs(p.x) <= 100_000 && abs(p.y) <= 100_000
    }

    func run(_ gesture: Gesture, preserveCursor: Bool = false) -> GestureOutcome {
        let deadline = now() + 0.75
        var last = CGPoint.zero
        var sampledAt: TimeInterval = 0
        var held = false
        var corrections = 0

        func check() throws {
            if let reason = stop() { throw reason }
            guard now() <= deadline else { throw GestureOutcome.timedOut }
        }

        func freshPoint() -> CGPoint? {
            let requested = now()
            guard let sample = observe(), Self.valid(sample.point) else { return nil }
            let received = now()
            guard sample.time >= requested, sample.time <= received,
                  received - requested <= 0.020 else { return nil }
            sampledAt = sample.time
            return sample.point
        }

        func read() throws {
            try check()
            guard let point = freshPoint() else { throw GestureOutcome.unavailable }
            last = point
            try check()
        }

        // An up is reserved before its down is sent. Cleanup alone bypasses
        // cancellation; use the actual position, never the planned endpoint.
        func release(at expected: CGPoint? = nil) throws {
            held = false
            let observed = freshPoint()
            last = observed ?? last
            guard send(.up(last)) else { throw GestureOutcome.dispatchFailed }
            guard observed != nil else { throw GestureOutcome.unavailable }
            if let expected, distance(expected) > 1.5 { throw GestureOutcome.drift }
        }
        defer { if held { try? release() } }

        func post(_ event: Event) throws {
            try check()
            guard now() - sampledAt <= 0.020 else { throw GestureOutcome.unavailable }
            guard send(event) else { throw stop() ?? GestureOutcome.dispatchFailed }
        }

        func distance(_ point: CGPoint) -> CGFloat {
            hypot(last.x - point.x, last.y - point.y)
        }

        // Dwell and wheel movement never authorize recentering.
        func wait(_ us: UInt32, at point: CGPoint) throws {
            var remaining = us
            while remaining > 0 {
                try check()
                let slice = min(8_000, remaining)
                sleep(slice)
                remaining -= slice
                try read()
                guard distance(point) <= 1.5 else { throw GestureOutcome.drift }
            }
        }

        func move(_ target: CGPoint, delayUs: UInt32) throws {
            func advance() throws {
                try post(held ? .drag(target, from: last) : .move(target))
                last = target // fallback for release if sampling becomes unavailable
                sleep(min(delayUs, 8_000))
                try read()
            }
            try advance()
            if distance(target) > 1.5 {
                // One small absolute correction per motion slice. Never
                // extrapolate beyond the approved path or chase a moving user.
                guard distance(target) <= 8, corrections < 2 else { throw GestureOutcome.drift }
                corrections += 1
                try advance()
                guard distance(target) <= 1.5 else { throw GestureOutcome.drift }
            }
            if delayUs > 8_000 { try wait(delayUs - 8_000, at: target) }
        }

        func glide(_ point: CGPoint, durationMs: Int) throws {
            guard Self.valid(point), (0...100).contains(durationMs) else { throw GestureOutcome.invalid }
            let start = last
            let d = distance(point)
            let duration = preserveCursor ? 0 : Self.glideDuration(distance: d, maxMs: durationMs)
            let steps = duration == 0 ? 1 : min(9, Int(d / 130) + 3)
            for i in 1...steps {
                let u = 1 - CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: point.x + (start.x - point.x) * u * u * u,
                                y: point.y + (start.y - point.y) * u * u * u)
                try move(p, delayUs: UInt32(max(4_000, duration * 1_000 / steps)))
            }
        }

        func press(_ point: CGPoint, right: Bool, count: Int) throws {
            try post(.down(point, right: right, count: count))
            last = point
            held = true
        }

        do {
            try read()
            let saved = last
            var restore = preserveCursor
            switch gesture {
            case let .move(point, duration, dwell):
                guard dwell <= 150_000 else { throw GestureOutcome.invalid }
                try glide(point, durationMs: duration)
                try wait(dwell, at: point)
            case let .drag(start, end):
                guard Self.valid(end) else { throw GestureOutcome.invalid }
                try glide(start, durationMs: 80)
                try wait(14_000, at: start)
                try press(start, right: false, count: 1)
                try wait(45_000, at: start)
                for i in 1...14 {
                    let t = CGFloat(i) / 14
                    let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                    try move(p, delayUs: 12_000)
                }
                try wait(35_000, at: end)
                try release(at: end)
                if restore { try wait(25_000, at: end) }
            case let .click(point, count, right):
                guard (1...3).contains(count) else { throw GestureOutcome.invalid }
                try glide(point, durationMs: 38)
                try wait(6_000, at: point)
                for n in 1...count {
                    try press(point, right: right, count: n)
                    try wait(28_000, at: point)
                    try release(at: point)
                    if n < count { try wait(24_000, at: point) }
                }
                if restore { try wait(25_000, at: point) }
            case let .scroll(point, x, y, steps, delay):
                guard (1...12).contains(steps), delay <= 20_000,
                      (-4096...4096).contains(x), (-4096...4096).contains(y),
                      x != 0 || y != 0 else { throw GestureOutcome.invalid }
                if let point {
                    try glide(point, durationMs: 38)
                    try wait(8_000, at: point)
                } else {
                    restore = false
                }
                // Difference of cumulative weights preserves each signed
                // total exactly, without a reverse-direction rounding tail.
                let total = steps * (steps + 1) / 2
                var weight = 0
                for i in 0..<steps {
                    let next = weight + steps - i
                    func chunk(_ pixels: Int32) -> Int32 {
                        Int32((Int(pixels) * next) / total - (Int(pixels) * weight) / total)
                    }
                    let dx = chunk(x), dy = chunk(y)
                    if dx != 0 || dy != 0 { try post(.scroll(x: dx, y: dy)) }
                    weight = next
                    if i + 1 < steps { try wait(max(4_000, delay), at: point ?? saved) }
                }
                if restore { try wait(12_000, at: point ?? saved) }
            }
            if restore { try post(.restore(saved)) }
            try check()
            return .completed
        } catch let reason as GestureOutcome {
            return reason
        } catch {
            return .dispatchFailed
        }
    }
}
