# Live-endpoint escalation

Read this after a stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, a failed steer, or a visible quota or usage-limit failure even after the worker exits.
For an exited worker or missing endpoint, [check validation and ownership](dead-endpoint.md) before any relaunch, including quota failover.

Escalate in order:

1. Peek the pane and check the task's steering inbox (`state/<id>.inbox/`) for the unhandled `*.msg` named in the stale wake.
   The pending record shows what was requested, and the [steering inbox contract](../../../../bin/fm-task-inbox-lib.sh) explains how its read receipt affects the wake.
   If the pane shows the worker stopped on a quota or usage-limit failure, use [`bin/fm-quota-failover.sh`](../../../../bin/fm-quota-failover.sh)'s `relaunch` interface with this home's `FM_HOME` and the exact task ID instead of the steps below; its header owns candidate selection, exit codes, and the once-only attempt guard.
   Report a switch or blocker to the captain, including a failed relaunch attempt, and never retry it by hand.
   Only exit 3 (no quota failure detected) returns to ordinary recovery - the recorded harness for an exited worker or the steps below for a live worker.
2. If the crewmate is waiting on a question its brief already answers, answer in one line via `FM_HOME=<this-firstmate-home> bin/fm-send.sh` from an active firstmate session unless `FM_HOME` is already set to the active firstmate home.
3. If the crewmate is confused or looping, interrupt with `FM_HOME=<this-firstmate-home> bin/fm-control.sh <task-id> interrupt`, then redirect with one corrective line through `fm-send`.
4. If the crewmate is genuinely wedged after redirection, relaunch it with `FM_HOME=<this-firstmate-home> bin/fm-control.sh <task-id> relaunch --note '<progress so far>'`, which stops the agent, carries the brief plus that note into a replacement in the same local copy, and restores the prior record if the replacement cannot start.
   Pass `--harness`, `--model`, or `--effort` on that same command when the worker should come back on a different runtime.
   A live worker is genuinely wedged if it keeps looping, remains unresponsive, or repeats the same obstacle.
   A high context reading is not wedging; rotate that worker through [context rotation](context-rotation.md) instead.
   The worktree and commits persist, so relaunch is cheap.
5. If a second relaunch fails too, write `failed` to the backlog and tell the captain the plain failure, preserved work, and consequence using `AGENTS.md` section 9; do not mention metadata, harness, window, or worktree unless the path itself is needed for action.
