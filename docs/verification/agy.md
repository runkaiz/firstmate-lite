# Verification: Antigravity CLI

Local user and workspace paths in the retained evidence are normalized for public distribution.

Active empirical facts for firstmate's agy adapter.
The skill tree rooted at [`.agents/skills/harness-adapters/SKILL.md`](../../.agents/skills/harness-adapters/SKILL.md) owns the operating facts through [`references/harness/agy.md`](../../.agents/skills/harness-adapters/references/harness/agy.md); this record owns how they were established and what is still unproven.

## Worker subject

| Field | Value |
|---|---|
| Version | `agy 1.2.0`; the send-confirmation timing below was re-measured on `agy 1.2.1` (2026-09-12) |
| Verified | 2026-09-10 |
| Binary | `/home/user/.local/bin/agy`, an ELF 64-bit Go-compiled single executable |
| Platform | Linux x64 (Arch, kernel 7.2.3) |
| Backend | Herdr, in an isolated non-`default` lab session (`fm-lab-firstmate-agy-ad-*` via `bin/fm-herdr-lab.sh`); the live `default` session was unchanged throughout |

Every command below ran inside the disposable firstmate task worktree or the named Herdr lab session.
No captain fleet state was touched.

## Detection: ancestry only, no marker

```
$ agy --version
1.2.0
```

A live TUI's `/proc/<pid>/environ` carries no `AGY_*` or `ANTIGRAVITY_*` variable.
It does carry `AGENT=1` and `CLAUDECODE=1`, both inherited from the launching environment, so neither is an agy identity and neither is promoted to a marker.
Herdr's `pane process-info` for the same pane reports the foreground process as `name=agy` with `argv=["agy", ...]`, and `ps -o comm=` reports `agy`.
This worker probe established the exact `agy` identity; the [primary verification](#primary-startup-and-supervision) records the additional executable name.
The spawn clears `CLAUDECODE`, `PI_CODING_AGENT`, `GROK_AGENT`, and `FM_PI_HARNESS` at the launch boundary.
`tests/fm-agy-harness.test.sh` pins exact executable-name matching, rejects unrelated names containing the fragment, and verifies that a structural agy ancestor outranks an inherited `CLAUDECODE` even without launch-boundary clearing.

## Launch: positional prompt-interactive with auto-submit

```
$ agy --prompt-interactive "Reply with exactly AGY_LIVE_PROBE_OK and nothing else" --model gemini-3.8-flash-low --effort low --dangerously-skip-permissions
```

The brief submitted itself with no extra Enter, the turn ran, and the reply rendered in the pane.
A second launch into the same directory answered a fresh prompt the same way, so the shape is repeatable, not a first-run accident.
The footer rendered `Gemini 3.8 Flash · low`, proving both flags were accepted together.

## Trust dialog: pre-registered before launch, gated on a busy turn as the backstop

A first launch in a fresh worktree shows this dialog:

```
Accessing workspace:

/tmp/firstmate-verification/agy-probe-tmp

Do you trust the contents of this project?

Antigravity CLI requires permission to read, edit, and execute files here.

> Yes, I trust this folder
  No, exit
```
`agy --help` (1.2.0) lists no trust flag or pre-registration command, but agy honours a `trustedWorkspaces` entry written to `~/.gemini/antigravity-cli/settings.json` ahead of launch.
Verified under a throwaway `HOME` holding a copy of `~/.gemini` (the real settings file was never written): a folder appended to that array by hand launched `--prompt-interactive` straight into its turn and rendered the reply with no dialog, while an unregistered sibling folder launched the same way parked on the dialog.
agy compares the pane's logical working directory, not its resolved path: a symlinked cwd whose real path alone was registered still parked on the dialog, so `bin/fm-agy-trust.sh` records both the logical path and its resolved form when they differ.
`bin/fm-spawn.sh` runs that helper before launch at the same point it pre-registers claude trust; the helper applies the same structural scope test (a linked worktree of the spawning project, never a primary checkout, a subdirectory, a plain directory, or the home directory), preserves every other key in the store, and writes atomically with a fingerprint check.
A failed registration is a stderr warning rather than a refusal, because agy's dialog preselects the safe answer and the gate below can answer it.
Two supervised Herdr runs in treehouse worktrees completed file-writing turns while the dialog was still unanswered at observation time (worker file and `done:` status line both verified on disk before Enter was ever sent to those panes).
Isolated runs in untrusted `/tmp` directories never reached the workspace until Enter: the turn spun through exploratory tool calls in agy's own scratch directory instead, and only the queued prompt ran after the answer.
One run left unanswered for several minutes wrote its file to agy's scratch directory instead of the workspace once finally answered.
The mechanism behind the difference was not established; path, backend, and latency were all varied across runs without isolating a single cause.
The spawn therefore does not depend on it: after pre-registration, `bin/fm-spawn.sh` runs a post-launch readiness gate (`agy_wait_for_working`) in the rovo/kimi launch-then-confirm shape as the backstop.
It polls the pane capture, answers the dialog with a single Enter the first time the `Do you trust the contents of this project?` text renders, and reports success only once `fm_busy_classify` returns a busy verdict for the pane (Herdr's native `working` status or the pinned `esc to cancel` status row).
Because Herdr's native `working` verdict is known to coexist with an unanswered dialog, the gate is strict about order: a busy verdict counts as ready only when the worktree was pre-registered before launch or the dialog has already been seen and answered; on an unregistered path it keeps polling for the dialog instead of accepting the early busy verdict.
When the brief cannot be confirmed to run within the window (an answered dialog never turns busy, a pre-trusted pane never turns busy, or an unregistered pane never shows the dialog), the spawn fails, records `failed:` in the task status, and closes the endpoint so no orphan worker survives outside task control.
`tests/fm-agy-harness.test.sh` covers the helper's registration and scope refusals against a throwaway store, and drives a fake pane whose dialog decision reads the store the spawn just wrote: the pre-trusted launch with no dialog, a dialog that renders anyway answered exactly once, the premature busy verdict on an unregistered path waiting for the dialog, and both fail-and-close paths.

## Model and effort

```
$ agy models
Fetching available models...
gemini-3.8-flash-high	Gemini 3.8 Flash (High)
gemini-3.8-flash-medium	Gemini 3.8 Flash (Medium)
gemini-3.8-flash-low	Gemini 3.8 Flash (Low)
...
```

`agy --help` documents `--effort` as `low|medium|high` and `--model` as the model for the session.
The bare `gemini-3.8-flash` id from this home's previous config is not listed; only the suffixed `-high`, `-medium`, and `-low` variants are.
`bin/fm-spawn.sh`'s `agy_model_validate` refuses a requested id a reachable `agy models` listing omits, and launches unvalidated with a stderr notice when the listing is unreachable.
The listing is a remote fetch (`Fetching available models...`), so the probe runs with stdin detached under the shared hard bound from `bin/fm-timeout-lib.sh` (15 seconds by default, `FM_AGY_MODELS_TIMEOUT`; a non-positive or non-numeric value clamps back to that default, because a non-positive bound is not a bound); a stalled fetch or a sign-in prompt is cut off and falls through to the unvalidated launch instead of blocking the spawn before any pane exists.
Print mode (`agy -p "Reply with exactly: AGY_PRINT_PROBE_OK" --model gemini-3.8-flash-low`) returned the exact reply with exit 0 in about 8 seconds, proving the credential path without a pane.

## Busy state: the pinned status row, unknown on absence

Mid-turn the pane rendered the status row and a spinner line at once:

```
⣯  Generating...
└ Tip: When reviewing a file edit, press f to see the full diff.
...
esc to cancel                                                           Gemini 3.8 Flash · low
```

The completed turn showed the reply, then the idle composer:

```
>
──────────────────────────────────────────────────────────────────────────────
? for shortcuts                                                         Gemini 3.8 Flash · low
```

`fm_busy_agy_tail_busy` and the delivery guard in `bin/fm-composer-lib.sh` match the `esc to cancel` token alone: the TUI pins that status row to the bottom of the pane for the whole turn, and the idle row replaces it with `? for shortcuts`.
The `Generating...` spinner word is deliberately not a signal: it is a free-floating output line, so ordinary worker output such as `Generating report...` would otherwise classify an idle worker as busy or acknowledge a submit that did not land.
No busy phase without the status row was observed live; every captured mid-turn frame carried it.
`fm_busy_classify` reports `unknown agy-regex` when the token is absent, because a long turn can scroll the marker out of the captured tail.
The signature is hardcoded with no environment override, so a stray variable can never change worker-state classification.
Herdr's own registry agreed throughout: `agent get` reported `agent_status=working` mid-turn and `idle` after, so on Herdr the native verdict carries busy with no new code.

## Interrupt and exit

A single `Escape` sent mid-turn through `herdr pane send-keys` cancelled it and printed this row, with the composer back at idle and no repolluted text:

```
  ⎿  Interrupted · What should Antigravity CLI do instead?
```

Sending `/quit` plus Enter exited the process; the pane closed under the `exec` launch, and Herdr reported the pane gone.
`bin/fm-control-lib.sh` records `Escape` once, no clear key, no ack source, and `/quit` for agy.

## Backend liveness: Herdr recognizes agy, tmux names it

```
$ herdr agent get w2:p1 --session fm-lab-firstmate-agy-ad-1599574-8823
{"result":{"agent":{"agent":"agy","agent_status":"idle",...,"agent_session":{"agent":"agy","kind":"id","source":"herdr:antigravity_cli",...}}}}
```

Herdr tracks agy natively (`antigravity-cli` integration, detected as `agent=agy`), so `fm_backend_herdr_pane_agent_state` returns `live` for every registered agy status and no exit-detection hardening was needed.
The tmux adapter classifies the anchored process name `agy` as `agent` through the shared name vocabulary in `bin/fm-agent-process-lib.sh`, the muse/omp precedent for short bare-word names.
This worker verification predates the primary session-lock integration below.

## Composer: unknown by design

Byte-level capture of the idle pane shows a bare unstyled `>` between two full-width `─` rules, with an unstyled `? for shortcuts` cell and a dim (`SGR 2`) model cell in the status row below.
The shared classifier reads that bare `>` as `unknown` under the dead-shell rule, never `empty`.
Steering still confirms delivery: the Herdr submit core leads with the native `idle`-to-`working` transition, which agy performs, and the delivery footer regex covers the tmux path.
agy renders the busy footer late for that confirm loop - about 1.5 s after Enter for a short steer and 4-5 s for a realistic longer brief, measured live on `agy 1.2.1` (2026-09-12) against the shared budget's 3 x 0.4 s - so `bin/fm-send.sh` gives agy typed targets a longer default submit-confirm budget (20 retries, about 8 s at the default cadence); an explicit `FM_SEND_RETRIES` still wins and every other harness keeps the shared 3-retry default.
`tests/fm-send-agy-confirm.test.sh` pins the raised default and `tests/fm-agy-harness.test.sh` pins the Herdr transition path.
This is the cursor precedent, not a gap to patch in shared code.

## Supervised task: spawn, steer, relaunch, and exit through the new path

A trivial scout ran end to end through `bin/fm-spawn.sh --harness agy` against the same isolated lab session: `spawned agy-e2e1 harness=agy kind=scout` with a treehouse-provisioned worktree, `--model gemini-3.8-flash-low`, and `--effort low` all recorded in task metadata.
The worker wrote its worktree file and appended `done: agy e2e turn complete` to its status file, which lives outside the worktree, proving prompt processing, tool execution, outside-workspace file access, and a new completion event.
Durable steering held: a `bin/fm-send.sh` message landed in the task inbox, the worker appended the steered lines to both files, and its inbox record moved to `handled/`.
Same-copy relaunch held: `bin/fm-control.sh relaunch --note` replaced the worker in place on the identical worktree, model, and effort, the replacement verified both prior lines intact and appended `relaunched: done`.
Exit held: `bin/fm-control.sh exit` stopped the worker, the registry returned `agent_not_found`, and the pane remained a lone shell in the worktree with all work intact.
No automatic quota failover was exercised or claimed; every handoff above was an explicit supervised relaunch.

## What is still unproven

The unauthenticated failure mode was never observed; this host's agy runs signed in, so any auth prompt is a fail-loud credential blocker, not a handled dialog.
No slash-skill invocation form was verified, so skill invocation stays natural language.
`--continue` and `--conversation` resume were never exercised; recovery uses deterministic relaunch from the brief on disk.
Primary evidence is recorded separately below.

## Refreshing this record

Run the portable suite and the live guard after any agy upgrade, because the process name, marker set, trust dialog text, and rendered busy/interrupt text are all vendor-controlled surfaces that the spawn gate and the busy fallback match verbatim:

```
bin/fm-test-run.sh tests/fm-agy-harness.test.sh
FM_AGY_SIGNALS_LIVE=1 bin/fm-test-run.sh tests/fm-agy-signals-live-e2e.test.sh
```

## Primary startup and supervision

Live verification completed at `2026-12-02T21:05:29+00:00` with Antigravity CLI 1.5.21 on Linux against product revision `e0e399425f25709404e519a157a211bff9fdab24`.
The supplied live results came from a private tmux server with a read-only Git export into a fresh plain lab home, separate from the running Firstmate home and gate worktree.
The launcher execs `antigravity`; the CLI name on PATH remains `agy`.
`bin/fm-harness.sh ancestry <pane-pid>` returned `comm agy`, and the startup and completion records named the same pane process.
A portable lock test also confirmed that a concurrent session is refused and that a fresh manual lock with no native startup hook is refused.

To reproduce startup, shell-backgrounding denial, Stop recovery, and worker acknowledgement, run the credentialed guard from a standalone export of that revision with agy already authenticated:

```sh
lab=$(mktemp -d)
git archive e0e399425f25709404e519a157a211bff9fdab24 | tar -x -C "$lab"
cd "$lab"
FM_AGY_PRIMARY_LIVE=1 bash bin/fm-test-run.sh tests/fm-agy-signals-live-e2e.test.sh
```

The guard owns its disposable tmux server, home, CLI profile, and cleanup; remove the export after verification.
Keep the active gate's scope checks enabled; its worktree is deliberately ineligible for primary startup.
The guard launched an interactive session in the lab with `agy --effort low --dangerously-skip-permissions --prompt-interactive <probe>`.
It ran the first prompt with the injected digest, including `Mode: Antigravity CLI background checkpoint.`.
A shell-backgrounded checkpoint was rejected with `[watcher-background]`, and the normal Stop event recovered from a missing watcher.
The model started the checkpoint as a tracked background command and returned to its idle composer.
A lab worker status append caused the checkpoint to close with a `signal:` and started an agy turn without further terminal input.
The model drained the wake, reported the status contents, and ran the acknowledgement.

```text
ok - agy 1.5.21 native SessionStart owns the isolated home
ok - agy 1.5.21 injected the startup protocol, denied shell backgrounding, and restored supervision through Stop
ok - agy 1.5.21 woke from an idle background checkpoint and acknowledged the worker signal
```

A quiet checkpoint launched with `WaitMsBeforeAsync: 1000` and `NotificationTimeoutSeconds: 300` also woke the idle session on exit 124 with `checkpoint: no actionable wake within 180s`.
In a separate home, `bin/fm-start.sh agy` acquired that home's lock with a regular `.agents/hooks.json` file, and the `define_subagent` probe returned `tool call denied by pre-tool hook: Use Firstmate dispatch for project work so it has a durable task record.`
With the same registration symlinked instead, agy reported `loaded 0 named hooks from 0 hooks.json file(s)`.

For the supplemental delegation and timeout probes, launch `bin/fm-start.sh agy --effort low --dangerously-skip-permissions` in a separate disposable plain home with an isolated CLI profile, the regular hook file, and a tracked lab worker.
Request one `define_subagent` call and record the hook denial before execution.
For Stop recovery, end a turn without a watcher, then follow the `TURN WOULD END BLIND` continuation by draining and starting the checkpoint.
Run the checkpoint through agy's native `run_command` interface with these arguments:

```json
{"CommandLine":"bin/fm-watch-checkpoint.sh --seconds 180","WaitMsBeforeAsync":1000,"NotificationTimeoutSeconds":300,"IsDaemon":false}
```

For a worker wake, append the completion from a separate lab worker while the primary is idle, with `FM_HOME` explicitly addressing the disposable home and `demo` registered as the lab worker:

```sh
printf '%s\n' 'done: AGY_FINAL_WORKER_COMPLETE' >> "$FM_HOME/state/demo.status"
```

The guard uses the same status path with its own completion marker.
For a quiet timeout, leave the checkpoint undisturbed for 180 seconds and observe the completion notification without terminal input.
Here, a quiet checkpoint means an attended wait with no actionable wake; it does not enter `/quiet` mode.

Observed live results for that revision:

| Scenario | Observed result |
|---|---|
| Startup | `comm agy`; lock and startup completion record matched the real pane PID; model reported `Mode: Antigravity CLI background checkpoint.` |
| PreToolUse | Shell backgrounding denied with `[watcher-background]`; `define_subagent` denied with `Use Firstmate dispatch for project work so it has a durable task record.` |
| Stop recovery | `TURN WOULD END BLIND` continuation drained and started a tracked checkpoint; primary returned idle while the watcher held the lock |
| Worker wake | Worker appended `done: AGY_FINAL_WORKER_COMPLETE`; watcher logged `signal`; agy reported it without further input and acknowledged it out of the durable queue |
| Quiet checkpoint timeout | After 180 seconds, agy reported exit 124 and `checkpoint: no actionable wake within 180s` without further input; watcher lock released |

The two separately recorded live scenarios also passed: real-harness detection, and away/quiet entry plus direct daemon refusal with persisted state preserved.
The live test covers a fresh interactive session and the attended watcher.
Native resume and compaction are unproven, as are remote or headless primaries and non-tmux primary sessions.
Away/quiet supervision is unsupported on an agy primary, as specified by the [agy supervision protocol](../supervision-protocols/agy.md), and no supervision-host integration is verified.
The portable `tests/fm-agy-harness.test.sh` exercises refusal through the entry, quiet-check, and daemon executables.
The worker verification above remains scoped to its recorded worker versions.
