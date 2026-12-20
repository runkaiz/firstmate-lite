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
The spawn clears `CLAUDECODE`, `PI_CODING_AGENT`, and `GROK_AGENT` at the launch boundary.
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
The spawn therefore does not depend on it: after pre-registration, `bin/fm-spawn.sh` runs a post-launch readiness gate (`agy_wait_for_working`) as the backstop.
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
On that capture Herdr's own registry agreed throughout: `agent get` reported `agent_status=working` mid-turn and `idle` after, so on Herdr the native verdict carries busy with no new code.
agy 1.6.1 no longer agrees, as recorded below, so the rendered row remains the fallback whenever Herdr reads `idle`.

### Background steps and the task panel

Verified 2026-12-20 on agy 1.6.1 and Herdr 0.9.5, Linux, in an isolated `bin/fm-herdr-lab.sh` session.
The worker ran `agy --prompt-interactive '<five sequential shell steps, four of them sleep 25>' --dangerously-skip-permissions`, received the doorbell-shaped line `: Firstmate instruction waiting: probe queued message` through `herdr pane send-text` and `send-keys enter` mid-turn, and was captured every 12 seconds with `herdr pane read --source visible` and `herdr agent get`.
agy ran each long step as a background task: between steps it ended its turn, the status row read `? for shortcuts`, and a task panel sat between the labelled closing rule and a plain rule:

```
>
───────────────────────────────────────────────────────────────────────────────────────────────────────────── ctx 4% ──
  ● [13:23:15] sleep 25; echo two running
───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
? for shortcuts            auto · Gemini Neon · xhigh · ▆ 72%(6d) · 1 task(s) · /tasks · AI: 480 (/credits to add more)
```

Each frame, classified with `fm_busy_agy_tail_busy`, `fm_busy_agy_tail_background`, and `bin/fm-context-use.sh` against a fake Herdr screen holding the capture, read:

```
busy-before-queue  herdr=idle    busy=yes background=no  ctx=4%  status=esc to cancel
busy-typed         herdr=working busy=yes background=yes ctx=4%  status=esc to cancel
busy-queued-1      herdr=working busy=yes background=yes ctx=4%  status=esc to cancel
busy-queued-2      herdr=idle    busy=yes background=no  ctx=4%  status=esc to cancel
busy-queued-3      herdr=idle    busy=no  background=yes ctx=4%  status=? for shortcuts
busy-queued-4      herdr=idle    busy=yes background=no  ctx=4%  status=esc to cancel
busy-queued-5      herdr=working busy=yes background=yes ctx=4%  status=esc to cancel
busy-queued-6      herdr=idle    busy=no  background=yes ctx=4%  status=? for shortcuts
idle-after         herdr=idle    busy=no  background=yes ctx=4%  status=? for shortcuts
```

Herdr read `idle` in three frames that showed `esc to cancel`, so a native `idle` never proves an agy worker idle.
Every frame showed foreground or background activity, so the context probe can read throughout.
The watcher uses that background evidence to defer an idle-pane escalation while the background step runs.
The task-panel `running` row is background-step evidence, not a foreground turn: the doorbell submitted mid-turn did not queue, and agy acknowledged it inside the running turn.
The `Press up to edit queued messages` status row and the line-leading `<glyph> N/M steps ·` progress row that replace `esc to cancel` while messages queue, and the `▸ : Firstmate instruction waiting...` row that lists a queued doorbell, come from a live report on agy 1.5.x and did not render on 1.6.1.
`fm_busy_agy_tail_busy` recognizes the queue hint in the status footer and a `✻` or `∙` progress row adjacent to the composer.
The steering ladder gives a busy pane showing the queued doorbell the wider budget before a stuck-busy wake.
[`tests/fm-agy-harness.test.sh`](../../tests/fm-agy-harness.test.sh) pins each busy signal surviving the loss of the others and the task-panel row, [`tests/fm-context-use.test.sh`](../../tests/fm-context-use.test.sh) pins the reading with a task panel and with the queued-message rows at wide and narrow widths, and [`tests/fm-task-inbox.test.sh`](../../tests/fm-task-inbox.test.sh) pins the longer steering budget while a busy pane shows the doorbell queued.

## Interrupt and exit

A single `Escape` sent mid-turn through `herdr pane send-keys` cancelled it and printed this row, with the composer back at idle and no repolluted text:

```
  ⎿  Interrupted · What should Antigravity CLI do instead?
```

Sending `/quit` plus Enter exited the process; the pane closed under the `exec` launch, and Herdr reported the pane gone.
`bin/fm-control-lib.sh` records `Escape` once, no clear key, no ack source, and `/quit` for agy.

## Backend liveness: Herdr recognizes agy

```
$ herdr agent get w2:p1 --session fm-lab-firstmate-agy-ad-1599574-8823
{"result":{"agent":{"agent":"agy","agent_status":"idle",...,"agent_session":{"agent":"agy","kind":"id","source":"herdr:antigravity_cli",...}}}}
```

Herdr tracks agy natively (`antigravity-cli` integration, detected as `agent=agy`), so `fm_backend_herdr_pane_agent_state` returns `live` for every registered agy status and no exit-detection hardening was needed.
The shared name vocabulary in `bin/fm-agent-process-lib.sh` classifies the anchored process name `agy` as `agent`.
This worker verification predates the primary session-lock integration below.

## Composer: a separated `>` composer proven by live identity

Verified 2026-12-12 on agy 1.5.30, Linux, tmux 3.8, launched as `agy --model gemini-3.8-flash-high` in a trusted directory on a private tmux socket.
The idle pane draws a `>` row between two full-width `─` rules, with the status row below the closing rule.
A fresh session fills the `>` row with a placeholder in palette index 8; after a turn the row is a bare `>`.
`tmux capture-pane -e` records the placeholder as SGR `90`, and a live Herdr worker pane read (`herdr pane read <pane> --source visible --format ansi`) serializes the same cell as `38;5;8`:

```
tmux:  ^[[94m>^[[39m ^[[90mAuto mode: edits & safe commands auto-approved (shift+tab to cycle)^[[39m
herdr: ^[[0m^[[38;5;12m>^[[0m ^[[0m^[[38;5;8mAuto mode: edits & safe commands auto-approved (shift+tab to cycle)^[[0m
```

Typed text renders in the default foreground (`^[[94m>^[[39m hello draft`), and during a turn the `>` row stays drawn while the status row reads `esc to cancel`.
On `/quit` the shell prints its prompt in place of the status row and leaves the stale rules and `>` on screen.
The tmux foreground process is `antigravity`, and Herdr reports `agent: "agy"`.

`fm_composer_strip_ghost` treats palette index 8 in both spellings as ghost text, and the shared classifier reads the pair as `empty` only behind a live agy identity reporting idle or done (Herdr `agent get`), as `pending` with typed text, and as `unknown` otherwise.
The `>` is still a shell glyph, so the dead-shell rule holds: the same screen with no agy process behind it reads `unknown`.
The since-removed tmux adapter on that live pane, before and after the change:

```
before: identity='' state=unknown                    # idle agy, the reported exit refusal
after:  identity=$'agy\tidle' state=empty            # idle, placeholder shown
after:  identity=$'agy\tidle' state=pending          # `typed draft` in the composer
after:  identity=$'agy\tworking' state=unknown       # turn running
after:  identity='' state=unknown                    # shell left under the stale rules after /quit
```

`FM_HOME=<scratch home> bin/fm-control.sh <id> exit` against an idle agy in a shell pane printed `stopped <id> harness=agy backend=tmux ...` and left the shell running.
An exit sent while a turn ran still refused: the composer was read straight after the interrupt, while agy still reported a running turn, so a busy-time exit stays a separate timing gap.
`tests/fm-composer-lib.test.sh` and `tests/fm-composer-ghost.test.sh` pin the shapes; on 2026-12-12 the tmux-hosted live guard, since retired with the tmux backend, re-proved them against agy 1.5.30:

```
$ FM_AGY_SIGNALS_LIVE=1 bin/fm-test-run.sh tests/fm-agy-signals-live-e2e.test.sh
ok - the real agy busy footer matches fm_busy_agy_tail_busy in flight
ok - the real agy worker processed its launch prompt
ok - the real idle agy composer is proven empty (composer empty)
ok - a real draft in the agy composer is pending (composer pending)
ok - the cleared agy composer is proven empty again (composer empty)
ok - a busy agy turn is never a proven-empty composer
ok - a single Escape cancels the real agy turn
ok - /quit stops the real agy process
ok - the stale agy composer left over a dead shell (composer unknown)
```

The `/quit` check now also waits out the `antigravity` process name; before, it matched only `agy` and passed before 1.5.30 had exited.
During a turn a cleared composer is `unknown`, while typed input remains `pending`; steering confirms delivery through the Herdr submit core's native `idle`-to-`working` transition, which agy performs.
agy renders the busy footer late for that confirm loop - about 1.5 s after Enter for a short steer and 4-5 s for a realistic longer brief, measured live on `agy 1.2.1` (2026-09-12) against the shared budget's 3 x 0.4 s - so `bin/fm-send.sh` gives agy typed targets a longer default submit-confirm budget (20 retries, about 8 s at the default cadence); an explicit `FM_SEND_RETRIES` still wins and every other harness keeps the shared 3-retry default.
`tests/fm-send-agy-confirm.test.sh` pins the raised default and `tests/fm-agy-harness.test.sh` pins the Herdr transition path.

### Labelled closing rule and hint footer

Verified 2026-12-17 on agy 1.5.32, Linux, tmux 3.8, launched as `agy --model gemini-3.8-flash-low` in a trusted scratch directory on a private tmux socket (`tmux -L <socket> capture-pane -p -e`).
The closing rule now carries a right-aligned context label, and after an Escape a hint row sits above the status row:

```
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
>
────────────────────────────────────────────────────────────────────────────────────────────────────────────── ctx 3% ──
  press esc again to browse or rewind
? for shortcuts                                  auto · Gemini 4 Neon · high · ▁ 1%(1d) · AI: 489 (/credits to add more)
```

Both rules are drawn as colour segments (`38;5;64` through `38;5;98`) and span the same width.
See the [shared classifier](../../bin/fm-composer-lib.sh) for the closing rule and footer contract and the [agy harness reference](../../.agents/skills/harness-adapters/references/harness/agy.md#operating-facts) for the cleanup limit around visible composer copies.
The live captures, classified through `fm_composer_classify_screen` with `styled=1` and `identity=1`:

```
after a turn, Escape hint shown:  agy idle=empty  agy working=unknown  probe-absent=unknown  no identity=unknown  pi idle=unknown  unstyled=empty
after a turn, no hint:            agy idle=empty  agy working=unknown  probe-absent=unknown  no identity=unknown  pi idle=unknown  unstyled=empty
typed draft:                      agy idle=pending  agy working=pending  probe-absent=unknown  no identity=unknown  pi idle=unknown  unstyled=unknown
```

The fresh-session placeholder now renders in `38;5;109` rather than palette index 8, so it survives ghost stripping and that pane reads `pending`, a refusal; a worker launched with `--prompt-interactive` shows a bare `>` once its first turn ends.
On `/quit` 1.5.32 restored the shell screen, and the capture read `unknown`.
Live testing with agy 1.5.32 also observed a single right-aligned `auto · <model> · <effort> · …` status row while a typed doorbell was waiting for Enter.
[`tests/fm-composer-lib.test.sh`](../../tests/fm-composer-lib.test.sh) covers both footer layouts and their refusals, including the right-hand-only status as evidence for `pending` when the composer holds typed text.
[`tests/fm-task-inbox.test.sh`](../../tests/fm-task-inbox.test.sh) covers submitting that doorbell once after a lost Enter and checks that a scrolled-off composer copy cannot block proof of visible text.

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
The agy 1.5.x queued-message state was not reproduced on 1.6.1, so an `Escape` or `/quit` while messages are queued remains unexercised and its interrupt and exit handling is unchanged.
Primary evidence is recorded separately below.

## Refreshing this record

Run the portable suite and the live guard after any agy upgrade, because the process name, marker set, trust dialog text, and rendered busy/interrupt text are all vendor-controlled surfaces that the spawn gate and the busy fallback match verbatim:

```
bin/fm-test-run.sh tests/fm-agy-harness.test.sh
```

The tmux-hosted live guard was retired with the tmux backend, so until a Herdr-hosted replacement exists, re-prove the live facts by hand in an isolated lab session from `bin/fm-herdr-lab.sh`.

## Primary startup and supervision

Live startup verification on `2026-12-02T21:05:29+00:00` used Antigravity CLI 1.5.21 on Linux in a disposable tmux home.
The launcher execs `antigravity`; the CLI name on PATH remains `agy`.
`bin/fm-harness.sh ancestry <pane-pid>` returned `comm agy`, and the startup and completion records named the same pane process.
The portable `tests/fm-agy-harness.test.sh` verifies lock ownership, worker refusal, Stop recovery, empty-fleet arm refusal, and a running cycle's idle completion after the last task retires.
Its reacquisition fixture uses simulated hook events to exercise overlap, fresh-process resume, and refusal when hook proof is absent or invalid.

The same version delivered a completion notification without terminal input when the former 180-second checkpoint returned exit 124 with `checkpoint: no actionable wake within 180s`.
That idle notification is the regression covered by the continuous watcher guard.

The credentialed guard that produced the result below ran in a disposable tmux home and was retired with the tmux backend; no Herdr-hosted replacement exists yet.
It checked startup injection, shell-backgrounding denial, Stop recovery, the same live watcher through 185 idle seconds, and delivery and acknowledgement of a worker status append without further terminal input.
The [agy protocol](../supervision-protocols/agy.md) owns the tracked task arguments.

On `2026-12-03T08:34:57Z`, that guard passed with Antigravity CLI 1.5.21 in the isolated Linux tmux home:

```text
ok - agy 1.5.21 native SessionStart owns the isolated home
ok - agy 1.5.21 injected the startup protocol, denied shell backgrounding, and restored supervision through Stop
ok - agy 1.5.21 kept the same background watcher through 185 idle seconds
ok - agy 1.5.21 woke from the tracked background watcher and acknowledged the worker signal
```

In the separate 1.5.21 setup and delegation probes, `bin/fm-start.sh agy` acquired the disposable home's lock with a regular `.agents/hooks.json` file.
The `define_subagent` probe returned `tool call denied by pre-tool hook: Use Firstmate dispatch for project work so it has a durable task record.`
With the same registration symlinked, agy reported `loaded 0 named hooks from 0 hooks.json file(s)`.

Native resume and compaction are unproven, as are remote or headless primaries and Herdr-hosted primary sessions.
