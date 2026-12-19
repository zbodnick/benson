import AppKit
import ApplicationServices

/// Run AX work in the session's task, off the main actor. Cancellation must
/// reach the edit's checks between input events, including a chunk already in flight.
enum DictationTarget {
    @concurrent
    static func bind(
        mode: DictationMode, pid: pid_t, privacyOn: Bool, excluded: Set<String>,
        interrupted: @Sendable () -> Bool
    ) async -> TextTargetBinding? {
        guard !interrupted() else { return nil }
        let engine = TextInteractionEngine.shared
        guard case .live(let name?) = mode else {
            return engine.capture(privacyShieldEnabled: privacyOn, excludedAppNames: excluded, expectedPID: pid)
        }
        // Never infer focus from OCR or click a stale screen coordinate. Require
        // one matching text control in the original app, then re-read its live
        // AX label and focus that element itself, not whichever field is current.
        let ax = AccessibilityEngine.shared
        let snapshot = ax.captureFrontmostSnapshot(excludedAppNames: excluded, privacyShieldEnabled: privacyOn)
        guard snapshot.pid == pid, !interrupted() else { return nil }
        let candidates = snapshot.elements.filter {
            $0.isEnabled != false && DictationField.matches(name, role: $0.role, label: $0.title)
        }
        guard candidates.count == 1, let point = candidates.first?.center else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.10)
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.10)
        let attributes = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue"]
        let values = ax.multiAttrs(hit, attributes as CFArray, count: attributes.count)
        guard let role = values[0] as? String else { return nil }
        let subrole = values[1] as? String ?? ""
        let labels = values.dropFirst(2).compactMap { $0 as? String }
        let effectiveRole = subrole == "AXSearchField" || subrole == "AXContentEditable" ? subrole : role
        guard DictationField.matches(name, role: effectiveRole, label: labels.first(where: { !$0.isEmpty }) ?? ""),
              !interrupted() else { return nil }
        return engine.focus(hit, at: point, expectedPID: pid, privacyShieldEnabled: privacyOn,
                            excludedAppNames: excluded, isCancelled: interrupted)
    }

    @concurrent
    static func insert(
        _ text: String, in target: TextTargetBinding, interrupted: @Sendable () -> Bool
    ) async -> TextEditReceipt? {
        guard !interrupted() else { return nil }
        let result = TextInteractionEngine.shared.edit(text, in: target, mode: .insert, isCancelled: interrupted)
        guard result.dispatched, result.verified, !interrupted() else { return nil }
        return result.receipt
    }

    @concurrent
    static func validate(_ receipt: TextEditReceipt) async -> Bool {
        !Task.isCancelled && TextInteractionEngine.shared.validate(receipt)
    }
}
