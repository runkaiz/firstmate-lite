---
name: validation-supervision
description: Load when a ship starts or already has an active no-mistakes validation run, including a mid-run requirement change or finding, and before deciding or answering any ask-user finding.
user-invocable: false
metadata:
  internal: true
---

# Validation supervision

For a no-mistakes ship, follow the generated handoff owned by `bin/fm-dod-lib.sh`; when it calls for firstmate invocation after the implementation commit, use the same worker and the harness invocation owned by `harness-adapters`.
A worker's first `done:` on a no-mistakes ship outside proactive mode is that designed handoff, not a skipped pipeline; never report it as one.
The task worker that starts a no-mistakes run owns pipeline decisions through the next gate or outcome; `bin/fm-procevent-ci.sh` owns the supported CI-only drive-wait delegation and its exact commands.
Firstmate never invokes `no-mistakes axi respond` for a crew-owned run.
`bin/fm-dod-lib.sh` owns the worker-side `--intent` contract.
Once validation starts, prefer routing new requirements to follow-up work rather than expanding the current task, unless a new requirement completely invalidates the work being validated; however, the smallest downstream changes needed to keep already accepted product or engineering behavior correct, add behavioral tests where an executable contract exists, or keep documentation accurate remain within the current task even when they touch files not named at intake, and corrections required to satisfy already accepted intent are not new requirements.

Only a current, explicit captain instruction that completely invalidates the work being validated keeps the task with the same worker instead of routing it to follow-up work or handing it to a replacement.
That worker follows the [supersession sequence](references/supersession.md) before changing any code.
Apart from that sequence's single supported abort, do not hand-edit, commit, restart, or start a second validation run while the obsolete run still owns the branch.

An ask-user finding returns as `needs-decision`; firstmate loads `ask-user-authority` and either decides or escalates per that skill.
Send the same worker one exact decision naming the decision key, step, action, affected finding IDs, instructions where needed, and exact response command, passing `--resolve-key` so the worker's open decision record closes at answer time.
Require the matching `resolved` event, forbid `--yes`, and require the worker to process every synchronous return until completion or a genuinely new escalation.
Resume fleet supervision immediately after the decision lands.

Judge validation by the resolved state line from [`bin/fm-crew-state.sh`](../../../bin/fm-crew-state.sh), whose header owns outcome mappings and CI-monitor/daemon exceptions, never by shell liveness, the last status event, or a raw run record.
Workers parked at approval or fix-review must follow the active gate help, with findings for another repair round selected under [`ask-user-authority`](../ask-user-authority/SKILL.md#decide).
Steer a worker back to the gate response flow if it hand-edits, commits, or restarts during an active validation run.
Do the same for any abort outside supersession or captain-authorized recovery of a PR that predates its CI workflow.
The worker reports the PR when CI first becomes green rather than waiting for merge monitoring to finish.

On a `procevent ci` result, read the exact capture and its adapter classification before acknowledging it.
It is a drive response or monitoring error for the original worker, never independent authority to declare a run passed.
If that worker already reported CI-ready done, run `bin/fm-procevent.sh handled <source-id> <sequence>` and retire the captured wait without waking the completed worker.
Otherwise send the original worker the captured result path once, telling it to read the response and reattach or handle its gate through no-mistakes, then run that same `handled` command after the durable steer succeeds.
The drain's `--ack-through` does not mark captured process-event results handled, so without `handled` the result keeps re-announcing.
A replay must reconcile the task's steering inbox before sending the same captured source/sequence again.
Do not answer a gate, run a parallel CI or merge poll, or turn unchanged registered CI waits into routine status-review turns.

A `no-mistakes CI wait has zero registered checks` wake means the run has been waiting on a PR with nothing reporting, and the wait stays registered in case checks appear.
Tell the captain now with the PR's URL, because zero checks are not green and no merge posture lands this PR on its own.
Both ways out, and the recovery of a PR that predates its CI workflow, are owned by [zero registered checks](references/zero-checks.md); take either only on the captain's word.
Firstmate never closes or reopens a PR to re-trigger CI while a run monitors it; use that recovery procedure.
