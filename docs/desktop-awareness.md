# Incremental desktop observation

The provider loop can skip one full AX walk after an unchanged, read-only
turn. The candidate is the command's last **fresh** AX-only snapshot, not
a global desktop cache. A hit, a miss, or ending the command consumes it.
Warm reads and promoted drafts cannot seed this path. Deep escalation now
uses the same checks instead of automatically carrying a desktop, screenshot
and CDP summary into a later turn.

## Evidence and invalidation

- During the command, workspace activation, deactivation, termination, Space,
  session and sleep transitions advance a revision. On eligible captures,
  an `AXObserver` watches the permitted foreground PID for window, focus,
  destruction, title, value, selection and layout notifications. Callbacks
  advance counters only. A workspace change requires re-registration on a
  later permitted capture. The command removes its observers on exit.
- Registration runs off-main with a **4 ms** deadline for the entire set.
  The caller does not join a late worker or attach partial registrations.
  An outstanding AX IPC may finish later; scheduling is not real-time.
  Failure disables reuse for that PID/workspace registration. No polling,
  permission prompts, new capture streams, notification history or content
  logging are needed.
- The original walk, including its completion, must fit within **1,200 ms**
  of its start. Reuse must also finish inside that same deadline. The existing
  screen ring must match the display and privacy filter, be healthy and at
  most 600 ms old, and supply a new idle event **after** the walk. Any new
  complete frame or ring invalidation breaks continuity, even at equal dHash.
- Before and after a live AX identity probe, recheck command ownership,
  input revision, cursor, policy, foreground app, AX generation, notification
  revisions and ring evidence. The probe checks system focus ownership, the
  actual window and control, geometry, title and sensitive-field metadata.
  Cancellation, steering, pending confirmation, Secure Input, lost evidence
  or changed focus cannot yield a hit.
- Both streamed and final operations must be empty or limited to `wait_ms`,
  `web_search` and `fetch_url`. Failures, annotations, new screenshot/zoom
  requests and recovery use normal perception. A hit supplies context only:
  action authorization, target resolution, confirmations and edit verification
  still run independently.

## Limits and validation

This optimization is for a single display, CDP off, a non-visual-first app
and a usable tree of 4–64 nodes without secure rectangles. Animations,
blinking carets, missing permissions, slow models and incomplete notification
support can make misses common. Notifications and compositor samples are
not an atomic OS snapshot: apps may omit events, especially for offscreen
content. No new live check establishes that a later action is safe.

`DesktopEvidenceTests` simulates races without a macOS session. Its portable
SwiftPM test target needs `DesktopEvidence.swift`, `CaptureRevision.swift`
and `PredictivePreparation.swift` in `JarvisCore`. On macOS run `swift build`
and `swift test`, then compare full walks and focus probes for a stationary
native window with a short wait versus a window switch and return, manual
input, changed selection, screen animation, Stop and disabled screen capture.
Check both a streamed mutation and a deferred one. Record counts and latency
only; verify a slow observer does not stall the first walk and a stopped
command cannot deliver observations to its replacement.
