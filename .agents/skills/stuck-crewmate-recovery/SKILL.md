---
name: stuck-crewmate-recovery
description: >-
  Agent-only playbook for stuck, missing, or context-heavy ordinary Firstmate direct reports.
  Use when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, or after a stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, or a failed steer.
  Also use at every delivered fleet review, before each worker follow-up instruction, on every context rotation wake, and when a worker reaches its context threshold or a rotation handoff stalls.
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

## Boundaries that hold in every case

Check worker context with `bin/fm-context-use.sh <id>` before each follow-up instruction.
Do not sweep another home's endpoints or infer ownership from a matching window label.
Do not use a fresh generic spawn while the recorded worktree is unaccounted for, because allocating another worktree can split one task across two copies.
If the worktree or ownership cannot be reconciled safely, leave all state intact and report the task failed or blocked with the conflicting evidence.
Never restart, stop, or update the shared no-mistakes daemon on a crewmate's claim.
It is one instance serving every lane and home, so a restart kills other lanes' in-flight runs.

## Choose the procedures

Read every reference that matches the situation before acting.
Files under `references/` are resources of this skill, not additional catalogued skills.

- The session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window: [dead-endpoint reconciliation](references/dead-endpoint.md).
- A live crewmate reports the no-mistakes pipeline dead, unreachable, or timed out: [pipeline-dead claim](references/pipeline-dead-claim.md).
- Read [context rotation](references/context-rotation.md) at every delivered fleet review, before each worker follow-up instruction, on every `context rotation for` wake, and when a worker reaches its context threshold or a rotation handoff stalls.
- A stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, or a failed steer: [live-endpoint escalation](references/live-endpoint-escalation.md).
