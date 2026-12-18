# Text interactions: evidence and timing

The unit of reuse is a particular edit, not a belief that an app is still open.
An AX node number belongs to one capture. A text binding also checks the live
frontmost process, window, focused control and physical input revision. A
verified receipt describes the observed edit, not message delivery.

* A click followed by typing can probe for matching focus immediately. A slow
  focus change can be probed again; the write itself is not retried.
* Streamed actions, the post-stream batch and subsequent turns of the same
  command share pending effects. A wait doesn't consume an edit receipt.
  A failed prerequisite drops the dependent suffix. An ambiguous write stops
  the command so a later turn cannot silently repeat it.
* Return is a separate action. After a verified edit, the runner routes an
  ambiguous Return through the configured confirmation policy and rechecks
  the field. It suppresses another Return until a new edit or command. This
  does not guarantee exactly-once delivery by the destination application.
* “Replace my last dictation with …” requires a recent, unchanged, whole-field
  dictation. Do not infer ownership of other text in the same field.

## macOS validation

Run `swift build` and `swift test`. With Accessibility enabled, use a disposable
document, a local test form and a draft composer with no real recipient.

| Exercise | Required result |
| --- | --- |
| Click then type, with immediate and delayed focus | Correct field or stop; no extra keystrokes |
| Switch windows, edit manually or press Stop during a long insertion | No continuation into another target; no automatic replay |
| Try a secure control, unreadable field or unsupported selection | No guessing that missing text is empty |
| Change the draft while a confirmation is up | No dependent Return into the changed draft |
| Stream an edit and defer the next action to the batch | The batch still checks the receipt |
| Revise an intact dictation, then one mixed with existing text | Only the intact, owned field qualifies |

Compare identical command sets on the baseline and candidate on the same Mac.
Separate cold and warm runs and record median and p95 speech-end to first
effect and to verified edit, full captures per command, confirmation time,
unverified edits, duplicate dispatches and wrong targets. Use counts and
durations, never field contents. Report failures alongside latency, not just
timings for successful attempts.
