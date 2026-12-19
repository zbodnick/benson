import AppKit

/// One bridge for foreground text actions. Run blocking AX calls off the main
/// actor in the *calling* task, so stop/cancel also reaches the chunk loop.
enum TextStep {
    static func isEdit(_ op: String) -> Bool {
        op == "type_text" || op == "replace_selection" || op == "ax_set_value"
    }

    /// An empty replacement is a recognized but incomplete request, not a clear.
    static func dictationRevision(_ command: String) -> String? {
        let lead = "replace my last dictation with"
        guard command.lowercased().hasPrefix(lead) else { return nil }
        let suffix = command.dropFirst(lead.count)
        guard suffix.isEmpty || suffix.first?.isWhitespace == true else { return nil }
        return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @concurrent static func perform<T: Sendable>(_ operation: @Sendable () -> T) async -> T {
        operation()
    }

    static let unavailable = "I couldn’t confirm the intended text field. Focus it and try again."

    static func edit(
        _ text: String, mode: TextEditMode, pid: pid_t, point: CGPoint? = nil,
        privacy: Bool, excluded: Set<String>, prepared: InputInjector.TextPlan? = nil
    ) -> TextEditResult? {
        let engine = TextInteractionEngine.shared
        let revision = InputInjector.shared.userInputRevision
        let deadline = ContinuousClock.now + .milliseconds(120)
        // Probe immediately after a click. Only a not-yet-focused control
        // warrants waiting; never retry dispatch or follow a physical click.
        repeat {
            guard pid > 0, !Task.isCancelled, InputInjector.shared.userInputRevision == revision,
                  !InputInjector.shared.isSecureInputActive() else { return nil }
            if let target = engine.capture(
                privacyShieldEnabled: privacy, excludedAppNames: excluded,
                expectedPID: pid, expectedPoint: point
            ), InputInjector.shared.userInputRevision == revision {
                return engine.edit(text, in: target, mode: mode, prepared: prepared)
            }
            guard point != nil, ContinuousClock.now < deadline else { return nil }
            usleep(12_000)
        } while true
    }

    /// Cmd+F may be ignored or open a native panel asynchronously. Never type
    /// into the previous document, and never send Return into an unknown field.
    @concurrent static func find(
        _ query: String, pid: pid_t, privacy: Bool, excluded: Set<String>
    ) async -> String {
        let input = InputInjector.shared
        let engine = TextInteractionEngine.shared
        let revision = input.userInputRevision
        guard !Task.isCancelled, !input.isSecureInputActive(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              input.pressHotkey(["cmd", "f"]) else { return unavailable }

        let deadline = ContinuousClock.now.advanced(by: .milliseconds(240))
        repeat {
            guard !Task.isCancelled, revision == input.userInputRevision else { return unavailable }
            if let target = engine.capture(
                privacyShieldEnabled: privacy, excludedAppNames: excluded, expectedPID: pid
            ), target.isSearchField, revision == input.userInputRevision {
                let edit = engine.edit(query, in: target, mode: .insertOrReplaceSelection)
                guard edit.verified else { return edit.detail }
                guard !Task.isCancelled, let receipt = edit.receipt, engine.validate(receipt),
                      input.pressKey("return") else { return "Check the search field before continuing." }
                return ""
            }
            try? await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return unavailable
    }
}
