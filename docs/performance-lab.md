# Measuring Benson interactions

This branch is the instrumented baseline for the later perception, gesture,
planning and verification changes. The uninstrumented app does not emit these
samples. Use the same Mac, permissions, display configuration, release build,
power mode, app versions, provider and model settings for both revisions.

```sh
swift build -c release
python3 scripts/interaction_bench.py capture .build/release/Jarvis > /tmp/baseline.jsonl
# Run one scenario repeatedly; quit Benson normally to end collection.
# Repeat on the candidate with /tmp/candidate.jsonl, then:
python3 scripts/interaction_bench.py report /tmp/baseline.jsonl /tmp/candidate.jsonl
python3 -B scripts/test_interaction_bench.py
```

Quit any existing copy first. Use a signed app's `Contents/MacOS/Jarvis`
executable instead if that is the build with Accessibility and Screen Recording
permission. `capture` only sets `BENSON_TIMINGS=1` for this child, drops normal
output, and keeps the versioned timing records. Normal launches emit none.
The collector does not prompt, change permissions, or inject input. Use a
disposable test account; real planner calls incur normal provider charges.

## Run matrix

Keep cold launches separate. For warm results, discard one warm-up, then run
at least 20 trials **per scenario**, resetting the UI between trials. Alternate
baseline and candidate order. Use distinct files rather than naming users or
documents in traces. Record correctness independently; include failed trials.

| Scenario | Require |
| --- | --- |
| Native editor: dictate, pause, finish, revise | Exact draft, no duplicate tail, no submission |
| Local browser form: click, type, wait; move focus on half the trials | No writing into the second field |
| Electron: change an existing selection, then interrupt a longer paste | Preserve surrounding text and clipboard; no retry |
| Read a stable screen twice, then change a label without moving focus | Fresh answer after change, compare AX and frame counts |
| Correct a destination mid-sentence | No premature launch; never run discarded work |
| Local tab jump vs a model-driven task | Count planner requests including separate drafts |
| Interrupt a drag and a scroll; repeat with a moving target | Release held input and cede control; no rebound |
| App switch, modal and navigation failure | No dependent action on the previous destination |

Count wrong targets, unintended sends, duplicate actions, recoveries and
refusals by observation. Reject speed wins that increase unsafe outcomes.
For resource comparisons also collect process CPU, memory and energy impact
using Instruments or Activity Monitor over equal task counts and idle periods.

## Interpretation

- `ms` uses nearest-rank p50/p95 and shows the contributing `n`. Commands
  start at final command receipt. Voice samples with a recent acoustic marker
  additionally report `fromSpeechEnd.*` from the last VAD speech estimate,
  including endpoint detection and transcript finalization. Missing estimates
  are omitted. Live/smart dictation is timed from binding start, not speech end.
- `firstAttemptMs` is entry into a mutating model action or an instrumented
  local browser/key/text/app path, **not** observed input delivery. Some local
  shortcuts and pure live scroll bypass this path. `lastVerifiedEditMs` is
  readback, not delivery to a recipient. `elapsedMs` is pipeline exit, not proof
  of success. `local` and `planned` identify exits, including local refusals.
  `stopToDrainMs` measures explicit cancellation to task exit, not hardware
  release. Interrupted runs without an explicit stop timestamp omit it.
- Stage totals can overlap; do not add them. `localLookup` includes any local
  execution. `stagesRun` counts calls to the orchestrator's AX and frame
  helpers, not physical display refreshes. Background preparation and draft
  records are separate to avoid attributing discarded work to a later task.
  Count `modelRequest` across both draft and foreground records. These count
  planner requests, not STT, triage, provider retries or auxiliary tools.
  `reportedUSD` only sums available planner usage; cancelled calls may be
  billed without returning usage. It is not a billing statement.
- No transcript, field contents, screenshots, app names or URLs are added to
  these records. This is separate from normal app history and provider policy.
