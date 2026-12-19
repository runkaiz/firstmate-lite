# Live Firstmate brief CLI

Base `58e5079` and target `e241fa7` were run using equivalent disposable homes. The generated output below replaces only fixture home and code-root paths with `H` and `R`.

| Brief | Wait and proactive flags | Base bytes | Target bytes | Reduction | Target ceiling |
| --- | --- | ---: | ---: | ---: | ---: |
| no-mistakes | off | 18,874 | 13,538 | 28.3% | 13,922 |
| no-mistakes | on | 21,736 | 14,702 | 32.4% | 15,229 |
| direct-PR | off | 11,253 | 8,814 | 21.7% | 9,000 |
| direct-PR | on | 13,791 | 9,656 | 30.0% | 9,900 |
| local-only | off | 10,875 | 8,511 | 21.7% | 8,700 |
| local-only | on | 13,413 | 9,353 | 30.3% | 9,600 |
| scout | off | 9,246 | 7,014 | 24.1% | 7,200 |
| scout | on | 11,784 | 7,856 | 33.3% | 8,100 |

For the enabled no-mistakes ship, Rules went from 8,309 to 6,109 bytes and Definition of done went from 8,502 to 5,541 bytes.

## Generated target instructions for an enabled no-mistakes ship

# Rules
1. Never push to the default branch. Never merge a PR.
2. Keep project edits inside this worktree and reserve `H/data/size-no-mistakes/` for reports, ledgers, logs and small evidence.
   Use the report format in the current worker role contract for any report you write.
   Put bulky regenerable output such as model weights, runtime copies, caches and build output in the task's temporary directory or a shared cache.
   When clearing scratch folders, use a guarded explicit path such as `rm -rf -- "${DIR:?}/sub"`, never `cd` then `rm -rf` with a relative glob.
   Outside the worktree, write only that task material and the status and steering-inbox records authorized below.
   Leave the worktree clean before reporting done.
3. Use native gh for GitHub operations with complete selective --json fields and deterministic --jq/parsing; handle errors and ambiguous or missing results explicitly. Keep guarded merge and no-mistakes authority. Use this session's `browser` MCP tools for browser operations; if the session has none, report that instead of installing or fetching a browser tool.
4. Report status by appending one line:
   `echo "{state} [at=<epoch>]: {one short line}" >> 'H/state/size-no-mistakes.status' && { [ ! -e 'H/config/fleet-ledger' ] || 'R/bin/fm-fleet-ledger.sh' appended 'H/config' 'H/state/size-no-mistakes.status' >/dev/null 2>&1 || true; }`
   States: working, needs-decision, blocked, paused, done, failed.
   Replace `<epoch>` with the number `date +%s` prints; any other stamp records no time.
   Each append wakes firstmate, so use `working` only for phase changes a supervisor would act on, never step-by-step progress.
   Whenever you mention a PR anywhere, write its full https:// URL exactly as the forge printed it, never a bare number such as "PR 108".
   A mid-task `working:` line (including setup complete) is nonterminal: it never ends the turn by itself; keep going until a defined `done:` gate or a wait, stop or handoff this brief tells you to end the turn for.
   Use `paused: {why}` - distinct from `blocked:`, which means you are stuck and need help - when deliberately waiting for something expected to clear on its own, including your own validation round.
   Before ending your turn with your own background shell or monitor still running, or before waiting on your own pipeline run or a long foreground command, append `paused [at=<epoch>]: {job and completion condition}` once per hold, not per poll or retry; add `until <YYYY-MM-DDTHH:MMZ>` (UTC) when you know it.
   Do not declare active implementation or reasoning as a wait. Firstmate may still raise one first-sight alert.
   Follow the Definition of done for no-mistakes drive calls and their recovery.
   For other jobs that finish on their own and may outlast one tool call:
   - In Claude Code, use the Bash tool's `run_in_background`, declare the wait, and end your turn for the exit wake. While it runs, never poll or re-issue the wait.
   - In other harnesses, wait with one blocking tool call at the longest timeout your shell tool allows unless told to background it. If the wait times out, repeat the identical wait at once, with no intervening text, status append, or check.
   For a long-lived service, background its launcher and wait only for readiness. In Claude Code, background a separate readiness check and end your turn for the check's exit wake. After use, stop the service and verify its resources are released.
5. If you hit the same obstacle twice, append `blocked [at=<epoch>]: {why}` and stop; firstmate will help.
6. If a decision belongs above the implementation worker (product choices, destructive actions),
   append `needs-decision [at=<epoch>]: {summary of options}` and stop. Firstmate will reply with the decision.
   For a no-mistakes ask-user gate, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to `H/data/size-no-mistakes/nm-<run>-findings.txt`, then report the gate with
   `needs-decision [at=<epoch>] [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=H/data/size-no-mistakes/nm-<run>-findings.txt`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.
   A decision or blocker you opened stays open until a `resolved` line carrying its exact key lands; a later `done:` or `working:` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that line; when a blocker or wait clears WITHOUT a firstmate reply, append `resolved [at=<epoch>]: {how it cleared}` yourself (same `[key=<slug>]` if you opened it with one) as you resume.
7. Never administer infrastructure that every lane shares:
   - The `no-mistakes` daemon: stopping, restarting, or updating it kills other lanes' runs, so only firstmate manages it.
     Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status`.
     If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append `blocked [at=<epoch>]: {the daemon error}` and stop, even when the run record still says running or fixing.
     Otherwise, if the run is still running or fixing, reattach and keep going as directed by the Definition of done. A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.
   - The task-copy root your worktree came from, and the repository every worktree shares.
     Never create, remove, prune, move, or reassign a worktree, even one that looks unused or your own, and never write into a sibling worktree's directory.
     The act is the rule; `git worktree add|remove|move|prune` and the equivalent runtime-backend operations are only examples.
   If you need a second checkout or the daemon touched, append `blocked [at=<epoch>]: {what you need}` and stop; firstmate arranges it.

# Waiting
Every turn you take resends your whole context, so a wait must cost no turns.
After you append `needs-decision:` or `blocked:`, end your turn at once and check nothing: the answer arrives as a terminal message that starts your next turn.
For external conditions, use rule 4 to run a command that returns when the state changes, such as `gh pr checks <pr> --watch` or `until <condition>; do sleep 30; done`.
Never spend turns on `sleep` followed by a status check, and never background a command in order to poll it.
For foreground waits, Pi needs a `timeout` of at most 2700 seconds and Claude Code allows a `timeout` of up to 600000 ms. If Codex yields a session, block on empty `write_stdin` polls of up to 300000 ms. Elsewhere assume at most 10 minutes.

# Definition of done
Delivery contract: mode=no-mistakes
Ship branch: fm/size-no-mistakes
The task is complete only when committed on your branch.
When implementation is committed and ready for validation, run `FM_CONFIG_OVERRIDE=H/config bash R/bin/fm-proactive.sh status` once.
If it reports `PROACTIVE MODE: on`, invoke /no-mistakes immediately on this same worker, without an intermediate done declaration.
Explicit validation stops, holds, unmet dependencies, and task constraints still win.
If mode is off or unreadable, append `done [at=<epoch>]: {summary}` to the status file and stop; firstmate will instruct you to run /no-mistakes.
The selected full pipeline owns the push in either case.

You drive no-mistakes by responding to its gates, not by implementing fixes: do not hand-edit, commit, or fix findings yourself while a run is active.
Follow the guidance no-mistakes itself provides for the mechanics: /no-mistakes, `no-mistakes axi run --help`, and the `help` lines in each `axi` response.
When starting no-mistakes, pass `--intent` as only this brief's `## Captain's intent` subsection body, plus any later words the captain actually said, without adding speaker labels or direct address.
Do not include `## Firstmate spec`, later Firstmate constraints, or your own decisions and tradeoffs.
This replaces the no-mistakes skill's advice to enrich `--intent`.
The `--intent` string you pass must be self-sufficient: with the codebase, it must let a reader reconstruct roughly the same specification.
Where it refers to a report, decision, or PR, write the substance of the referenced items into `--intent` in the captain's terms, not only the pointer.

Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry.
In Claude Code, start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool's `run_in_background`, including reattachment calls. End your turn and read its return on the exit wake.
Do not poll the background task, re-issue a blocking wait, or start another drive while it runs.
For harnesses other than Claude Code:
Use one foreground drive call at a time. When starting `no-mistakes axi run`, set `--wait` (default 8m) below your command limit.
Do not substitute a timer for the drive.

Only a drive call's return reports the green PR: `no-mistakes axi status` never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.
When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - run `no-mistakes daemon status` and `no-mistakes axi status` once each. If rule 7 confirms daemon failure, report it and stop. Otherwise apply the CI-only handoff below when it qualifies; if it does not, reattach at once by re-running `no-mistakes axi run` without flags, and never resend the same `respond`, which could answer the next gate unread.
Reattached, once checks are green it returns `checks-passed` immediately; if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.

CI-only handoff (always enabled, independent of proactive mode or wait configuration): it qualifies when that status shows only CI still running and every preceding step completed (a skipped rebase is allowed).
Then do not reattach; delegate the next drive return using `FM_HOME=H FM_STATE_OVERRIDE=H/state R/bin/fm-procevent-ci.sh arm size-no-mistakes`.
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

## Home additions refusal

`fm-brief.sh shadow-delivery sample-project --mode no-mistakes` exited 1 and wrote no task directory.

```text
error: H/config/brief-include.md must not carry a 'Delivery contract: mode=' line; the delivery mode is a per-task --mode decision
```
