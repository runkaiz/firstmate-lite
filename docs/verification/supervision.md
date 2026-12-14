# Supervision integration verification

Audience: maintainer verification.

This record supports current session-start, turn-end, watcher-continuity, supervision-host, and wedge-alarm guarantees.
Operator behavior and active limits remain in the linked current guides.
Task-specific chronology, temporary paths, run identifiers, and delivery transcripts remain in private reports or PR evidence.

## Proactive instruction and merge fixtures

On 2026-10-29, the opt-in `config/proactive` interface passed deterministic instruction and merge fixtures.
Refresh with:

```sh
bash bin/fm-test-run.sh tests/fm-supervision-instructions.test.sh tests/fm-pr-merge.test.sh
bash bin/fm-test-run.sh tests/fm-task-delivery.test.sh
```

Both commands passed with `failed=0 skipped_gate=0`.
The preference fixture checks cold process reads, on/off/toggle, directory overrides, malformed bytes, off restoration, and policy delivery for claude, codex, omp, agy, and unknown fallback.
The shared wake presentation carries the current mode and compact policy reference for MAIN and the supervision host, without changing the branch's byte-stable system prompt or its lease/role partition.
The delivery fixture reported `FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0` and verifies that new proactive no-mistakes briefs omit the intermediate done/invocation exchange, retain the current-mode recheck and explicit holds, and restore the baseline when off.
Merge fixtures prove ordinary green reviewed PRs can use the proactive path with yolo off, while off/malformed/revoked mode, unresolved/unreadable reviews, red/missing checks, holds, queues, and waivers refuse before the forge merge.
The mode is re-read under the toggle's lock before that synchronous action.
No endpoint or backend lifecycle mechanism changed, so tmux and Herdr use the same instruction path without backend-specific changes.
These are executable-interface and package-contract fixtures, not proof of model obedience, live forge merging, or measured turn/token/latency improvement.
On 2026-11-15, GNU Bash 5.3.15 on Linux passed the local-only extension through:

```sh
bash bin/fm-test-run.sh tests/fm-task-delivery.test.sh tests/fm-branch-supervision.test.sh tests/fm-supervision-instructions.test.sh
```

The result was `FM_TEST_SUMMARY total=3 failed=0 skipped_gate=0`.
The local landing fixture exercises MAIN attended and away, plus the away branch, with project and dispatch yolo off; proactive on fast-forwards to the declared ship head, while off/malformed mode, a review-first restriction persisted as a captain hold, failed/missing readiness, and a dirty worker copy refuse without moving the default branch.
That dated run predates the [attended routine exceptions](../../bin/fm-branch-prompt.sh); `tests/fm-branch-supervision.test.sh` now covers the guarded attended landing path without rewriting the task's recorded yolo.
The supervisor remains responsible for interpreting natural-language restrictions, scope, and validation evidence; these fixtures prove the executable guards, not that model judgment.
The shared merge entrypoint and instruction delivery have no harness-specific or tmux/Herdr lifecycle change.
The policy owner remains the [conditional proactive policy](../../.agents/skills/proactive/policy.md).

## Away records and worker return counts

The version 2 away-record interface retains version 1 compatibility while ignoring retired channel, expected-return, and spend fields.
The record owner and current operator references remain `bin/fm-afk-contract.sh` and [configuration](../configuration.md#supervision-host-configsupervision-host).
On 2026-11-14, GNU Bash 5.3.15 on Linux passed these deterministic checks:

```sh
bash bin/fm-test-run.sh tests/fm-afk-contract.test.sh
bash bin/fm-test-run.sh tests/fm-branch-supervision.test.sh
bash bin/fm-test-run.sh tests/fm-control.test.sh tests/fm-afk-return.test.sh
```

The first two commands each reported `FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0`; the third reported `FM_TEST_SUMMARY total=2 failed=0 skipped_gate=0`.
`tests/fm-control-relaunch.test.sh`, `tests/fm-afk-launch.test.sh`, and `tests/fm-session-start.test.sh` also passed in the canonical runner; the relaunch guard exercises canned providers rather than live agents.

Record tests verify verbatim words, same-turn entry, byte-preserving refresh/archive of older records, and rejection of removed options without writing a record.
The return-count checks distinguish stopped workers from retained reports and history, while preserving continuation evidence, unmerged bytes, identity, and deferred status.
The Herdr fixture checks exact endpoint absence, stop receipts, and replacement launch without starting a server to count workers; stopped-server, unreadable, malformed, mismatched-pane, live-agent, stale-receipt, foreign-owner, inconsistent-session, and missing-receipt evidence remains counted.
Typed steering still refuses a stopped worker until lifecycle relaunch clears its receipt.
These counts serve return reporting, not away-mode admission.
The distinct producer/delivery regression in `tests/fm-branch-supervision.test.sh` checks caller-selected backlog lookup and a durable hold on existing delivery while reporting under the producer's wake scope, without creating a surrogate task.
Its generated-prompt check verifies the emitted decision interface, not autonomous target selection.
`bin/fm-branch-prompt.sh` "Handoff recovery while away" owns handoff escalation.
These deterministic checks do not prove model compliance or live vendor lifecycle behavior; no harness mechanics or runtime-backend classification changed.

## Native session-start delivery

[Antigravity CLI native startup evidence](agy.md#primary-startup-and-supervision) is recorded with the agy adapter.

### Separate homes

On 2026-11-11 UTC, Claude Code 2.1.322 and codex-cli 0.167.1 each launched in a separate Git-free home initialized by `bin/fm-install.sh` from one shared checkout.
With isolated harness settings and a loopback provider, the following commands submitted the linked `AGENTS.md` content, a probe skill description, and the `SESSION START - <home>` digest containing that home's private test note in their first provider request.
Each home had a populated `state/.session-start-complete` before the request reached the provider.

```sh
bin/fm-start.sh claude -p --strict-mcp-config --setting-sources project probe
bin/fm-start.sh codex --dangerously-bypass-hook-trust exec --skip-git-repo-check probe
```

Captured-request assertions printed:

```text
claude: linked instructions, skill, native startup digest, and home session lock verified
codex: linked instructions, skill, native startup digest, and home session lock verified
```

The fixture used Claude's linked project settings and a trusted Codex project with the test-only hook prompt bypass above.
The loopback provider rejected the requests after capture, so this verifies native discovery and startup delivery without a model response or external API.
`bash bin/fm-test-run.sh tests/fm-split-home.test.sh` verifies the installer, shared update, and task lifecycle with local Git and stubbed tmux.

### Combined checkout transport

The cross-harness transport pass ran on 2026-07-17 with Codex 0.144.4 and the tracked Claude hook wiring.

Codex command shape:

```sh
codex exec --ephemeral --dangerously-bypass-hook-trust \
  --dangerously-bypass-approvals-and-sandbox \
  --output-last-message last.txt \
  'Follow any SessionStart hook context before this prompt.'
```

Observed result: the `SessionStart` hook completed and its stdout reached model context.

### omp (Oh My Pi) native delivery, 2026-09-05

The omp Run-tier adapter was verified on 2026-09-05 with omp 18.1.11 and the openai-codex `gpt-6-astra` model through `FM_OMP_LIVE_E2E=1 tests/fm-omp-primary-live-e2e.test.sh`, which drives a real omp in its JSON-RPC stdio mode inside an isolated lab clone.
Both tracked `.omp/extensions/*.ts` files loaded by auto-discovery alone (no `-e`, no trust dialog), `before_agent_start` returned the digest as a persistent context message, the model quoted the lab's `SESSION START -` heading back on its first turn, `state/.session-start-complete` was recorded, and `state/.lock` named the omp process, so ancestry detection identified the markerless binary.
omp's `session_start` payload carries no reason field, so the adapter derives the source: the first start of the process is `startup` (or `resume` from a `--continue`/`--resume` launch line) and a later in-process start is `clear`; `tests/fm-omp-harness.test.sh` pins that mapping over a fake omp API.
A file named both by `-e` and by auto-discovery loads twice (two factory calls, doubled `session_stop` continuations), which is why a secondmate launch never names its auto-discovered primary extensions with `-e` and the per-task busy extension lives in `state/`.

### Run-tier source vocabulary and context-reset injection

The run tier depends on three facts only the vendor can supply: the session-open source it reports, whether hook stdout reaches model context on a context-RESET open rather than only a cold one, and whether a worker the hook detaches survives the hook returning.
The first two were measured on 2026-08-05 against a throwaway Firstmate-shaped lab carrying each harness's own tracked registration with a recorder standing in for `bin/fm-sessionstart-run.sh`.
Each open printed a source-stamped token, and the model was asked to quote that token back, so producing hook stdout could never be mistaken for delivering it.
The third is recorded below.

| Harness | Version verified | Cold open | Context reset | Context-preserving reopen |
| --- | --- | --- | --- | --- |
| Claude | 2.1.222 (Claude Code) | `source=startup`, token quoted back in both `-p` and the TUI | `/clear` reports `source=clear` and `/compact` reports `source=compact`; both re-injected a fresh token that the model quoted back | `claude --continue` reports `source=resume` |
| Codex | codex-cli 0.146.0 | `source=startup` under `codex exec`, token quoted back | Not reachable from a tracked project registration; see the limit below | `codex exec resume --last` reports `source=resume` |

Codex's interactive TUI fired no project `SessionStart` hook at all in the same lab where `codex exec` fired it reliably, which matches the earlier 2026-07-28 finding for 0.145.0.
Codex's run tier is therefore verified only for `codex exec` startup and context-preserving resume.
The interactive TUI is a known uncovered gap: Firstmate has no tracked session-open, compaction, or re-emit channel there, ships no global hook, and does not claim instruction-refresh delivery for that surface.

### Detached session-open workers survive the hook

Session start composes its digest from local reads and runs every external-network call in a worker detached by the hook (`bin/fm-startup-network.sh`), so a harness that reaped the hook's process tree would silently stop running the sweeps rather than merely delaying them.
Verified on 2026-08-06 with Claude Code 2.1.222 in a throwaway lab whose `bin/fm-bootstrap.sh` sleeps 6s before writing a marker, so the marker can exist only if the worker outlived the hook and the whole `claude -p` process.

```text
$ claude -p --permission-mode bypassPermissions '<quote the session-start token>'
FMHOOKTOKEN-startup-1-abc123
--- claude exited at 13:38:40; polling for the detached worker's marker ---
MARKER at +4s: detached worker survived the hook
state=done
started=1786048716
finished=1786048723
```

The worker started before the harness exited and published 6s after it was gone.

Codex was not installed as a run-tier lab in this measurement, so its evidence for this fact is NOT refreshed; `tests/fm-sessionstart-hook-live-e2e.test.sh` asserts it for each installed Claude and Codex exec adapter and is the command that refreshes their record.
A harness that did reap the worker degrades loudly rather than silently: the leftover record reads as an abandoned run needing a rerun, and the next session start re-derives every finding, because these sweeps are idempotent detectors.

Current deterministic and live entry points:

```sh
tests/fm-sessionstart-nudge.test.sh
tests/fm-session-start.test.sh
tests/fm-startup-network.test.sh
FM_SESSIONSTART_HOOK_LIVE_E2E=1 tests/fm-sessionstart-hook-live-e2e.test.sh
```

`tests/fm-sessionstart-hook-live-e2e.test.sh` is the command that refreshes the Claude and Codex exec table above; run it after upgrading any of those harnesses.
It reports an absent adapter explicitly and refuses to pass when neither adapter was installed.

### Per-task endpoint reads cannot truncate the digest

A per-task backend endpoint liveness read that dies mid-read inside the digest process takes every later stage with it, and a parent wrapper that banners only the runtime-bound exit stays silent about the missing sections.
The digest now runs each per-task endpoint read in its own bounded child (`FM_SESSION_START_ENDPOINT_TIMEOUT`, default 10s) whose death, hang, or nonzero surprise becomes that task's own `endpoint: error` line, and the parent wrapper banners ANY nonzero child exit, naming the stage and the abnormal exit status.
Verified on 2026-09-27 with the deterministic process-tree tests that reproduce both failure shapes with real processes and no harness:

```sh
tests/fm-session-start.test.sh
# ok - a killed per-task endpoint read becomes that task's error line and the digest completes
# ok - a hung per-task endpoint read hits its configured bound, reports the task, and leaves nothing stuck
# ok - a digest child killed mid-stage is bannered by the parent, which still exits 0
```

The kill test's fake `ps` walks real `/proc` ancestry to TERM the digest bash itself mid-lock-stage, so the parent-wrapper banner path is exercised end to end rather than asserted from output shape alone.
Both process-tree cases therefore need a readable `/proc` and print a skip line without it, and the companion case that pins a signal death to a nonzero status on the perl timeout mechanism skips when `perl` is absent.
These guarantees are process semantics, not vendor-emitted signals, so no live-harness guard is owed; the same suite is the refresh command.

## Semantic busy state

The per-adapter semantic sources behind [`bin/fm-busy-lib.sh`](../../bin/fm-busy-lib.sh) were live-verified on 2026-07-28 against firstmate-launched workers wired exactly as `fm-spawn` writes them.
Each pass polled `state/<id>.busy-state` while a real turn ran.

| Harness | Version verified | Semantic source | Observed result |
| --- | --- | --- | --- |
| Pi | 0.82.0 | Extension `agent_start` / `agent_settled` with `ctx.isIdle()` | The spawn seed `busy source=fm-spawn`, then `busy source=pi-ext event=agent-start`, then `idle source=pi-ext event=agent-settled`; the turn-end marker was still touched. |
| omp | 18.1.11 | Extension `agent_start` / `agent_end` without `willContinue` | Live Herdr scout on `openai-codex/gpt-6-astra` (2026-09-05): the spawn seed `busy source=fm-spawn`, then `busy source=omp-ext event=agent-start`, then `idle source=omp-ext event=agent-end` at the natural end of the brief; a steer through `fm-send` reopened `busy … agent-start`, and a control-plane interrupt closed it with `idle … agent-end` (omp fires `agent_end` on an interrupted turn). `ctx.isIdle()` is deliberately not consulted because it reads false at a natural TUI `agent_end`. |
| Claude | 2.1.220 (Claude Code) | Hooks `UserPromptSubmit`, `Stop`, `StopFailure`, `SessionEnd` | `UserPromptSubmit` fired for the argv launch prompt and each steer, and `Stop` closed every completed turn. A mid-stream Escape interrupt fired no closing hook, which is why the firstmate-controlled clear exists. `StopFailure` and `SessionEnd` are wired from the four hook names present in the installed binary; only the abnormal paths they cover were not reproduced live. |
| Codex | codex-cli 0.145.0 | None usable | See below; classifies `unknown codex-unverified`. |

Codex was probed two ways, both refused:

```sh
codex app-server daemon start
codex exec --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 'Reply with exactly PROBE2.'
```

The daemon refused with `managed standalone Codex install not found`, and an interactive TUI worker neither starts nor attaches to the app-server control socket, so no client can observe its turns.
In this 2026-07-28 Codex 0.145.0 semantic-busy probe, Firstmate-written lifecycle project hooks under `<worktree>/.codex/hooks.json` fired for neither an interactive pane whose directory trust was granted nor `codex exec`, in both cases with `--dangerously-bypass-hook-trust`, while an untracked global probe fired in the same runs; Firstmate does not ship, install, recommend, or depend on that global path.
Codex also exposes no `StopFailure` hook, so an API-error turn end would need separate coverage even after hook discovery works.
The app-server protocol schema does define the required lifecycle (`turn/started`, plus a `turn/completed` status of `completed`, `interrupted`, `failed`, or `inProgress`), so the gate is a reachability problem rather than a protocol gap.

Deterministic entry points:

```sh
tests/fm-busy-state.test.sh
tests/fm-busy-adapter-wiring.test.sh
tests/fm-crew-state.test.sh
```

## Turn-end guard

[Antigravity CLI Stop recovery and idle wake evidence](agy.md#primary-startup-and-supervision) is recorded with the agy adapter.

The blocking and bounded-follow-up mechanisms were validated across the harnesses below on 2026-07-08 through 2026-09-21, with Claude's replacement Stop-owned path revalidated on 2026-09-21 and omp's blocking `session_stop` hook validated on 2026-09-05.

| Harness | Version verified | Mechanism | Observed result |
| --- | --- | --- | --- |
| Claude | 2.1.278 | Cooperative blocking `Stop` guard plus `asyncRewake` auto-arm | A fresh unsupervised session received the full session-start digest through the tracked `SessionStart` hook, reclaimed a stale dead-owner lock, completed two tokenless rewake cycles with no model arm command or guard continuation, and left a competing live owner unchanged. |
| Codex | 0.142.1 | Blocking `Stop` hook | Hook process root stayed anchored to the trusted checkout and one continuation ran. |
| omp | 18.1.11 | Blocking `session_stop` hook returning `{ continue: true, additionalContext }` | In the isolated rpc lab (2026-09-05), the successor watcher was frozen with `SIGSTOP` until its beacon passed the lab `FM_GUARD_GRACE` of 20s while its arm child stayed attached (a killed watcher closes its arm child and the extension re-arms before the guard can fire); the next turn end raised the guard, the guard spy recorded `rc=2` followed by a stop carrying `stop_hook_active: true`, omp compelled a continuation carrying the `turn-end-guard` operational text, the `fm_watch_arm_omp` invocation count then rose to at least two, and a live watcher held the home lock after the thaw; the flagged stop was allowed, so exactly one continuation ran. `session_stop` never fired for an interrupted turn. |

### Claude lock ownership and auto-arm

The secondmate-home scope and manual-repair wake path were measured with Claude Code 2.1.207 on 2026-07-12, when a native background completion re-invoked the idle model with no human input.
The current Stop-owned main/secondmate inclusion and child-worktree exclusion are covered deterministically by `tests/fm-claude-stop-autoarm.test.sh`.
Session-lock ownership in `bin/fm-session-lock-lib.sh` is decided against a session's whole contiguous harness ancestry rather than one chosen pid, so the Stop auto-arm reaches its lock owner wherever that owner sits: a pid of Claude Code's multi-level `bg-spare` hook worker chain, or an inner pid when a harness-named daemon parents the session.
A background Claude session whose transient helper chain is recycled loses that contiguity while its recorded owner stays alive, so the library also accepts a trusted same-session id: `CLAUDE_CODE_SESSION_ID` counts only when `CLAUDE_PID` is a Claude-shaped member of the current run, it must equal the id `bin/fm-lock.sh` recorded in `state/.lock-session`, and the recorded pid must still be a live harness, while every weaker combination (no id, no sidecar, an untrusted id, a different id, a dead recorded pid) leaves the ancestry verdict unchanged.
For such a session `bin/fm-lock.sh` records `CLAUDE_PID` on lock line 1 instead of the outermost chain pid, so a shared daemon or front-end that outlives the session never keeps a dead session's lock alive, and a same-session confirmation never rewrites a live line 1.
Harness identity is read from the executable path and `argv[0]` as well as the command basename, because Claude Code's native installer names the per-session executable by its version (`.../share/claude/versions/2.1.220`): `ps -o comm=` reports that path on macOS and the bare version string on Linux, and neither basename names a harness.
`tests/fm-session-lock-ancestry.test.sh` pins both platforms' reporting semantics behind a deterministic process table and runs the real Stop auto-arm in version-named, daemon-parented, and combined real process trees.
The same suite drives the ancestry and session-id signals apart in that table, asserting the divergence itself so no case is vacuous, and runs a real orphaned front-end, daemon, pty-host, and bg-spare tree whose daemon is ended mid-run: the same id keeps arming through the real `bin/fm-lock.sh`, `bin/fm-claude-stop-autoarm.sh`, and `bin/fm-turnend-guard.sh --claude` with lock line 1 and the sidecar untouched, a different id, an untrusted id, and no id each keep the live-owner refusal naming the recorded id, and the dead front-end is reclaimed onto the spare's pid rather than the outermost pty-host.
`tests/fm-turnend-foreign-owner-repro.py` keeps the genuinely foreign live owner as the negative control and adds the same-id positive control.
Both ran on 2026-09-18 on macOS with bash 3.2.57 as the fake harness interpreter:

```sh
tests/fm-session-lock-ancestry.test.sh
tests/fm-turnend-foreign-owner-arm-fix.test.sh
```

Observed output, bounded to the lines the new coverage adds:

```text
ok - session-lock: a trusted same-session id keeps owning a recycled background chain, and nothing weaker does
ok - session-lock: a trusted id anchors the lock on the model-loop process, anything else on the outermost pid
ok - session-lock e2e: a background session keeps its lock and its supervision across a recycled helper chain
same-session acquisition rc=0 stdout='lock acquired: harness pid 41994\nlock_rc=0\n' stderr=''
other-session acquisition rc=0 stdout='lock_rc=1\n' stderr='error: another live firstmate session holds the lock (pid 41994, session synthetic-same); operate read-only until resolved\n'
FIXED same-session id owns the lock; a different id is still foreign
COMPLETE
```

No live unattended Claude background session ran on the verifying machine: that topology is documented by the real process listings in issues #3902, #2314, #3398, and #4066, and the coverage above is the structural predicate plus those executable fixtures, not a live pass.
[`sessionstart-nudge.md`](../sessionstart-nudge.md#shared-wrapper-and-safety) owns the nudge wrapper's separate ancestry check and its redundant-nudge behavior after helper-chain recycling.
`tests/fm-watch-arm.test.sh` runs real watcher and arm cycles against durable on-disk state to verify that a delivered reason survives until post-handling acknowledgement and stops replaying after acknowledgement, while an unrelated queue append cannot make a watcher cycle that delivered nothing look successful.
The same suite seeds a keyed open decision in a retained worker's status log, establishes the incremental OPEN DECISIONS cursor, interrupts supervision, and checks queued-wake recovery against the [recovery episode contract](../watcher-continuity.md#recovery-episode-acknowledgement); the next ordinary drain still folds the open decision after an empty re-arm.
It also covers silent empty re-arms, new status written during downtime, interrupted handling, handling-window generation reuse, non-fatal moved-generation acknowledgement with sequence-bounded consumption, and a persistent successor remaining live after recovery is acknowledged.

The Claude product live path ran with Claude Code 2.1.278 on 2026-09-21.
The same guard also passed once under Claude Code 2.1.236 and 2.1.219 during this verification.

```sh
claude --version
FM_CLAUDE_LIVE_E2E=1 tests/fm-claude-stop-autoarm-live-e2e.test.sh
```

Observed output:

```text
2.1.278 (Claude Code)
ok - Claude 2.1.278 (Claude Code) live E2E reclaimed a stale session lock through session start, completed two tokenless Stop-owned rewake cycles, and preserved the competing-live-owner boundary
```

Current entry points:

```sh
tests/fm-turnend-guard.test.sh
tests/fm-supervision-instructions.test.sh
```

The Claude auto-arm false-failure, guard-predicate, and monotonic bounded fail-open correction was verified on 2026-08-02 with the installed ShellCheck 0.11.0 and isolated behavior suites.

```sh
bin/fm-lint.sh
bin/fm-doc-audience-check.sh
bin/fm-test-run.sh tests/fm-claude-stop-autoarm.test.sh tests/fm-guard-stale-banner.test.sh tests/fm-turnend-guard.test.sh tests/fm-supervision-instructions.test.sh
```

Observed output:

```text
fm-lint.sh: ShellCheck 0.11.0 (pinned 0.11.0)
fm-doc-audience-check: ok surfaces=61 local_links=174
FM_TEST_SUMMARY total=4 failed=0 skipped_gate=0 duration_ms=102585
```

The fresh-beacon portion of the model-aware pull-guard predicate (`bin/fm-guard.sh` accepts a beacon within grace without a live watcher under the Claude Stop auto-arm model) was verified on 2026-08-04 with the installed ShellCheck 0.11.0 and the same isolated behavior suites.

```sh
bin/fm-lint.sh
bin/fm-doc-audience-check.sh
bin/fm-test-run.sh tests/fm-claude-stop-autoarm.test.sh tests/fm-guard-stale-banner.test.sh tests/fm-turnend-guard.test.sh tests/fm-supervision-instructions.test.sh
```

Observed output:

```text
fm-lint.sh: ShellCheck 0.11.0 (pinned 0.11.0)
fm-doc-audience-check: ok surfaces=64 local_links=188
FM_TEST_SUMMARY total=4 failed=0 skipped_gate=0 duration_ms=80078
```

### Claude drops the exit 2 of a hook it timed out, 2026-09-23

This supports the `bin/fm-claude-stop-autoarm.sh` header statement that a park outliving the hook timeout ends without a rewake.
It was first measured on Claude Code 2.1.278 and re-measured on 2.1.281 on macOS arm64, in a scratch git project on a private tmux socket with no Firstmate hooks loaded.
Each arm registered one one-shot async `Stop` hook through `--settings`, with `asyncRewake: true` and `timeout: 30`, in an interactive `claude --model haiku --tools ''` session given one short prompt.

```json
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"<probe>/hook-timeout.sh","asyncRewake":true,"timeout":30}]}]}}
```

The control hook slept 10 seconds, printed a reply request to stderr, and exited 2 on its own.
The timeout hook trapped `TERM`, backgrounded `sleep 300`, waited, and on `TERM` printed a reply request to stderr and exited 2.

| Arm | Hook log (seconds after the prompt) | Pane afterwards |
| --- | --- | --- |
| Control, exit 2 before the timeout | started +2, exited 2 at +12 | `Stop hook feedback` followed by the requested reply |
| Timeout, exit 2 from the `TERM` handler | started +2, `TERM` and exit 2 at +32 | no `Stop hook feedback` and no reply, still idle at +111 |

## Watcher continuity

The cross-harness evidence combines the 2026-07-17 live pass with Claude's replacement Stop-owned path revalidated on 2026-09-21, all against isolated project and home state.
No credential material was copied into a fixture.

```text
Claude Code 2.1.278
codex-cli 0.144.4
```

| Harness | Exact opt-in command | Observed guarantee |
| --- | --- | --- |
| Claude | `FM_CLAUDE_LIVE_E2E=1 tests/fm-claude-stop-autoarm-live-e2e.test.sh` | The tracked `SessionStart` hook reclaimed a stale owner before two Stop-owned cycles, and a competing live owner prevented arm, rewake, epoch write, or lock replacement. |
| Codex | `FM_CODEX_LIVE_E2E=1 tests/fm-codex-continuity-live-e2e.test.sh` | The one-second foreground checkpoint returned without switching to the arm wrapper. |
| omp | `FM_OMP_LIVE_E2E=1 tests/fm-omp-primary-live-e2e.test.sh` | One initial `fm_watch_arm_omp` invocation (the openai-codex model reaches extension tools through omp's `xd://` virtual-file bridge, a `write` to `xd://fm_watch_arm_omp`, counted as the same invocation) started a live watcher; an actionable close spawned a ledger-linked successor and woke main exactly once; the lab is reaped by path, and omp 18.1.11 did not exit within 30s of its rpc stdin closing, recorded as a note. omp 18.1.11, 2026-09-05. |

The immediate handling-successor poll was verified with real watcher processes and an isolated home.
The regression proved a handling successor durably queued a crew event within the bounded poll window.

```sh
bin/fm-test-run.sh tests/fm-watch-recovery-loop.test.sh
```

Observed output:

```text
ok - a resurfacing handling successor stays alive and supervises instead of going blind
```

The Codex foreground-checkpoint behavior was exercised hermetically on 2026-09-14 with real watcher processes and isolated home state.
That run observed an announced recovery remain announced through a quiet checkpoint, a never-announced generation surface once, and a durable wake appended during a live checkpoint resurface.
Its announced-recovery fixture had no unacknowledged durable queue row, so it did not establish that the old behavior reproduced the regression; the revised counterfactual fixture and result are recorded separately below.
This state transition depends on Firstmate's checkpoint wrapper rather than vendor output, so no live Codex prompt was required.

```sh
bin/fm-test-run.sh tests/fm-watch-checkpoint.test.sh
```

Observed output:

```text
ok - an announced recovery is not reannounced by the next foreground checkpoint
ok - a never-announced recovery still surfaces once from a foreground checkpoint
ok - a queue append during a foreground checkpoint still resurfaces
FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0 duration_ms=11750
```

On 2026-10-07 the announced-recovery fixture was revised so it reproduces the original failure.
It appends a durable queue row, lets a first checkpoint announce that recovery generation while the row stays unacknowledged, then runs a second checkpoint and asserts it supervises for its full bound with the generation and row unchanged.
The fixture was run on its own in an isolated copy of the test file, once with the checkpoint wrapper as committed and once with its `FM_WATCH_FOREGROUND_CHECKPOINT=1` export removed.
From the repository root, this command isolates that test function, runs it against the committed wrapper, then runs it against a temporary control wrapper with the checkpoint export removed:

```sh
set -eu
root=$PWD
runner=$(mktemp tests/.fm-watch-checkpoint.XXXXXX)
control_bin=$(mktemp -d tests/.fm-watch-checkpoint-bin.XXXXXX)
trap 'rm -rf "$runner" "$control_bin"' EXIT
for source in "$root"/bin/*; do
  [ -f "$source" ] || continue
  name=${source##*/}
  [ "$name" = fm-watch-checkpoint.sh ] || ln -s "$source" "$control_bin/$name"
done
sed '/^export FM_WATCH_FOREGROUND_CHECKPOINT=1$/d' \
  "$root/bin/fm-watch-checkpoint.sh" > "$control_bin/fm-watch-checkpoint.sh"
chmod +x "$control_bin/fm-watch-checkpoint.sh"
awk '
  /^test_quiet_checkpoint_exits_124_cleanly$/ { exit }
  /^CHECKPOINT=/ {
    print "CHECKPOINT=\"${FM_TEST_CHECKPOINT:-$ROOT/bin/fm-watch-checkpoint.sh}\""
    next
  }
  { print }
' "$root/tests/fm-watch-checkpoint.test.sh" > "$runner"
printf '%s\n' 'test_announced_recovery_is_not_reannounced_by_next_checkpoint' >> "$runner"
FM_TEST_CHECKPOINT= bash "$runner"
status=0
FM_TEST_CHECKPOINT="$control_bin/fm-watch-checkpoint.sh" bash "$runner" \
  > "$control_bin/control.out" 2>&1 || status=$?
cat "$control_bin/control.out"
[ "$status" -eq 1 ] \
  && grep -Fqx 'not ok - announced recovery checkpoint exit: expected exit 124, got 0' \
    "$control_bin/control.out"
```

Observed output with the checkpoint distinction:

```text
ok - an announced recovery is not reannounced by the next foreground checkpoint
```

Observed output without the checkpoint distinction:

```text
not ok - announced recovery checkpoint exit: expected exit 124, got 0
```

Deterministic entry points:

```sh
tests/fm-watcher-lock.test.sh
tests/fm-watch-arm.test.sh
tests/fm-watch-recovery-loop.test.sh
tests/fm-watch-checkpoint.test.sh
tests/fm-wake-queue.test.sh
tests/fm-subagent-pretool-check.test.sh
tests/fm-claude-stop-autoarm.test.sh
tests/fm-turnend-guard.test.sh
```

## Supervision host

This pre-flip evidence supports [supervision-host.md](../supervision-host.md)'s Claude engine, away-wake path, and failure direction; its no-file baseline describes the earlier opt-in release, not the current Claude default.
It was measured on 2026-09-23 on macOS 26.6.2 arm64 with Claude Code 2.1.281 as both primary and engine (model `sonnet`), Pi 0.87.0 workers on `openai-codex/gpt-5.6-sol`, and Herdr 0.9.0, in disposable lab homes on private tmux sockets and named Herdr lab sessions.

The opt-in live guard refreshes the engine evidence:

```text
$ FM_SUPERVISION_HOST_LIVE_E2E=1 tests/fm-supervision-host-live-e2e.test.sh
# first turn: handled	turn=host-66707-1790213279.1	rc=0	reports=1
# second turn: handled	turn=host-66707-1790213279.2	rc=0	reports=1
ok - supervision host live (2.1.281 (Claude Code)): a real engine handles and resumes away wakes under the branch contract without waking main
```

A real Claude primary with the host on supervised real Pi workers on a disposable repository through attended work and three away windows:

| Case | Observed |
| --- | --- |
| Attended close | reached main unchanged; main landed and cleaned up the work |
| Away decision the words pre-answered | the engine answered it with the captain's answer and reported it as `per your away instructions:`; main stayed parked |
| Away steer the words named | the engine steered the worker, which acknowledged it |
| Worker stopped mid-task, words asking to recover it | the engine told it to continue and confirmed it busy again before reporting |
| Host `SIGKILL` while parked | the auto-arm restarted the host at once; the new host stopped the killed host's arm and watcher by recorded identity, one watcher remained, and the next wake resumed the same engine conversation |
| Main steer while the engine held that task's lease | `fm-send.sh` exited 6 with `task ... is leased to the branch supervision actor ... retry after that actor releases it`; the lease released when the turn ended 22 seconds later |
| Captain return during an engine turn | the host handed the finished turn's outcome to main as `supervision-host: outcome 10 for fmhc-notes-stats [captain]: ...` |

Claude's `--output-format json` reports `total_cost_usd` as the resumed conversation's running total, including across a host restart, while its usage fields are per turn.
Five consecutive turns of one conversation, a host restart between the second and third, reported totals of 0.2093, 0.3441, 0.4234, 0.4870, and 0.5408 with per-turn `cache_read_input_tokens` of 423687, 359255, 245302, 174613, and 185598.
Each handled away wake cost between $0.05 and $0.21 on `sonnet`.

Before the Claude default-on flip, without `config/supervision-host`, the same live sessions and guards ran on the tree before the host (`ac2ed3b2`) and with it, with identical results:

| Check | Before | After |
| --- | --- | --- |
| Claude primary: dispatch, worker done, Stop-hook rewake, landing, cleanup | ok | ok |
| `FM_CLAUDE_LIVE_E2E=1 tests/fm-claude-stop-autoarm-live-e2e.test.sh` | ok | ok |

Deterministic entry points:

```sh
tests/fm-supervision-host.test.sh
tests/fm-claude-stop-autoarm.test.sh
tests/fm-afk-launch.test.sh
tests/fm-supervision-instructions.test.sh
tests/fm-watch-arm.test.sh
```


### Non-Pi primaries

This supports the per-primary routing in [supervision-host.md](../supervision-host.md): with `config/supervision-host`, the Codex and omp arm owners run the host with the Claude engine, and without it nothing changes.
It was measured on 2026-09-24 on macOS 26.6.2 arm64 with Claude Code 2.1.281 as the engine (`sonnet`), codex-cli 0.155.1 and Claude Code 2.1.281 as primaries, and Pi 0.87.0 workers on `openai-codex/gpt-5.6-sol`, in disposable lab homes on private tmux sockets.
omp is not installed on the measuring machine, so its routing rests on `tests/fm-omp-harness.test.sh` alone.

Each primary supervised the same session: an attended worker it landed itself, three gated workers, and an away window whose words pre-answered a keyed decision, named a steer, asked for a stopped worker to be told to continue, and ordered a queued item dispatched once another finished.
The lab opened the gates, interrupted a worker mid-turn, tried a main-actor steer on a task the engine held, let the park reach its boundary under shortened bounds, and returned while an engine turn was in flight.

| Case | Observed |
| --- | --- |
| Away entry | every primary wrote the away record and started no daemon; Codex's checkpoint reported its raised bound under `FM_CODEX_WATCH_CHECKPOINT_AWAY=900` (bound 900, limit 2130) |
| Decision the words pre-answered | the engine answered it and reported `per your away instructions:`; main stayed parked |
| Steer the words named | the engine delivered it, and the finished work carries it |
| Worker stopped mid-task | on Codex, the engine told it to continue and confirmed it working again |
| Main steer during an engine turn | `fm-send.sh` exited 6 with `task ... is leased to the branch supervision actor ... retry after that actor releases it` |
| Dispatch the words ordered with no override | the worker launched on the primary's own runtime (`codex`, `claude`) |
| Boundary | main drained, acknowledged, and re-parked on every primary |
| Return during an engine turn | the finished turn's outcome reached main: Codex through the host's hand-back line, Claude through both the hand-back line and queued check wake |
| Malformed engine result (Claude) | handed back as Stop-hook feedback that kept the `supervision-host:` line and named itself not a return |
| A wake that lands between main's drain and its acknowledgement | main's acknowledgement claims only rows at or below its cutoff, so the away session can still take a later row; `tests/fm-wake-queue.test.sh` pins this, and no live run reached that window after the change |

Engine turns cost $0.06 to $0.79 each; whole away windows cost $0.66 (Claude) and $3.76 (Codex, two windows).

Without `config/supervision-host`, attended and away sessions on Codex primaries ran identically on the tree before this change (`9284978f`) and with it: the attended worker landed and was cleaned up, `/afk` started the daemon, the away finish was delivered, the return brief rendered, and nothing landed.
The live guards gave the same results in both trees:

| Guard | Before | After |
| --- | --- | --- |
| `FM_CLAUDE_LIVE_E2E=1 tests/fm-claude-stop-autoarm-live-e2e.test.sh` | ok | ok |
| `FM_SUPERVISION_HOST_LIVE_E2E=1 tests/fm-supervision-host-live-e2e.test.sh` | ok | ok |
| `FM_CODEX_LIVE_E2E=1 tests/fm-codex-continuity-live-e2e.test.sh` | ok | ok |

Deterministic entry points:

```sh
tests/fm-supervision-host.test.sh
tests/fm-wake-queue.test.sh
tests/fm-omp-harness.test.sh
tests/fm-watch-checkpoint.test.sh
tests/fm-supervision-instructions.test.sh
tests/fm-afk-launch.test.sh
```

### Dialog mirror writers

This supports [The dialog mirror](../supervision-host.md#the-dialog-mirror): the tracked Claude registrations record the captain's prompt and main's reply, and Claude's Stop-hook rewake is not recorded as the captain's words.
It was measured on 2026-09-25 on macOS 26.5.2 arm64 with Claude Code 2.1.282 (`haiku`) in a disposable lab primary on a private tmux socket.

```text
$ FM_HOST_MIRROR_LIVE_E2E=1 tests/fm-host-mirror-live-e2e.test.sh
ok - claude 2.1.282 (Claude Code): a turn the harness started itself was not mirrored as the captain's words
ok - claude 2.1.282 (Claude Code): the tracked registrations mirrored the captain prompt and main reply
```

On 2026-10-07, the Claude path passed again on Linux 7.0.0-34-generic x86_64 with Claude Code 2.1.293 (`haiku`) and a managed policy that displayed `auto mode on` at its idle composer.
The guard ran in its private tmux socket and required both an idle verdict from the Claude-scoped rendered busy-state check and an empty composer before submitting its prompt.

```text
$ FM_HOST_MIRROR_LIVE_E2E=1 FM_HOST_MIRROR_LIVE_HARNESSES=claude bash tests/fm-host-mirror-live-e2e.test.sh
ok - claude 2.1.293 (Claude Code): a turn the harness started itself was not mirrored as the captain's words
ok - claude 2.1.293 (Claude Code): the tracked registrations mirrored the captain prompt and main reply
ok - host mirror live: 1 harness(es) proved their writers
```

The runs above exercised these payload fields:

| Primary | Captain text | Main text |
| --- | --- | --- |
| Claude | `UserPromptSubmit` `.prompt` | `Stop` `.last_assistant_message` |

Deterministic entry point:

```sh
tests/fm-host-mirror.test.sh
```

### Attended posture

This supports [Postures](../supervision-host.md#postures) and [Captain outcomes](../supervision-host.md#captain-outcomes): on a Claude primary the attended engine keeps routine outcomes off main, a captain outcome reaches main once and waits in the drain until acknowledged, a fresh captain outcome is never hidden behind a routine backlog, and the first drain after a return does not replay the away window.
It was measured on 2026-09-25 on macOS arm64 with Claude Code 2.1.283 as primary and engine (`sonnet`) and Pi 0.82.0 workers on `openai-codex/gpt-5.6-sol`, in a disposable lab home on a private tmux socket.
The routine backlog and most of the away window's rows were appended to the store through `bin/fm-branch-outcome.sh append` to reach the shape of a real long window; the engine recorded the rest, including every captain outcome that woke main.

| Case | Observed |
| --- | --- |
| Routine outcome | `handled ... posture=attended`, no host exit, the host kept its pid, and main's pane was byte-identical before and after |
| Captain outcome (a finished local-only worker) | `to-main branch-outcome: ... (store rows 3)`; main drained `BRANCH OUTCOMES`, landed the branch, and ran `mark-processed --through 3` |
| Twelve waiting routine rows, then a fresh captain outcome | main's one drain printed `[seq 16]` first, then the four newest routine rows and `(8 earlier routine outcome(s) not shown; bin/fm-branch-outcome.sh list keeps them)` |
| Return after an away window of 130 outcomes (123 routine, 7 captain over two tasks) | the first drain printed one line per task (`[seq 146, newest of 4 for this task]`, `[seq 147, newest of 3 for this task]`) and no routine rows; main processed through 147 in its return turn |

Counted on a copy of that window's store, draining as main until the section is empty and running each printed acknowledgement, the drain before this change took 21 drains and 46,439 bytes of section text, and this one takes 1 drain (742 bytes after the return's drain advanced the read cursor).

```text
$ FM_SUPERVISION_HOST_LIVE_E2E=1 tests/fm-supervision-host-live-e2e.test.sh
# first turn: handled	turn=host-85573-1790386456.1	posture=away	rc=0
# second turn: handled	turn=host-85573-1790386456.2	posture=away	rc=0
ok - supervision host live (2.1.283 (Claude Code)): a real engine handles and resumes away wakes under the branch contract without waking main
```

Deterministic entry points:

```sh
tests/fm-supervision-host.test.sh
tests/fm-afk-return.test.sh
tests/fm-branch-supervision.test.sh
```

## Wedge-alarm channels

The two real notification channels were bounded manually on 2026-07-10 on macOS 26.5.2 with Herdr 0.7.3.
Automated suites never execute these real notification commands.

Argv-safe Notification Center command:

```sh
/usr/bin/osascript \
  -e 'on run argv' \
  -e 'display notification (item 1 of argv) with title "FIRSTMATE TEST - IGNORE" sound name "Basso"' \
  -e 'end run' \
  'FIRSTMATE TEST - IGNORE (wedge-alarm channel verification)'
```

Observed output: no stdout, exit 0, and one banner with the supplied body.

Herdr command:

```sh
herdr notification show 'FIRSTMATE TEST - IGNORE' \
  --body 'FIRSTMATE TEST - IGNORE (wedge-alarm channel verification)' \
  --sound request
```

Observed output:

```json
{"id":"cli:notification:show","result":{"reason":"shown","shown":true,"type":"notification_show"}}
```

The safe command-channel contract is covered without a notification by `tests/fm-daemon.test.sh`: the summary reaches both `$1` and stdin, every channel is process-group bounded, and a failed channel falls through.
