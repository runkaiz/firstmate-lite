---
name: stuck-crewmate-recovery
description: >-
  Agent-only playbook for stuck, missing, or context-heavy ordinary Firstmate direct reports.
  Use when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, or after a stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, or a failed steer.
  Also use when the fleet review or a context-rotation wake shows a worker at its context threshold or a stalled rotation handoff, or before sending a worker a follow-up instruction.
  Also use on the inverse case: a live crewmate reporting the no-mistakes pipeline dead, unreachable, or timed out.
  Reconciles recorded work before escalating from targeted inspection through safe relaunch or failure.
user-invocable: false
metadata:
  internal: true
---

# stuck-crewmate-recovery

Use this playbook when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, or when a direct report is stale, looping, repeatedly confused, asking a question its brief already answers, unresponsive, or when a steer failed to land.
A stale or dead-endpoint report for a worker whose pull request or local-only branch has already landed is not a recovery case: the work is finished, so close the task through ordinary teardown (`AGENTS.md` section 7) instead of this playbook, never with `--force`.

Interrupt, stop, and relaunch a worker through `bin/fm-control.sh <task-id> interrupt|exit|relaunch`, which resolves the recorded runtime itself, verifies each action, and never tears down or discards anything ([`docs/agent-control.md`](../../../docs/agent-control.md)).
That plane covers this home's local workers.
Load `harness-adapters` before a resume command or a harness-specific skill invocation, and whenever the adapter's own quirks matter.
The target window's harness is recorded as `harness=` in `state/<id>.meta`.

## Session-start reconciliation for a dead ordinary direct report

This procedure covers ordinary `kind=ship` and `kind=scout` direct reports.

Treat the digest's endpoint result as a presence signal, not proof that the task's work or validation run is gone.
Read the targeted current state with `bin/fm-crew-state.sh <id>` before deciding to relaunch.
A no-mistakes run matched to the crew's branch and current code remains authoritative when the endpoint is dead: handle a terminal or parked run through the normal lifecycle, and keep supervising an active run instead of creating a duplicate worker.

When no authoritative run accounts for the task, inspect only its recorded backend and worktree inventory.
Use `git -C <project> worktree list` to confirm the recorded native task copy still exists.
Do not sweep another home's endpoints or infer ownership from a matching window label.

Before relaunch, prove that no live agent still owns the recorded task and that the existing worktree remains available.
Preserve its uncommitted changes and commits, keep the same task identity, and resume or relaunch the recorded harness in that existing worktree with the same brief plus a concise progress note.
A local HERDR endpoint that is not merely idle but destroyed - a pane or workspace removed in Herdr churn - is recovered by that same relaunch, which creates one fresh endpoint in the existing worktree and rebinds the task's record to it; nothing special is needed, and the worktree is untouched ([`docs/agent-control.md`](../../../docs/agent-control.md) "Reclaiming a task whose endpoint is gone").
That relaunch proves the endpoint is destroyed before it rebinds, so a Herdr server that was merely stopped is adopted back rather than duplicated.
A task record left on a removed backend has no reclaim: `exit` and `relaunch` refuse it, and the operator closes its endpoint by hand.
Do not work around that refusal by respawning - a live agent may still hold that worktree.
That reclaim is the owning home's operation only.
Do not use a fresh generic spawn while the recorded worktree is unaccounted for, because allocating another worktree can split one task across two copies.
If the worktree or ownership cannot be reconciled safely, leave all state intact and report the task failed or blocked with the conflicting evidence.

## A live crewmate claiming the pipeline is dead

This is the inverse of the dead-endpoint case above: the worker is alive and the pipeline it declares dead usually is too.
A drive call blocks until the next gate or outcome, far longer than a harness lets one command run, and the daemon accepts a response immediately and runs the round in the background.
So a crewmate's timed-out, killed, or errored drive call leaves it waiting on a read it never got, and the "the daemon is gone" conclusion it draws from that is a guess, not evidence.

Read the two authoritative sources yourself before believing the claim:

1. `no-mistakes daemon status` for the socket.
2. `no-mistakes axi status --run <id>` for the run, or `bin/fm-crew-state.sh <id>`, which already folds this contradiction in and reports a non-socket daemon-or-timeout `blocked:` line over a running or fixing run with fresh activity as superseded because the run is alive.

A refused connection or missing socket from `daemon status` is positive daemon-down evidence and must be escalated even if the persisted run record still says running or fixing; that record can be stale after the daemon exits.
For a delegated CI wait, follow [`validation-supervision`](../validation-supervision/SKILL.md) before steering a worker to reattach.
Otherwise, if the run is still running or fixing with recent activity, the claim is wrong: steer the crewmate to reattach with `no-mistakes axi run` from its own worktree, which is safe and idempotent while the run still matches its `HEAD`, and tell it a timeout is not daemon death.
Nothing reaches the captain in that case.

Never restart, stop, or update the shared daemon on a crewmate's claim.
It is one instance serving every lane and home, so a restart kills other lanes' in-flight runs.
Only positive socket refusal or absence is a daemon-down finding; escalate that finding, or a failed run record that names a daemon error, to the captain.

## Context rotation

A worker whose context window is filling is healthy.
When automatic rotation is off, do not start an automatic handoff from a context reading.
Let native harnesses compact their own context in that case.
For local workers such as OMP and Pi, use the manual handoff below when needed even if automatic rotation is off.
See [worker context readings](../../../docs/configuration.md#worker-context-readings) for when automatic rotation starts and the [`bin/fm-context-rotate.sh` header](../../../bin/fm-context-rotate.sh) for the handoff record and its states.
`bin/fm-fleet-view.sh` marks workers at the threshold with `ROTATE`; leave a sent, deferred, or ready `state/<id>.rotation-handoff` record to the watcher unless it escalates.
Check worker context at each delivered fleet review and use `bin/fm-context-use.sh <id>` before each follow-up instruction.
When a worker reads `unknown`, judge from how long it has run and how many rounds it has taken.

Act on every `context rotation for` wake even if automatic rotation has since been disabled.
Fix the named cause first, then complete the handoff by hand.
Also use this procedure when a worker reaches its enabled threshold with no handoff record.

1. Check the task's steering inbox, its `handled/` directory, and its handoff record before sending, and reuse any rotation handoff still in progress.
   For an escalated handoff with a recorded message, inspect that exact `NNN.msg` and its receipts before sending another steer.
   For a new manual handoff, send a rotation steer with a distinct notes path and use that path to identify the exact `NNN.msg`.
   Tell the worker to create its read receipt on opening the instruction, finish only its current step, commit, and write resume notes at that path in its report or task data directory, as the self-contained checkpoint the [`bin/fm-context-rotate.sh`](../../../bin/fm-context-rotate.sh) steer describes.
   Have it move the original message into `handled/`, then append `working [at=<epoch>]: context rotation ready` and end its turn.
   Send it no new work.
2. When it reports readiness, confirm the notes, `handled/NNN.msg.read`, and `handled/NNN.msg` exist and that `NNN.msg` is absent from the inbox root.
   Use `bin/fm-control.sh <task-id> relaunch --note '<where the resume notes are and the next step>'` when the existing relaunch opens a fresh conversation.
   If recovery would resume the bound conversation, as it can for Pi on Herdr, keep the worker at the handoff and report that it needs a fresh session.
   If the task records a raw command name such as `claude-latest`, explicitly choose its verified adapter with `--harness claude` or the corresponding adapter for that command.

When rotating a worker, never push it past roughly 70 percent.
From there the current step is whatever it can commit now, and anything still unfinished goes into the notes.
A worker driving an active validation run reaches its boundary at that run's next gate or outcome, and its replacement reattaches to the same run.

## Live-endpoint escalation

Escalate in order:

1. Peek the pane and check the task's steering inbox (`state/<id>.inbox/`) for the unhandled `*.msg` named in the stale wake.
   The pending record shows what was requested, and the [steering inbox contract](../../../bin/fm-task-inbox-lib.sh) explains how its read receipt affects the wake.
   If the pane shows the worker stopped on a quota or usage-limit failure, use [`bin/fm-quota-failover.sh`](../../../bin/fm-quota-failover.sh)'s `relaunch` interface with this home's `FM_HOME` and the exact task ID instead of the steps below; its header owns candidate selection, exit codes, and the once-only attempt guard.
   Report a switch or blocker to the captain, including a failed relaunch attempt, and never retry it by hand.
   Exit 3 means it saw no genuine quota failure, so continue with the steps below.
2. If the crewmate is waiting on a question its brief already answers, answer in one line via `FM_HOME=<this-firstmate-home> bin/fm-send.sh` from an active firstmate session unless `FM_HOME` is already set to the active firstmate home.
3. If the crewmate is confused or looping, interrupt with `FM_HOME=<this-firstmate-home> bin/fm-control.sh <task-id> interrupt`, then redirect with one corrective line through `fm-send`.
4. If the crewmate is genuinely wedged after redirection, relaunch it with `FM_HOME=<this-firstmate-home> bin/fm-control.sh <task-id> relaunch --note '<progress so far>'`, which stops the agent, carries the brief plus that note into a replacement in the same local copy, and restores the prior record if the replacement cannot start.
   Pass `--harness`, `--model`, or `--effort` on that same command when the worker should come back on a different runtime.
   Genuine wedging means looping, unresponsive, repeating the same obstacle, or truly dead.
   A high context reading is not wedging; rotate that worker through [Context rotation](#context-rotation) instead.
   The worktree and commits persist, so relaunch is cheap.
5. If a second relaunch fails too, write `failed` to the backlog and tell the captain the plain failure, preserved work, and consequence using `AGENTS.md` section 9; do not mention metadata, harness, window, or worktree unless the path itself is needed for action.
