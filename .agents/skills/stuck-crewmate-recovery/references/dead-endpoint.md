# Reconcile a dead or missing endpoint

Read this whenever an endpoint is dead or missing, including when metadata has no window.
The boundaries in the skill's `SKILL.md` apply throughout.

This procedure covers ordinary `kind=ship` and `kind=scout` direct reports.

An endpoint result or proposed relaunch alone cannot establish that the task's work or validation run is gone.
Read the targeted current state with `bin/fm-crew-state.sh <id>` before deciding to relaunch.
A no-mistakes run matched to the crew's branch and current code remains authoritative even if the endpoint is dead or missing.
Handle a terminal or parked run through the normal lifecycle and keep supervising an active run instead of creating a duplicate worker.

When no authoritative run accounts for the task, inspect only its recorded backend and worktree inventory.
Use `git -C <project> worktree list` to confirm the recorded native task copy still exists.

Before relaunch, prove that no live agent still owns the recorded task and that the existing worktree remains available.
Preserve the task identity, worktree, uncommitted changes and commits.
Inspect any surviving pane and, if it shows a quota or usage-limit failure, use [step 1's guarded quota failover](live-endpoint-escalation.md) instead of restarting the recorded harness.
Otherwise, resume or relaunch the recorded harness in that worktree with the same brief plus a concise progress note.
A local HERDR endpoint that is not merely idle but destroyed - a pane or workspace removed in Herdr churn - is recovered by that same relaunch, which creates one fresh endpoint in the existing worktree and rebinds the task's record to it; nothing special is needed, and the worktree is untouched ([`docs/agent-control.md`](../../../../docs/agent-control.md) "Reclaiming a task whose endpoint is gone").
That relaunch proves the endpoint is destroyed before it rebinds, so a Herdr server that was merely stopped is adopted back rather than duplicated.
A task record left on a removed backend has no reclaim: `exit` and `relaunch` refuse it, and the operator closes its endpoint by hand.
Do not work around that refusal by respawning - a live agent may still hold that worktree.
That reclaim is the owning home's operation only.
