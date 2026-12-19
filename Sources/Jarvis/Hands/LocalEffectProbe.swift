import AppKit
import ApplicationServices

/// Calls run off main, in the caller's task. AX handles stay within a single
/// verification; no snapshots, titles, field contents, or JS evaluation.
enum LocalEffectProbe {
    private static var frontPID: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    @concurrent static func activation(_ result: ToolExecResult, revision: UInt64) async -> EffectOutcome {
        guard result.ok, case .launch(let pid?) = result.dispatch else { return .uncertain }
        return await EffectOutcome.observe(budget: .milliseconds(500)) {
            guard InputInjector.shared.userInputRevision == revision else { return .invalid }
            return LocalEffect.activated(pid, frontPID: frontPID) ? .matched : .pending
        }
    }

    @concurrent static func navigation(
        _ raw: String, result: ToolExecResult, background: Bool, port: Int?,
        revision: UInt64, privacy: Bool, excluded: Set<String>
    ) async -> EffectOutcome {
        guard result.ok, case .browser(let name, let tabID) = result.dispatch else { return .uncertain }
        guard LocalEffect.destination(raw) != nil,
              !privacy || !PrivacyAppPolicy.isPrivacyBlocked(appName: name, bundleID: "", userExcludedApps: excluded)
        else { return .dispatched }
        if background {
            // /json does not attest foreground focus. Only use it to check the
            // exact tab we addressed, without touching the user's current app.
            guard let tabID, let port else { return .dispatched }
            return await EffectOutcome.observe {
                await withTaskGroup(of: EffectOutcome.Probe.self) { group in
                    group.addTask {
                        let tabs = await SystemToolsEngine.shared.listCDPTabs(port: port)
                        let matched = LocalEffect.matchesTab(raw, id: tabID, tabs: tabs.map { ($0.id, $0.url) })
                        return matched ? .matched : .pending
                    }
                    group.addTask {
                        try? await Task.sleep(for: .milliseconds(120))
                        return .invalid
                    }
                    defer { group.cancelAll() }
                    return await group.next() ?? .invalid
                }
            }
        }
        return await EffectOutcome.observe {
            guard InputInjector.shared.userInputRevision == revision else { return .invalid }
            guard let front = NSWorkspace.shared.frontmostApplication,
                  SystemToolsEngine.canonicalSupportedBrowserName(appName: nil, bundleID: front.bundleIdentifier) == name
            else { return .pending }
            guard allowed(front, privacy: privacy, excluded: excluded),
                  let win = focus(front.processIdentifier) else { return .invalid }
            let document = attribute(win.element, kAXDocumentAttribute)
            let url = (document as? URL)?.absoluteString ?? document as? String
            guard url != nil, frontPID == front.processIdentifier, focus(front.processIdentifier) == win,
                  InputInjector.shared.userInputRevision == revision else { return .invalid }
            return LocalEffect.matchesDestination(raw, observed: url) ? .matched : .pending
        }
    }

    /// nil means rejected before dispatch. False acknowledgements can include
    /// partial AX writes, so conservatively treat them as uncertain.
    @concurrent static func window(
        _ effect: LocalEffect, pid: pid_t, privacy: Bool, excluded: Set<String>, target: CGRect? = nil,
        dispatch: @Sendable () -> Bool?
    ) async -> EffectOutcome? {
        let revision = InputInjector.shared.userInputRevision
        guard !Task.isCancelled, !InputInjector.shared.isSecureInputActive(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == pid, allowed(app, privacy: privacy, excluded: excluded) else { return nil }
        let before = effect.kind == .menu ? nil : baseline(pid, effect.kind)
        guard !Task.isCancelled, !InputInjector.shared.isSecureInputActive(),
              frontPID == pid, InputInjector.shared.userInputRevision == revision,
              let accepted = dispatch() else { return nil }
        guard accepted else { return .uncertain }
        guard let before else { return .dispatched }
        return await EffectOutcome.observe {
            guard InputInjector.shared.userInputRevision == revision else { return .invalid }
            if effect.kind == .minimize {
                // Focus may legitimately move to another application.
                let minimized = attribute(before.focused.element, kAXMinimizedAttribute) as? Bool
                guard InputInjector.shared.userInputRevision == revision else { return .invalid }
                return minimized == true ? .matched : .pending
            }
            guard frontPID == pid else { return .invalid }
            guard let win = focus(pid) else { return .pending }
            var after = WindowEvidence(pid: pid, focused: win)
            if effect.kind == .layout { after.frame = frame(win.element) }
            if effect.kind == .newWindow || effect.kind == .dialog {
                let role = attribute(win.element, kAXRoleAttribute) as? String
                let subrole = attribute(win.element, kAXSubroleAttribute) as? String
                if role == "AXSheet" || subrole == "AXDialog" || subrole == "AXSystemDialog" {
                    after.dialog = true
                } else if role == "AXWindow", subrole == "AXStandardWindow" {
                    after.dialog = false
                }
            }
            guard frontPID == pid, InputInjector.shared.userInputRevision == revision else { return .invalid }
            return before.confirms(effect.kind, after: after, target: target) ? .matched : .pending
        }
    }

    private static func allowed(_ app: NSRunningApplication, privacy: Bool, excluded: Set<String>) -> Bool {
        let bundle = app.bundleIdentifier ?? ""
        return !PrivacyAppPolicy.isSystemSecurityOrSelf(bundleID: bundle)
            && (!privacy || !PrivacyAppPolicy.isPrivacyBlocked(
                appName: app.localizedName ?? "", bundleID: bundle, userExcludedApps: excluded
            ))
    }

    private struct Window: Equatable {
        let element: AXUIElement
        static func == (lhs: Window, rhs: Window) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    private static func baseline(_ pid: pid_t, _ kind: LocalEffect.Kind) -> WindowEvidence<Window>? {
        guard let focused = focus(pid) else { return nil }
        var before = WindowEvidence(pid: pid, focused: focused)
        switch kind {
        case .cycle, .newWindow, .dialog:
            guard let all = attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement],
                  all.count <= 128 else { return nil }
            before.windows = all.map { Window(element: $0) }
            guard before.windows?.contains(focused) == true else { return nil }
        case .minimize:
            guard attribute(focused.element, kAXMinimizedAttribute) as? Bool == false else { return nil }
        default: break
        }
        return before
    }

    private static func focus(_ pid: pid_t) -> Window? {
        guard let value = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return Window(element: value as! AXUIElement)
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        guard !Task.isCancelled, AXUIElementSetMessagingTimeout(element, 0.04) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func frame(_ win: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let pos = attribute(win, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dims = attribute(win, kAXSizeAttribute), CFGetTypeID(dims) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &point),
              AXValueGetValue(dims as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
