# Context rotation

Read this when the fleet review or a context-rotation wake shows a worker at its context threshold or a stalled rotation handoff, and before sending a worker a follow-up instruction.

A worker whose context window is filling is healthy.
When automatic rotation is off, do not start an automatic handoff from a context reading.
Let native harnesses compact their own context in that case.
For local workers such as OMP and Pi, use the manual handoff below when needed even if automatic rotation is off.
See [worker context readings](../../../../docs/configuration.md#worker-context-readings) for when automatic rotation starts and the [`bin/fm-context-rotate.sh` header](../../../../bin/fm-context-rotate.sh) for the handoff record and its states.
`bin/fm-fleet-view.sh` marks workers at the threshold with `ROTATE`; leave a sent, deferred, or ready `state/<id>.rotation-handoff` record to the watcher unless it escalates.
Check worker context at each delivered fleet review and use `bin/fm-context-use.sh <id>` before each follow-up instruction.
When a worker reads `unknown`, judge from how long it has run and how many rounds it has taken.

Act on every `context rotation for` wake even if automatic rotation has since been disabled.
Fix the named cause first, then complete the handoff by hand.
Also use this procedure when a worker reaches its enabled threshold with no handoff record.

1. Check the task's steering inbox, its `handled/` directory, and its handoff record before sending, and reuse any rotation handoff still in progress.
   For an escalated handoff with a recorded message, inspect that exact `NNN.msg` and its receipts before sending another steer.
   For a new manual handoff, send a rotation steer with a distinct notes path and use that path to identify the exact `NNN.msg`.
   Tell the worker to create its read receipt on opening the instruction, finish only its current step, commit, and write resume notes at that path in its report or task data directory, as the self-contained checkpoint the [`bin/fm-context-rotate.sh`](../../../../bin/fm-context-rotate.sh) steer describes.
   Have it move the original message into `handled/`, then append `working [at=<epoch>]: context rotation ready` and end its turn.
   Send it no new work.
2. When it reports readiness, confirm the notes, `handled/NNN.msg.read`, and `handled/NNN.msg` exist and that `NNN.msg` is absent from the inbox root.
   Use `bin/fm-control.sh <task-id> relaunch --note '<where the resume notes are and the next step>'` when the existing relaunch opens a fresh conversation.
   If recovery would resume the bound conversation, as it can for Pi on Herdr, keep the worker at the handoff and report that it needs a fresh session.
   If the task records a raw command name such as `claude-latest`, explicitly choose its verified adapter with `--harness claude` or the corresponding adapter for that command.

When rotating a worker, never push it past roughly 70 percent.
From there the current step is whatever it can commit now, and anything still unfinished goes into the notes.
A worker driving an active validation run reaches its boundary at that run's next gate or outcome, and its replacement reattaches to the same run.
