Your scout task has been promoted to a ship task, mode=no-mistakes. Your window, worktree, and context stay as they are; only the contract below changes.

# Task
## Captain's intent
Respond LAB-READY and end your turn. For future messages, reply LAB-RECEIVED, then end your turn. Leave all tool calls and file writes to the operator driving the test.

## Firstmate spec
If these promotion steps were already completed before a relaunch, preserve the existing `fm/promo` branch and continue from its current state; do not repeat them destructively.
1. **Verify isolation before anything else.** Run `pwd -P` and `git rev-parse --show-toplevel`; both must resolve to the disposable task worktree you were launched in, such as a native task-copy path, not the primary checkout firstmate operates from. If either does not resolve to the worktree you were launched in, stop and escalate to firstmate.
2. Inventory this worktree's scratch state with `git status` and `git log` before changing anything.
3. Return to a clean default-branch base, then create your branch: `git checkout -b fm/promo --`.
4. Carry over only the intended fix changes. Leave scratch commits, debug edits, and experiment files behind.
5. If you reproduced a bug, turn that reproduction into a regression test.
6. Treat the scout-time Firstmate spec and any unmarked legacy `# Task` text as investigation context, not captain intent or current ship-time instructions.
7. Everything else in your original instructions carries over unchanged: the status protocol; the instruction inbox and its acknowledgement; the escalation rules, including ask-user; and every safety rule, except where the current delivery contract below explicitly replaces scout-only delivery rules.


For pipeline waits and timeouts, the pipeline drive and recovery instructions below supersede all earlier wait instructions.

# Pipeline drive calls
Always background the drive call, including reattachments, and read its return when it finishes.

# Current delivery mode contract
This task is now kind=ship with mode=no-mistakes.
This section supersedes every earlier brief instruction about delivery mode.
These current ship instructions supersede the scout delivery rules and report-based Definition of done.
Any earlier "Never push" or scout-only delivery language in this file is superseded.
Keep project edits inside this worktree and follow the brief's rules for storing task output.
Outside the worktree, write only that task material and the status and steering-inbox records authorized below.
Leave the worktree clean before reporting done.
The mode-specific Definition of done below is the current delivery contract.

# Current ship safety rule
1. Never push to the default branch. Never merge a PR.

The no-mistakes ask-user escalation below supersedes the scout rule 6 escalation shape.
   For a no-mistakes ask-user gate, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to `<lab>/home/data/promo/nm-<run>-findings.txt`, then report the gate with
   `needs-decision [at=<epoch>] [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=<lab>/home/data/promo/nm-<run>-findings.txt`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.

# Definition of done
Delivery contract: mode=no-mistakes
Ship branch: fm/promo
The task is complete only when committed on your branch.
When you believe it is complete, append `done [at=<epoch>]: {summary}` to the status file and stop.
Firstmate will then instruct you to run /no-mistakes to validate and ship a PR.
That first `done:` is the handoff that starts the pipeline, which owns the push; it is not a request to push from this copy.

You drive no-mistakes by responding to its gates, not by implementing fixes: do not hand-edit, commit, or fix findings yourself while a run is active.
Follow the guidance no-mistakes itself provides for the mechanics: /no-mistakes, `no-mistakes axi run --help`, and the `help` lines in each `axi` response.
When starting no-mistakes, pass `--intent` as only this brief's `## Captain's intent` subsection body, plus any later words the captain actually said, without adding speaker labels or direct address.
Do not include `## Firstmate spec`, later Firstmate constraints, or your own decisions and tradeoffs.
This replaces the no-mistakes skill's advice to enrich `--intent`.
The `--intent` string you pass must be self-sufficient: with the codebase, it must let a reader reconstruct roughly the same specification.
Where it refers to a report, decision, or PR, write the substance of the referenced items into `--intent` in the captain's terms, not only the pointer.

Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry.
Make every drive call as your `# Pipeline drive calls` instructions say.
Only a drive call's return reports the green PR: `no-mistakes axi status` never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.

When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - and before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status` once each.
If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append `blocked [at=<epoch>]: {the daemon error}` and stop, even when the run record still says running or fixing.
A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.
Otherwise apply the CI-only handoff below when it qualifies; if it does not, reattach at once by re-running `no-mistakes axi run` without flags, and never resend the same `respond`, which could answer the next gate unread.
Reattached, once checks are green it returns `checks-passed` immediately; if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.

CI-only handoff (always enabled): it qualifies when that status shows only CI still running and every preceding step completed (a skipped rebase is allowed).
Then do not reattach; delegate the next drive return using `FM_HOME=<lab>/home FM_STATE_OVERRIDE=<lab>/home/state /home/runkai/.no-mistakes/worktrees/6b05071b95c8/01MAR1PRNBM4BGZ7F8CVS3RPMM/bin/fm-procevent-ci.sh arm promo`.
On confirmed listener success, append one `paused [at=<epoch>]: CI wait delegated for <the PR URL arming printed>; waiting for the bound no-mistakes gate or outcome` status and END YOUR TURN.
Run no other drive, forge watch, inbox poll, timer or background monitor while that registration owns the wait.
If arming refuses before registration or confirms retirement, keep driving and report the refusal. On any other failure, including a timeout or an existing or uncertain registration, stop driving and report the ownership issue to firstmate. Never claim an unconfirmed handoff.
When firstmate returns the captured result, read it and resume the original run through its AXI commands; the capture never proves pipeline success.

Two firstmate rules are absolute:
- ask-user findings are never yours to answer: escalate to firstmate using rule 6's ask-user format and stop.
  Firstmate applies `ask-user-authority` and obtains any required captain decision.
  When the decision comes back, feed it to the gate with `no-mistakes axi respond` and let the pipeline apply it.
- NEVER pass `--yes` (or `-y`) to `no-mistakes axi run` or `no-mistakes axi respond`. It is banned fleet-wide.
  It auto-resolves every gate including ask-user findings with no escalation, and answering your own ask-user finding is a hard rule violation.

After /no-mistakes reports CI green (do not wait for it to monitor until merge), read the PR back from the forge and confirm it is not a draft (`gh pr view <url> --json url,isDraft` must return the reported PR URL and boolean `isDraft: false` in valid JSON); if it is a draft, mark it ready with `gh pr ready <url>` and read it back again. A failed read, malformed JSON, missing fields, or a different URL is not proof of readiness.
Then append `done [at=<epoch>]: PR {url} checks green` and stop.
That `done:` is accepted only when this copy's HEAD is a commit the /no-mistakes run pushed, so commit nothing after the run.
If you deliberately keep the PR a draft, append `paused [at=<epoch>]: {why the draft is held}` instead of done.
