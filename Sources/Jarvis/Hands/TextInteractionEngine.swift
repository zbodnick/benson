import AppKit
import ApplicationServices
import Foundation

/// Immutable, process-local AX handles. Never put these or editor contents in a
/// prompt, snapshot cache, persistent journal, or log.
struct TextTargetBinding: @unchecked Sendable {
    let pid: pid_t
    let appName: String
    let bundleID: String
    let isSearchField: Bool
    fileprivate var revision: UInt64
    fileprivate let app: AXUIElement
    fileprivate let window: AXUIElement
    fileprivate let element: AXUIElement
    fileprivate let role: String
    fileprivate let subrole: String
}

struct TextEditReceipt: Sendable {
    let target: TextTargetBinding
    let canUndo: Bool
    fileprivate let stamp: TextReadback.Stamp
    fileprivate var prior: TextReadback.Stamp? = nil
    fileprivate var startedEmpty = false

    /// A single dictation session is bound to one control. Require continuity
    /// across *all* chunks before offering a whole-draft revision.
    static func wholeDraft(_ chunks: [Self]) -> Self? {
        guard let first = chunks.first, first.startedEmpty,
              chunks.allSatisfy({ CFEqual(first.target.element, $0.target.element) && $0.canUndo }),
              zip(chunks, chunks.dropFirst()).allSatisfy({ $0.stamp == $1.prior }) else { return nil }
        return chunks.last
    }
}

struct TextEditResult: Sendable {
    let outcome: TextDispatchOutcome
    let detail: String
    let receipt: TextEditReceipt?
    var dispatched: Bool { outcome.dispatched }
    var verified: Bool { receipt != nil }

    static func refused(_ reason: String) -> Self {
        Self(outcome: .notSent, detail: reason, receipt: nil)
    }
}

/// Call synchronously off main. Serialize physical edits, not target checks:
/// two overlapping jobs must not interleave Unicode chunks or pasteboard ownership.
final class TextInteractionEngine: Sendable {
    static let shared = TextInteractionEngine()
    private let editing = NSLock()
    private let input = InputInjector.shared
    private let ax = AccessibilityEngine.shared
    private init() {}

    func capture(
        privacyShieldEnabled: Bool = true, excludedAppNames: Set<String> = [],
        expectedPID: pid_t? = nil, expectedPoint: CGPoint? = nil
    ) -> TextTargetBinding? {
        bind(privacyShieldEnabled: privacyShieldEnabled, excludedAppNames: excludedAppNames,
             expectedPID: expectedPID, expectedPoint: expectedPoint)
    }

    /// Named dictation: focus the hit-tested editor by AX handle, not by click.
    func focus(
        _ element: AXUIElement, at point: CGPoint, expectedPID: pid_t,
        privacyShieldEnabled: Bool, excludedAppNames: Set<String>, isCancelled: () -> Bool
    ) -> TextTargetBinding? {
        bind(privacyShieldEnabled: privacyShieldEnabled, excludedAppNames: excludedAppNames,
             expectedPID: expectedPID, expectedPoint: point, requested: element,
             mayFocus: true, isCancelled: isCancelled)
    }

    /// A pair of batched identity/metadata reads; never fetches the field value.
    func isCurrent(_ target: TextTargetBinding) -> Bool {
        guard isFrontmost(target),
              let live = focus(of: target.app), let element = live.element,
              CFEqual(live.window, target.window), CFEqual(element, target.element),
              let field = fieldInfo(target.element, in: target.window),
              field.role == target.role, field.subrole == target.subrole,
              !target.isSearchField || field.isSearchField else { return false }
        return isFrontmost(target)
    }

    func validate(_ receipt: TextEditReceipt) -> Bool {
        guard !Task.isCancelled, isCurrent(receipt.target),
              readback(receipt.target)?.stamp == receipt.stamp else { return false }
        // Stop can arrive during either blocking AX probe. Don't authorize a
        // dependent Return or Undo just because the field still matches.
        return isCurrent(receipt.target) && !Task.isCancelled
    }

    /// An explicit Undo click itself invalidates the original input revision.
    /// Keep the original AX handles and require an exact fingerprint and caret;
    /// only the revision baseline changes, and only for this one check.
    func validateForUndo(_ receipt: TextEditReceipt) -> Bool {
        guard receipt.canUndo else { return false }
        var target = receipt.target
        target.revision = input.userInputRevision
        return validate(TextEditReceipt(target: target, canUndo: true, stamp: receipt.stamp))
    }

    func edit(
        _ text: String, in target: TextTargetBinding, mode: TextEditMode = .insert,
        prepared: InputInjector.TextPlan? = nil,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> TextEditResult {
        guard editing.try() else { return .refused("Another text edit is in progress.") }
        defer { editing.unlock() }
        guard !isCancelled(), isFrontmost(target), text.utf16.count <= TextReadback.limit else {
            return .refused("Text not sent: edit cancelled, too large or focus changed.")
        }
        // Capture just before the first event. Paste can have an intervening
        // clipboard snapshot, so require the same state on its second preflight.
        var prior: TextReadback?
        var expected: String?
        let outcome = input.dispatchText(text, to: target.pid, prepared: prepared) { sentUnits in
            guard !isCancelled(), self.isCurrent(target),
                  let live = self.readback(target, includeValue: sentUnits == 0) else { return false }
            if sentUnits == 0 {
                guard live.value != nil, live.allows(mode, isSearchField: target.isSearchField),
                      let updated = live.expectedValue(inserting: text),
                      prior == nil || prior?.stamp == live.stamp else { return false }
                prior = live
                expected = updated
            } else {
                guard let prior, live.selection == NSRange(location: (prior.selection?.location ?? 0) + sentUnits,
                                                            length: 0) else { return false }
            }
            return self.isFrontmost(target) && !isCancelled()
        }
        guard let before = prior, let expected else {
            return .refused("Text not sent: cannot safely verify this field, selection or input method.")
        }
        return verify(outcome, target: target, before: before, expected: expected, isCancelled: isCancelled)
    }

    func reviseDraft(_ receipt: TextEditReceipt, value: String, privacy: Bool, excluded: Set<String>) -> TextEditResult {
        setWholeValue(value, on: receipt.target.element, backgroundOnly: true,
                      privacyShieldEnabled: privacy, excludedAppNames: excluded,
                      expected: receipt, isCancelled: { Task.isCancelled })
    }

    /// The only whole-field operation. Bind the cached element itself, never a
    /// click at its former coordinates. An AX error is not permission to type.
    func setWholeValue(
        _ value: String, on element: AXUIElement, backgroundOnly: Bool,
        privacyShieldEnabled: Bool, excludedAppNames: Set<String>, expected: TextEditReceipt? = nil,
        isCancelled: () -> Bool
    ) -> TextEditResult {
        guard editing.try() else { return .refused("Another text edit is in progress.") }
        defer { editing.unlock() }
        guard !value.utf8.contains(0), value.utf16.count <= TextReadback.limit, !isCancelled(),
              let target = bind(privacyShieldEnabled: privacyShieldEnabled, excludedAppNames: excludedAppNames,
                                requested: element, mayFocus: !backgroundOnly, isCancelled: isCancelled),
              isCurrent(target), let before = readback(target), let original = before.value,
              !isCancelled(), isCurrent(target) else {
            return .refused("Cannot safely bind and verify this AX text field.")
        }
        if let expected, before.stamp != expected.stamp || !isCurrent(expected.target) {
            return .refused("The draft changed. I left it alone.")
        }
        if original.utf16.elementsEqual(value.utf16), let stamp = before.stamp {
            return TextEditResult(outcome: .notSent, detail: "Field already matches.",
                                  receipt: TextEditReceipt(target: target, canUndo: false, stamp: stamp))
        }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue, isCurrent(target), readback(target)?.stamp == before.stamp,
              isFrontmost(target), !isCancelled() else {
            return .refused("Cannot safely set this field's value.")
        }
        let error = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
        return verify(error == .success ? .axWrite : .uncertainAXWrite, target: target,
                      before: before, expected: value, isCancelled: isCancelled)
    }

    private func verify(
        _ outcome: TextDispatchOutcome, target: TextTargetBinding, before: TextReadback,
        expected: String, isCancelled: () -> Bool
    ) -> TextEditResult {
        guard outcome.dispatched else { return .refused("Text not sent: input unavailable or interrupted.") }
        // Some editors apply posted events asynchronously. Retry reads only,
        // with a fast first probe and a bounded wait even if AX is unresponsive.
        let deadline = ContinuousClock.now + .milliseconds(150)
        if outcome != .partial {
            for delay: useconds_t in [0, 10_000, 22_000, 44_000] {
                guard !isCancelled(), isFrontmost(target), ContinuousClock.now < deadline else { break }
                if delay > 0 { usleep(delay) }
                guard !isCancelled(), isCurrent(target) else { break }
                guard let after = readback(target), after.verifies(expected, replacing: before),
                      let stamp = after.stamp else { continue }
                guard isCurrent(target), !isCancelled() else { break }
                let receipt = TextEditReceipt(target: target, canUndo: outcome == .posted && stamp.selection?.length == 0,
                                              stamp: stamp, prior: before.stamp, startedEmpty: before.count == 0)
                return TextEditResult(outcome: outcome, detail: "Text edit verified.", receipt: receipt)
            }
        }
        return TextEditResult(outcome: outcome,
                              detail: "Text may have changed; could not verify the edit. Do not retry or submit.",
                              receipt: nil)
    }
}

private extension TextInteractionEngine {
    func isFrontmost(_ target: TextTargetBinding) -> Bool {
        guard input.userInputRevision == target.revision, !input.isSecureInputActive(),
              let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.processIdentifier == target.pid && (front.bundleIdentifier ?? "") == target.bundleID
    }

    func bind(
        privacyShieldEnabled: Bool, excludedAppNames: Set<String>,
        expectedPID: pid_t? = nil, expectedPoint: CGPoint? = nil,
        requested: AXUIElement? = nil, mayFocus: Bool = false,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> TextTargetBinding? {
        let revision = input.userInputRevision
        guard !isCancelled(), !input.isSecureInputActive(), ax.isTrusted(prompt: false),
              let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier
        let name = front.localizedName ?? ""
        let bundleID = front.bundleIdentifier ?? ""
        guard pid > 0, pid != getpid(), expectedPID == nil || expectedPID == pid,
              !name.isEmpty || !bundleID.isEmpty, !PrivacyAppPolicy.isSystemSecurityOrSelf(bundleID: bundleID),
              !privacyShieldEnabled || !PrivacyAppPolicy.isPrivacyBlocked(
                  appName: name, bundleID: bundleID, userExcludedApps: excludedAppNames
              ) else { return nil }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let live = focus(of: app), let element = requested ?? live.element else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(live.window, &owner) == .success, owner == pid,
              AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.10)
        guard let field = fieldInfo(element, in: live.window) else { return nil }
        let target = TextTargetBinding(pid: pid, appName: name, bundleID: bundleID, isSearchField: field.isSearchField,
                                       revision: revision, app: app, window: live.window, element: element,
                                       role: field.role, subrole: field.subrole)
        if let expectedPoint, !matchesHit(target, at: expectedPoint) { return nil }
        if live.element.map({ CFEqual(element, $0) }) != true {
            guard mayFocus, field.hasWindow, isFrontmost(target), !isCancelled(),
                  AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
                  isCurrent(target) else { return nil }
        }
        return isFrontmost(target) && !isCancelled() ? target : nil
    }

    func focus(of app: AXUIElement) -> (window: AXUIElement, element: AXUIElement?)? {
        let values = ax.multiAttrs(app, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute] as CFArray, count: 2)
        guard let window = AccessibilityEngine.asAXElement(values[0]) else { return nil }
        return (window, AccessibilityEngine.asAXElement(values[1]))
    }

    /// Require the named point to hit this editor or one of its descendants;
    /// a nearby control or an unrelated field in the same app is insufficient.
    func matchesHit(_ target: TextTargetBinding, at point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite,
              !AccessibilityEngine.isPointInsideActiveConfirmationCard(point) else { return false }
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else { return false }
        for _ in 0..<6 {
            if CFEqual(node, target.element) { return true }
            var owner: pid_t = 0
            var parent: CFTypeRef?
            guard AXUIElementGetPid(node, &owner) == .success, owner == target.pid else { return false }
            AXUIElementSetMessagingTimeout(node, 0.08)
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                  let next = AccessibilityEngine.asAXElement(parent) else { return false }
            node = next
        }
        return false
    }

    /// This first batch deliberately excludes AXValue, AXSelectedText and ranges.
    func fieldInfo(_ element: AXUIElement, in window: AXUIElement)
        -> (role: String, subrole: String, isSearchField: Bool, hasWindow: Bool)? {
        let attributes = [
            "AXRole", "AXSubrole", "AXWindow", "AXEnabled", "AXEditable", "AXProtectedContent",
            "AXTitle", "AXDescription", "AXHelp", "AXPlaceholderValue", "AXIdentifier", "AXDOMIdentifier"
        ]
        let values = ax.multiAttrs(element, attributes as CFArray, count: attributes.count)
        guard let role = values[0] as? String else { return nil }
        let subrole = values[1] as? String ?? ""
        let ownerWindow = AccessibilityEngine.asAXElement(values[2])
        if let ownerWindow, !CFEqual(window, ownerWindow) { return nil }
        guard (values[3] as? Bool) != false, (values[4] as? Bool) != false, (values[5] as? Bool) != true,
              let search = TextFieldPolicy.searchStatus(role: role, subrole: subrole,
                                                         labels: values.dropFirst(6).compactMap { $0 as? String })
        else { return nil }
        return (role, subrole, search, ownerWindow != nil)
    }

    /// Fetch only after checking metadata and ownership. Large documents and
    /// rich editors may expose a caret without providing a safe readable value.
    func readback(_ target: TextTargetBinding, includeValue: Bool = true) -> TextReadback? {
        guard isFrontmost(target) else { return nil }
        let values = ax.multiAttrs(target.element, ["AXSelectedTextRange", "AXNumberOfCharacters"] as CFArray, count: 2)
        var selection: NSRange?
        if let raw = values[0] as AnyObject?, CFGetTypeID(raw) == AXValueGetTypeID(),
           AXValueGetType(raw as! AXValue) == .cfRange {
            var range = CFRange()
            guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
            selection = NSRange(location: range.location, length: range.length)
        }
        let count = values[1] as? Int
        var value: String?
        if includeValue, TextReadback.canReadValue(role: target.role, subrole: target.subrole, count: count),
           isFrontmost(target) {
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(target.element, kAXValueAttribute as CFString, &raw) == .success,
               let string = raw as? NSString, string.length <= TextReadback.limit {
                value = string as String
            }
        }
        return TextReadback(value: value, selection: selection, count: count)
    }
}
