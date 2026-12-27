# No-mistakes drive recovery
Only a drive call's return reports the green PR: `no-mistakes axi status` never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.

When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - and before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status` once each.
If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append `blocked [at=<epoch>]: {the daemon error}` and stop, even when the run record still says running or fixing.
A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.
Otherwise apply the CI-only handoff below when it qualifies; if it does not, reattach at once by re-running `no-mistakes axi run` without flags, and never resend the same `respond`, which could answer the next gate unread.
Reattached, once checks are green it returns `checks-passed` immediately; if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.

CI-only handoff (always enabled): it qualifies when that status shows only CI still running and every preceding step completed (a skipped rebase is allowed).
Then do not reattach; delegate the next drive return using `FM_HOME={run-worktree}/fm-lab.Bgee87 FM_STATE_OVERRIDE={run-worktree}/fm-lab.Bgee87/state {run-worktree}/bin/fm-procevent-ci.sh arm fresh`.
On confirmed listener success, append one `paused [at=<epoch>]: CI wait delegated for <the PR URL arming printed>; waiting for the bound no-mistakes gate or outcome` status and END YOUR TURN.
Run no other drive, forge watch, inbox poll, timer or background monitor while that registration owns the wait.
If arming refuses before registration or confirms retirement, keep driving and report the refusal. On any other failure, including a timeout or an existing or uncertain registration, stop driving and report the ownership issue to firstmate. Never claim an unconfirmed handoff.
When firstmate returns the captured result, read it and resume the original run through its AXI commands; the capture never proves pipeline success.
