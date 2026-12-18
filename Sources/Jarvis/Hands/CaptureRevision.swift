/// Serialized by AccessibilityEngine's cache lock. A delayed warm-up must not
/// publish its handles over a newer, already running foreground observation.
struct CaptureRevision {
    private var issued: UInt64 = 0
    private var published: UInt64 = 0

    mutating func begin() -> UInt64 {
        issued += 1
        return issued
    }

    mutating func publish(_ candidate: UInt64) -> Bool {
        guard candidate == issued, candidate > published else { return false }
        published = candidate
        return true
    }

    func matches(_ generation: UInt64) -> Bool {
        generation != 0 && generation == published && generation == issued
    }
}
