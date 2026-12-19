import AppKit
import ApplicationServices
import Foundation

// No callback refcon or task pointer: even a late delivery can only cause a
// conservative miss. These two counters are the only process-wide state.
private let desktopChanges = DesktopChanges()

/// Register off the UI thread. Once handed back, only the main actor attaches
/// or removes the source; releasing the AXObserver unregisters notifications.
private final class DesktopAXSource: @unchecked Sendable {
    let observer: AXObserver

    init?(pid: pid_t) {
        guard !Task.isCancelled, AXIsProcessTrusted(), !InputInjector.shared.isSecureInputActive(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, _ in
            desktopChanges.accessibilityChanged()
        }, &created) == .success, let created else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        for name in [kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
                     kAXWindowCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                     kAXUIElementDestroyedNotification, kAXTitleChangedNotification,
                     kAXValueChangedNotification, kAXSelectedTextChangedNotification, kAXLayoutChangedNotification] {
            guard !Task.isCancelled,
                  AXObserverAddNotification(created, app, name as CFString, nil) == .success else { return nil }
        }
        observer = created
    }
}

/// Command-scoped observation. An app switch invalidates immediately. Bind to
/// the new app only on the next permitted capture, never from a notification.
@MainActor
final class DesktopAwareness {
    private var tokens: [NSObjectProtocol] = []
    private var registration: (pid: pid_t, workspace: UInt64, source: DesktopAXSource?)?

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.didWakeNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in
                desktopChanges.workspaceChanged()
            })
        }
    }

    private func detach() {
        if let source = registration?.source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(source.observer), .commonModes)
        }
        registration = nil
    }

    func stop() {
        detach()
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    /// Called with a policy-checked prediction context. Never prompt, start a
    /// screen stream, or retry unsupported notifications on every turn.
    func begin(taskID: UUID, context: PredictionContext) async -> DesktopEvidence? {
        guard !Task.isCancelled, frame(for: context) != nil else { return nil }
        let workspace = desktopChanges.current.workspace
        let pid = context.pid
        if registration?.pid != pid || registration?.workspace != workspace {
            detach()
            let source = await DesktopRegistration.arm(until: .now + .milliseconds(4)) {
                DesktopAXSource(pid: pid)
            }
            guard !Task.isCancelled, workspace == desktopChanges.current.workspace else { return nil }
            registration = (pid, workspace, source)
            if let source {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(source.observer), .commonModes)
            }
        }
        return sample(taskID: taskID, context: context)
    }

    private func frame(for context: PredictionContext) -> DesktopFrameEvidence? {
        guard context.screens.count == 1, let display = context.screens.first else { return nil }
        return ScreenVisionEngine.shared.desktopFrameEvidence(
            privacy: context.privacyEnabled, excluded: context.excludedApps, display: display
        )
    }

    func sample(taskID: UUID, context: PredictionContext) -> DesktopEvidence? {
        let changes = desktopChanges.current
        let input = InputInjector.shared
        guard !Task.isCancelled, !input.isSecureInputActive(), !input.isCurrentlyActing,
              registration?.source != nil, registration?.pid == context.pid,
              registration?.workspace == changes.workspace,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid,
              let frame = frame(for: context) else { return nil }
        return DesktopEvidence(
            taskID: taskID, instant: .now, changes: changes, input: input.userInputRevision, frame: frame
        )
    }
}
