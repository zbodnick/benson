import Foundation

/// A narrow local postcondition, never a statement about the user's whole goal.
/// The discriminator is process-local; neither model feedback nor the command's
/// replay guard needs to retain a menu path, window title or destination URL.
struct LocalEffect: Hashable, Sendable {
    enum Kind: String, Sendable {
        case activation = "requested app frontmost"
        case navigation = "requested browser destination"
        case cycle = "different focused window"
        case newWindow = "new focused window"
        case minimize = "original window minimized"
        case layout = "requested window bounds"
        case dialog = "new focused dialog"
        case menu = "menu effect"
        case submit = "Return outcome"
    }

    let kind: Kind
    private let discriminator: Int

    init(_ kind: Kind, target: String = "") {
        self.kind = kind
        discriminator = target.hashValue
    }

    /// Receives InputInjector.parseChordTokens output. Don't wait for arbitrary
    /// typing, scrolling, copy, or shortcuts with app-specific meanings.
    static func shortcut(_ tokens: [String]) -> Self? {
        let keys = tokens.map { $0.lowercased() }
        guard keys.count == 2, keys.contains(where: { ["cmd", "command", "meta", "super", "⌘"].contains($0) })
        else { return nil }
        if keys.contains("m") { return Self(.minimize) }
        if keys.contains("n") { return Self(.newWindow) }
        if keys.contains("o") { return Self(.dialog) }
        if keys.contains(where: { ["`", "grave", "backtick"].contains($0) }) { return Self(.cycle) }
        return nil
    }

    static func menuLeaf(_ path: String) -> String {
        (path.components(separatedBy: ">").last ?? path)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
    }

    static func menu(_ path: String) -> Self {
        let leaf = menuLeaf(path)
        switch leaf {
        case "open", "save as", "print", "export": return Self(.dialog)
        case "new window": return Self(.newWindow)
        case "minimize": return Self(.minimize)
        default: return Self(.menu, target: leaf)
        }
    }

    /// Retain the exact path, port, query and fragment. A host match, the first
    /// CDP tab, a redirect, or a title match is not evidence for this check.
    static func destination(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URLComponents(string: s.contains("://") ? s : "https://" + s),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        url.scheme = scheme
        url.host = host
        if url.path.isEmpty { url.path = "/" }
        return url.string
    }

    static func matchesDestination(_ raw: String, observed: String?) -> Bool {
        guard let expected = destination(raw), let observed, observed.contains("://") else { return false }
        return destination(observed) == expected
    }

    static func matchesTab(_ raw: String, id: String, tabs: [(id: String, url: String)]) -> Bool {
        guard !id.isEmpty else { return false }
        let matches = tabs.filter { $0.id == id }
        return matches.count == 1 && matchesDestination(raw, observed: matches.first?.url)
    }

    static func activated(_ launchedPID: Int32?, frontPID: Int32?) -> Bool {
        guard let launchedPID, launchedPID > 0 else { return false }
        return frontPID == launchedPID
    }
}

/// Only the identity of the focused AX window and the attributes needed for
/// this check are read. `nil` means unknown; absence is not a transition.
struct WindowEvidence<ID: Equatable> {
    let pid: Int32
    let focused: ID
    var windows: [ID]?
    var dialog: Bool?
    var frame: CGRect?

    func confirms(_ kind: LocalEffect.Kind, after: Self, target: CGRect? = nil) -> Bool {
        guard pid > 0, pid == after.pid else { return false }
        switch kind {
        case .cycle:
            return focused != after.focused && windows?.contains(after.focused) == true
        case .newWindow, .dialog:
            guard focused != after.focused, windows?.contains(after.focused) == false else { return false }
            return after.dialog == (kind == .dialog)
        case .layout:
            guard focused == after.focused, let target, let frame = after.frame,
                  !target.isEmpty, !frame.isEmpty else { return false }
            return abs(frame.minX - target.minX) <= 2 && abs(frame.minY - target.minY) <= 2
                && abs(frame.width - target.width) <= 2 && abs(frame.height - target.height) <= 2
        default: return false
        }
    }
}

enum EffectOutcome: Sendable {
    case dispatched  // accepted, no reliable local check
    case observed    // only the named postcondition
    case uncertain   // ambiguous dispatch, lost context or timed out

    enum Probe: Sendable { case matched, pending, invalid }

    func unconfirmed(_ effect: LocalEffect) -> LocalEffect? {
        self == .observed ? nil : effect
    }

    /// Retry reads only. Each production probe also bounds its own IPC.
    static func observe(
        budget: Duration = .milliseconds(300), interval: Duration = .milliseconds(25),
        probe: () async -> Probe
    ) async -> Self {
        let start = ContinuousClock.now
        defer { InteractionTrace.current?.record(.verification, since: start) }
        let deadline = start + budget
        while !Task.isCancelled && ContinuousClock.now < deadline {
            let result = await probe()
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return .uncertain }
            switch result {
            case .matched: return .observed
            case .invalid: return .uncertain
            case .pending:
                do { try await Task.sleep(until: min(deadline, .now + interval), clock: .continuous) }
                catch { return .uncertain }
            }
        }
        return .uncertain
    }

    func detail(for effect: LocalEffect) -> String {
        switch self {
        case .observed: return "Observed: \(effect.kind.rawValue)."
        case .dispatched: return "Dispatched; \(effect.kind.rawValue) not verified. Do not repeat."
        case .uncertain: return "Uncertain: could not confirm \(effect.kind.rawValue). Do not repeat."
        }
    }
}
