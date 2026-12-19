# Local gesture execution

`InputInjector` runs one bounded pointer gesture at a time. Existing SafetyGate,
privacy and confirmation checks still precede planned input. During a gesture,
only the foreground PID, input revision, tap/secure-input state, cancellation,
clock and cursor are needed. No screenshots, model calls or pointer traces are
recorded by the loop.

* A gesture has a 750 ms budget, waits in slices of at most 8 ms, and sends
  at most 12 wheel ticks (4,096 pixels per axis). This is cooperative, not a
  real-time guarantee; scheduling and OS calls can take longer.
* Only motion can correct drift: over 1.5 and at most 8 logical points, once
  per slice and twice per gesture. Missing, invalid or stale feedback stops
  dispatch. Freshness bounds a local cursor query to 20 ms; it cannot detect
  all lag inside WindowServer. Untagged input takes priority over correction.
* A down reserves its matching up. On interruption the only remaining event
  is that up, at the current position (last observed or sent point if the
  cursor can't be read). No warp on failure. Releasing can still commit a
  partial drag or click. A completed dispatch proves neither app acceptance
  nor a changed document or scroll offset. Do not replay uncertain actions.
* PID checks can't distinguish windows in the same process. Input can race
  the last check before a post. Cursor-preserving mode still uses the real
  mouse and requires an enabled event tap.

Run `swift test --filter LocalReflexTests` for deterministic replay. On macOS,
also test both drag modes, double-click and chained voice scrolling in a
disposable document. Move the mouse, switch apps or stop mid-gesture; check
for a single release, no snap-back, and no queued continuation.
