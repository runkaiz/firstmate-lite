# Architecture

How firstmate works, in depth.

The [README](../README.md) carries the high-level diagram and a short synopsis.
This document expands every part of it.
firstmate's supervisor contract and routing index for conditional procedures is [`AGENTS.md`](../AGENTS.md); this is the human-facing companion.

## Event-driven supervision

The declared-wait vocabulary, including the legacy "external wait" label, is owned by [`bin/fm-classify-lib.sh`](../bin/fm-classify-lib.sh); worker declaration instructions and the ship worker's scratch-location and clean-worktree contract are owned by [`bin/fm-brief.sh`](../bin/fm-brief.sh).

A zero-token bash watcher (`bin/fm-watch.sh`) sleeps on the fleet, classifies detected wakes in bash, and wakes the first mate only when something is actionable.
Actionable wakes include status and turn-end signals that fail the absorption checks below, authenticated check output such as PR merge polling, Herdr endpoint recovery and native transitions that need the supervisor, due wait rechecks, and heartbeat backstop hits.
Herdr's native agent status and transition events are the staleness source; the watcher reads no pane-content hash.
An endpoint whose recorded agent is gone is not a wedge suspect: an agent that is gone never moves again, so repeating the alarm would only drown the alarms that matter.
Herdr uses `bin/fm-backend.sh`'s recovery-grade `fm_backend_agent_state` classifier at each native level check, and only its `dead` and `missing` verdicts can trigger that recovery report.
The watcher skips that recovery report when it can already read a [stop receipt](agent-control.md#stop-receipts) for the current worker incarnation and the task's folded status is still `done:` with no open decision.
On legacy Herdr the watcher reads the receipt without taking the task-control lock, so a poll that observes the stop before the receipt is published can still report recovery.
For Core, the watcher defers recovery reports and inbox processing when the task-control lock is busy and rechecks the window and generation under that lock before acting.
Unknown or unreadable native state reports no disappearance and preserves the recovery marker; a confirmed live native state clears it so a later death can surface again.
The report decides nothing about the record's fate, because such a lane routinely still holds unlanded work that teardown is right to refuse; retiring, relaunching, or cleaning it up stays with the supervisor.
The once-marker groups `dead` and `missing` as one disappearance and records the agent incarnation it was reported for - the task's per-incarnation busy gen (`state/<id>.busy-gen`, minted by `bin/fm-busy-event.sh arm`, which changes exactly when the agent is replaced) - so it re-arms when the agent is replaced.
When no busy incarnation token is readable for the task (it was never armed, or its sidecar is unreadable), the marker falls back to the endpoint target, so a record-less task is still reported once rather than on every poll.
Those actionable wakes are written to a durable local queue (`state/.wake-queue`) only after generation-bound recovery evidence is published, so an interrupted watcher or handling turn can be recovered without losing the queue record.
`bin/fm-pr-check.sh` applies the [worker record rule](configuration.md#task-metadata) before arming a merge poll.
[`bin/fm-merge-outcome-lib.sh`](../bin/fm-merge-outcome-lib.sh)'s header owns synchronous acknowledgement, PR-specific poll notifications, marker-locked deduplication, and recovery ordering.
After successful outcome publication, the watcher immediately delivers the emitter's local actionable poll row and publishes a private retirement receipt bound to the poll's registration, bytes, file identities, metadata, provider, URL, and task ID.
The retirement receipt makes poll cleanup safely retryable across restarts: fixed-path recovery revalidates the same evidence, removes the runnable check first, removes its registration and data sidecars, removes the receipt last, and preserves task metadata including `pr=` and `pr_head=`.
A concurrent replacement remains armed, every non-merged or invalid observation remains unchanged, and retirement never performs task cleanup.
`bin/fm-pr-lib.sh` owns the notification-marker and retirement-receipt formats plus their strict identity mechanics, [`bin/fm-merge-outcome-lib.sh`](../bin/fm-merge-outcome-lib.sh) owns synchronous acknowledgement, poll publication, and marker ordering, and `bin/fm-watch.sh` owns immediate poll-result delivery and retirement.
Signals without an actionable event, such as routine `working:` and `paused:` notes and bare turn-ended signals, are benign only when every referenced task independently has positive evidence or reported routine progress.
`bin/fm-crew-state.sh` supplies three forms of evidence: a currently attributed active no-mistakes step, an exact busy verdict from the semantic busy-state contract, or a ship or scout's current declared `paused:` wait.
The reader requires an `idle` or `done` Herdr activity verdict and no open decision before reporting a declared pause.
A Claude Code ship or scout can also supply evidence from its normal Stop hook, which writes the idle record before recording the generation-tagged turn-end marker.
For a turn-end with no new status signal for that task, the watcher can absorb the wake when the latest `done:` was already classified, falls within that recorded turn, and precedes the marker by at most ten minutes.
The task must have no open decision and no steer at or after the `done:` append.
This trailing-`done:` rule applies only to Claude Code.
A Claude Code turn-end can also be absorbed, including alongside a benign status update, when Herdr shows the worker is idle, no decision is open, and `fm_backend_background_wait` in [`bin/fm-backend.sh`](../bin/fm-backend.sh) finds background work from that turn.
If an old shell exits and a new shell replaces it without increasing the footer count, a yield within the two-second process margin still wakes firstmate because the remaining evidence cannot distinguish the new shell from older work or Stop-hook helpers.
When a ship or scout has no declared wait, a new status span containing only `working:` and `resolved:` lines is absorbed without busy evidence.
The same rule covers an attributed current Claude Code, Codex, Pi, or Oh My Pi turn end in that batch.
One batched file without qualifying evidence, or with a captain-relevant event in its new span, still surfaces the whole batch.
The pane sweep rechecks declared `paused:` waits and verified `captain-held` transfers on their [bounded cadence](configuration.md#environment-variables) and routes confirmed endpoint death through recovery first.
After the initial alert, an unchanged `paused:` declaration gets one reminder at its `until` time and at most one earlier reminder if the interval elapses first.
Without an `until` time, only the interval reminder fires.
A `captain-held` transfer repeats on the cadence.
These reminders name the dependency or decision owner.
The recheck is aged from the status file and its throttle is keyed to the declaration, so a display that keeps redrawing cannot reset the cadence.
The watcher rechecks active background waits each poll and clears the wait when the worker resumes.
When background evidence disappears, the watcher gives Claude the existing signal-grace window to receive the completion notification before waking if the worker stays idle.
Confirmed endpoint death still wakes immediately.
A continuing wait repeats its reminder on the same cadence.
[`tests/fm-watch-triage.test.sh`](../tests/fm-watch-triage.test.sh) covers rotation and routine-progress coalescing, bare turn ends, declared waits, background waits, trailing-`done:` signals, and recovery suppression for deliberately stopped workers.
No-change heartbeats are also benign.
Separately from heartbeat backoff, the watcher poll runs `bin/fm-inactive-reconcile.sh` on its own bounded cadence, while locked session start sends the same bounded local scan through `bin/fm-startup-network.sh`'s deferred worker so current-state reads never block the digest.
In each home the scan considers only that home's long-inactive direct ordinary crewmates, excludes captain-held work, and accepts only `done` or `failed` from `bin/fm-crew-state.sh`.
`bin/fm-inactive-reconcile.sh` owns terminal presentation receipts, including acknowledgements from handled wake snapshots and synchronous landings, so its safety net remains armed only for outcomes without matching presentation evidence.
Absorbed wakes advance their suppression markers and keep the watcher blocking without a queue record or LLM turn.
For an absorbed declared wait, the watcher uses its existing pause marker to log the first observation, changes, and due rechecks in `state/.watch-triage.log`.
The marker filters log writes only, so the watcher still evaluates the wait and its deadline on each relevant poll.
Each `fm-wake-drain.sh` presentation runs the same liveness guard as the supervision scripts, so a lapsed watcher chain surfaces even on a turn that only handles queued wakes.
Routine watcher polling, supervision no-ops, and absorbed benign wakes stay silent between the bounded reminders described above.
Crew status files are append-only wake-event logs, not current-state fields.
Because of that, a per-wake read of only the latest line can bury an earlier still-open `needs-decision`/`blocked` under later unrelated appends; `fm-wake-drain.sh` prints a separate, fleet-wide OPEN DECISIONS section on every presentation (including the empty-queue path session-start relies on), built through `fm-classify-lib.sh`'s cursor-backed incremental scan using the authoritative `status_open_decisions` fold semantics so the buried decision keeps surfacing until that fold closes it while each presentation folds only new status-log appends.
The drain coordinates that fold and its annotations through a locked fleet-wide snapshot whose `.status-presentation-cursor` manifest records each status file's identity plus independent annotation and outcome-backstop byte offsets.
A queued signal annotation prints every status line still unread at that cursor, while the fleet-wide UNREAD STATUS section prints `note:` lines and reserved-key pending-reply resolutions once even on an empty-queue drain because those verbs never enter the OPEN DECISIONS fold.
The bounded STATUS OUTCOME BACKSTOP section recovers a task's latest event when it is captain-relevant and unpresented, including `done:` and `failed:`, even with an empty wake queue; keyed decisions stay on the OPEN DECISIONS surface.
When a direct or historical `wake-EVENT latest` annotation already shows the same task's `done:` event, the drain records its backstop offset without printing it again or adding a second acknowledgement binding.
`bin/fm-wake-drain.sh` owns the presentation snapshots that bind these recovered events to post-handling acknowledgement, with regressions in `tests/fm-wake-drain-unread-status.test.sh` and `tests/fm-inactive-reconcile.test.sh`.
RECORD DIVERGENCE prints on the same drains for the opposite failure: the status fold went quiet on a key that the durable captain-held task still shows as open, so the status side reads as complete while the two records contradict each other; `bin/fm-captain-hold.sh diverged` decides what counts and closes nothing, and `docs/captain-hold-lifecycle.md` owns the mechanism.
A failed read, output, or concurrent-replacement check prevents the snapshot cursor from advancing across uncertain bytes, and teardown retires a task's manifest row before that task ID can be reused.
The explicit resolution is written by the actor that answers, not the busy worker: `fm-send`'s `--resolve-key` appends the closing `resolved` line to this home's status log at answer time.
This home's answerer closes and captain-held transfers use the provenance-guarded append owned by `bin/fm-wake-lib.sh`, which records the exact byte range it appended so a later wake scan can distinguish those writes from outside appends.
The watcher marker advances past those bytes only when every earlier byte was already classified by the watcher or listed as an open decision by the OPEN DECISIONS fold; any other earlier line, including a worker line the fold read but never listed, and any interleaved foreign write, fails toward an ordinary wake.
A turn-ended-only queue row omits its historical status annotation when that status file exactly matches the same seen marker.
Any direct or remaining historical annotation prints every status line unread at the presentation cursor instead of replaying only the latest line.
The owned-append ledger only decides whether growth wakes this home; it never removes a line from presentation, so both that annotation and the UNREAD STATUS section still print this home's own bookkeeping closes.
`bin/fm-crew-state.sh <id>` is the cheap current-state read for an actionable heartbeat review: it attributes an active or terminal no-mistakes run under the shared run-attribution contract, then keeps that run-step authoritative even if the pane has closed, except that a `blocked:` event reporting a refused or missing daemon socket outranks a potentially stale active run record only while that socket-down declaration is itself the log's latest recognized event, since any later event, including another `blocked:` one, means the crew moved on.
For other daemon, timeout, or unreachability claims, a running or fixing run with recent pipeline-reported activity supersedes the event and names reattachment as the recovery instead of surfacing a false block.
[`bin/fm-nm-run-lib.sh`](../bin/fm-nm-run-lib.sh) owns branch, head, and pipeline-custody attribution, plus complete same-branch run selection, optional inventory lookup, and ambiguity reporting.
A run executing on the crew's own branch is current regardless of head, because the pipeline rebases that branch and commits its fix rounds in its own checkout, so reading an older run that still matches the local head would report a working crew as failed; every other run, parked or terminal, still binds on head equality or ancestry, or on the pipeline's own custody attribution while it owns the branch, and that head-free live bind is withdrawn once an explicit `daemon status` probe answers that the daemon is down.
[`tests/fm-crew-state.test.sh`](../tests/fm-crew-state.test.sh) covers run selection; its [capture provenance and live-evidence limits](../tests/captures/no-mistakes-v1.70.1/README.md) distinguish recorded inputs from composed scenarios.
The [CI-only worker handoff](configuration.md#ci-only-worker-waits) uses the existing process-event runner while no-mistakes retains publication and CI custody.
Registration owns the wait across listener restarts, and the watcher checks that ownership after steering-inbox loss detection but before routine pane and heartbeat reviews.
The adapter header owns eligibility, head verification and exclusive monitoring, with deterministic regression evidence in [`tests/fm-procevent-ci.test.sh`](../tests/fm-procevent-ci.test.sh).
During no-mistakes' `ci` monitor phase, `bin/fm-crew-state.sh` also reads the full ci step log because `axi status` reports both "still waiting on checks" and "checks green, waiting on merge" as `ci,running`.
The most recent recognized ci log marker wins, so checks-green monitoring reports done while a later failed-check, checks-running, or issue marker returns the crew to working; a base-branch timeout re-arm is not a marker because it leaves readiness unchanged.
`bin/fm-crew-state.sh` owns the evidence guard that recognizes ended CI monitors after green checks, including cancelled runs and skipped rebase steps; a passed run alone never proves a forge merge.
For finished ships, `bin/fm-crew-state.sh`'s header owns the guarded `landed` reading; `bin/fm-bearings-snapshot.sh` presents that reading as "finished, landed" and excludes it from unhealthy endpoints.
The [crew-state header](../bin/fm-crew-state.sh) distinguishes the daemon evidence needed to trust a coarse failure from the evidence needed to dismiss a live run.
When the daemon answers down, a ledger-anchored executing run whose head this copy cannot resolve reports unknown as unverified, while a run parked at a gate keeps its gate and findings because an open decision stays open when the instrument dies, and a `needs-decision` or `blocked` event the crew observed first hand stays open with the unverified record named as the reason rather than superseded by it.
Only when no matching run exists does it consult semantic busy state; exact busy reports working, exact idle permits fallback to the log's resolved current declaration - the newest decision the fold still holds open, otherwise a declared wait still standing after later resolved lines for other keys, otherwise the latest recognized event - when its verb maps to a recognized run-state, and unknown or a dead pane stays unknown unless the guarded landed-work check applies.
Decision-only events such as `resolved` never become current state or leak their prose into the current-state detail.
In that status-log fallback, a declared external wait reports the distinct `paused` state with its reason.
The semantic branch reports working only on an exact busy verdict and names the source that produced it; an unknown verdict never becomes working, never permits the status-log fallback, and never becomes a silent idle.
Published-contribution records, PR verdict freshness against the observed current head, actor classification, measured coverage, and incoming forge signals are owned by `bin/fm-contributions.sh` and verified by `tests/fm-contributions.test.sh`.
GitHub PRs and issues are observed; unsupported forges remain disclosed as unmeasured coverage rather than fleet work.
The [Ahoy skill](../.agents/skills/ahoy/SKILL.md) owns its catch-up presentation, while [contribution-follow-up](../.agents/skills/contribution-follow-up/SKILL.md) owns supervisor triage through existing captain holds and durable check wakes.

For whole-fleet review, `bin/fm-fleet-snapshot.sh --json` emits schema `fm-fleet-snapshot.v1` from the backlog, task metadata, local current crew state, supervision-owned endpoint evidence, worker context readings, PR/report pointers, and scout reports.
`bin/fm-fleet-view.sh` renders that snapshot as Markdown for humans, while `bin/fm-bearings-snapshot.sh` provides the bounded Ahoy projection, so both views consume one structured contract instead of reparsing raw fleet files.
The script header owns the exact JSON schema.

At session start, `bin/fm-session-start.sh` emits exactly one primary-harness supervision block rendered by `bin/fm-supervision-instructions.sh` from `docs/supervision-protocols/`.
That block owns the live wait shape for the running primary harness: Claude's Stop `asyncRewake` hook owns tokenless re-arm cycles, agy uses tracked background cycles, Codex uses bounded foreground checkpoints, and omp uses its two tracked `.omp/extensions/` files.
`bin/fm-watch-arm.sh` remains the verified arm wrapper for protocols that call it; it forks the watcher as a tracked child, verifies it is genuinely alive with a fresh liveness beacon, and prints an honest `started`, `attached`, or nonzero `FAILED` status.
[`watcher-continuity.md`](watcher-continuity.md#arm-layer-cycle-contract) owns the arm layer's successor, terminal-delivery, re-arm recovery, and typed clean-close failure contract.
The arm layer records one bounded lifecycle row per observed cycle in `state/.watch-cycle-exits.log`.
omp verifies session-lock ownership and launches one singleton successor from its child-close handler before delivering an actionable wake prompt, with bounded exponential retry for failed restoration.
Claude's `bin/fm-claude-stop-autoarm.sh` hook fires on every Stop and, when the home is eligible and still needs supervision, claims one home-scoped cycle, foregrounds the arm wrapper, and translates actionable closes into exit-2 rewakes.
It suppresses failed-looking closes when the same identity-matched watcher is healthy, retries genuine failures within a bound, and coordinates exhausted failure episodes with the Claude turn-end guard as documented in [`turnend-guard.md`](turnend-guard.md).
[`watcher-continuity.md`](watcher-continuity.md) owns Claude's residual active-turn coverage and watcher-status command-gating boundary.
The existing turn-end guard remains the final backstop for every harness-engine protocol, with omp's blocking `session_stop` hook compelling one continuation per turn and the `--claude` mode cooperating with the auto-arm claim.
Its `--restart` mode signals only the watcher recorded in the current home's `state/.watch.lock`, so restarting one home cannot kill other homes' watchers.
A pull-based guard (`bin/fm-guard.sh`) warns through supervision tool output if the primary checkout is tangled, if work, process-event sources, or registered custom checks have an unhealthy model-aware supervision verdict, or when queued wakes are waiting to be drained.
The guard leads with a bordered warning for a tangled checkout and handles repeat watcher failures through its [alarm and reminder policy](../bin/fm-guard.sh).
The drain calls the guard with its [standalone queue warning suppressed](../bin/fm-guard.sh) and leaves presented records durable until [post-handling acknowledgement](watcher-continuity.md#wake-queue-drain-and-acknowledgement).
Teardown also prunes a torn-down task's own pending rows under the queue lock - stale wakes for its target window, status and turn-ended signals, its check wakes, merge notifications, and inactive presentation fallbacks - so a finished task cannot re-wake the fleet.
`bin/fm-wake-lib.sh` owns task-specific pruning, preserving other tasks and unrelated new evidence.
Teardown also retires the `.seen-*` signatures for the task's status and turn-ended files and its `.hb-surfaced-*` heartbeat marker, then removes its `.context-rotation` marker, `.rotation-handoff` record, and `.rotation-stop` attribution after removing the task metadata.
Each locked drain rotates away the scratch files a drain that died mid-write left under the queue lock, so a long-lived home does not accumulate dead markers that slow every session start and drain.
On every verified primary harness, tracked hook integration gives the primary session a push-based backstop: when the shared [supervision-need predicate](turnend-guard.md#supervision-need) requires supervision and no supervision owner provably holds this home with a fresh beacon, blocking-capable Stop hooks block and nonblocking turn-end integrations force one bounded follow-up.
The guard covers the primary home, exempts child crewmate/scout worktrees, is loop-safe per harness, and is documented in [turnend-guard.md](turnend-guard.md).

The watcher uses `bin/fm-classify-lib.sh` for captain-relevant status verbs, declared-wait vocabulary (a `paused:` external wait and a verified `captain-held` transfer alike, through one combined predicate), and status-scan primitives.
Terminal verbs remain captain-relevant, while a nonterminal progress verb cannot become terminal merely because its prose contains a legacy free-text token such as `merged`; bare legacy free-text lines remain compatible.

The watcher starts the [context-read interval](configuration.md#environment-variables) when it first observes a Herdr worker's spawn generation so it does not immediately read a stale frame after relaunch.
Each due probe passively reads the worker's screen and requires positive busy evidence, skipping tasks that are done, failed, paused, captain-held, handed off to CI-only waiting, or running with [rotation off](configuration.md#worker-context-readings).
The watcher completes all due probes in that poll before acting on crossings or scanning for new status signals.
Before publishing a reading, it rechecks the worker's generation, pane, and declared lifecycle status.
[`bin/fm-context-rotate.sh`](../bin/fm-context-rotate.sh) owns the generation-bound [automatic handoff](configuration.md#worker-context-readings), with regressions in [`tests/fm-context-rotate.test.sh`](../tests/fm-context-rotate.test.sh).
During batch classification the watcher sends crossing and readiness events from newly read status spans to the helper, then consumes the retired worker's turn-end marker using the rotation's stop attribution before applying the ordinary signal rules.
Rotation failures queue a `stale:` wake for the [manual recovery procedure](../.agents/skills/stuck-crewmate-recovery/references/context-rotation.md).

The shared latest-event read takes the most recent line that leads with a recognized verb, a legacy token, or an unrecognized status prefix, so a bad declaration stays visible as itself while continuation prose and trailing blank lines after a multi-line record cannot hide a declared wait.
The watcher decides a declared wait through the library's declared-wait read rather than that latest event, so a later `resolved` line for a different phase key - including an `fm-send --resolve-key default` answer to a keyless decision - does not end a standing keyless or keyed `paused:` wait, while a resolved line for the wait's own key or any other later event still does.
The watcher classifies the status bytes appended since it last classified that log, never its last line alone, and records every actionable event before committing that position.
The watcher's `.seen-*` and `.hb-surfaced-<task>` markers track reported file state and successfully classified position, so an unchanged unreadable state reports once without advancing past unread content, while a changed state retries and an unusable position re-reads the whole log.
A keyed `needs-decision` or `blocked` transition accepted by the whole-file decision fold is retired only when that fold retires it - an explicit close for its exact key, or a terminal declaration by the ship or scout that owns the log - while a reserved-key transition the fold rejects surfaces as a reconciliation signal without becoming an open decision.
The fold remains the sole owner of open/closed semantics, including same-key reopening and reserved-key handling, shared with the durable OPEN DECISIONS surface.
The always-on watcher uses the same library for the no-verb absorption checks above.
Pane existence, busy checks, composer checks, capture, and verified submit route through `bin/fm-backend.sh`: for a Claude pane, herdr types only into an empty composer and withholds Enter until that composer shows the typed payload, and then uses native agent-state submit confirmation on idle baselines, a composer empty fallback when native stays idle, and a pre-Enter rendered-footer transition when that baseline is unavailable.
The retries-exhausted queued-Enter decision is owned by `fm_composer_queued_enter_verdict` in `bin/fm-composer-lib.sh`; herdr provides only its backend-specific busy signals.
Composer classification has one shared owner, `bin/fm-composer-lib.sh`: herdr contributes only a screen capture plus a capability descriptor, while the shared classifier owns every shape and the `empty`/`pending`/`pending-unproven`/`unknown` verdict.
The current operator boundary is in [Composer and injection safety](herdr-backend.md#composer-and-injection-safety).
Ordinary text steers from `fm-send.sh` follow the [steering inbox contract](../bin/fm-task-inbox-lib.sh), which owns durable delivery, doorbell safety, and unavailable-endpoint recovery.
On legacy Herdr its typed plane uses a pre-Enter pause for slash commands and uses the recorded harness to recognize Codex `$...` skill invocations that need the same pause.
After a successful typed send, `FM_SEND_SETTLE` gives the receiving turn time to start before an immediate peek.
Workers discuss a question directly on one board in `state/rooms/<id>/messages.jsonl`.
[`bin/fm-room.sh`](../bin/fm-room.sh) serializes posts and status snapshots under a room lock, then sends mentions through `fm-send.sh` outside that lock.
Membership lives in each task record, so a relaunched worker keeps its rooms and a new task reusing its name starts without them.
`fm-send.sh` checks membership under the task lock before enqueue and reports the ring outcome separately.
A doorbell names the message but never quotes it, which keeps peer text out of the inbox a worker treats as firstmate's instructions.
A room that uses its last turn queues a check wake that the watcher surfaces, and the [agent-rooms skill](../.agents/skills/agent-rooms/SKILL.md) owns how firstmate runs one.

Text for a worker to read and commands that drive a worker's process are separate planes.
`fm-send.sh` is the text data plane; lifecycle actions use the verified control entry point instead of sending chat that an agent would have to interpret.
`bin/fm-control.sh` is the control plane: an allowlisted `interrupt`, `exit`, and transactional `relaunch` addressed to an exact task id, with per-harness mechanics owned by `bin/fm-control-lib.sh`, a verified postcondition per verb, and no arbitrary-text or raw-key entry point.
[`docs/agent-control.md`](agent-control.md) owns the verb contract, the capability matrix, the relaunch transaction, and the fail-closed boundaries.

## Busy state is semantic, per adapter

`bin/fm-busy-lib.sh` is the single owner of what "this worker is busy" means, and `bin/fm-busy-event.sh` is the only writer of the per-task records it reads.
Every classification returns a verdict of busy, idle, unknown, or dead together with the source that produced it, so a consumer or a diagnostic can never confuse semantic state with a fallback.

Each converted adapter reports its own turn lifecycle through a machine-readable contract the vendor already exposes, rather than through rendered footer text: Pi through the Firstmate-owned per-task extension's `agent_start` and `agent_settled` confirmed by `ctx.isIdle()`, omp through its extension's `agent_start` and `agent_end` without `willContinue`, and Claude through owned `UserPromptSubmit`, `Stop`, `StopFailure`, and `SessionEnd` hooks.
Codex classifies unknown behind explicit probes until a semantic source is live-verified for it, and AGY keeps one clearly isolated rendered-tail busy fallback that can only ever classify its own task.
The one case where the contract reads rendered text for a converted adapter is the launch-prompt backstop (`fm_busy_launch_prompt_parked` in `bin/fm-busy-lib.sh`): when a record is still the untouched `fm-spawn` seed and the caller supplied a captured pane matching that harness's own recognized interactive launch prompt - a workspace-trust dialog, sign-in screen, or first-run menu - `fm_busy_classify` reports `unknown launch-prompt` instead of `busy fm-spawn`.
That prevents a launch that never began its brief from supplying positive work evidence when its interactive prompt is captured.
A record any real hook event has advanced is never reclassified this way however its pane looks, and no captured tail means the record's own state stands.
The per-harness signature table lives in `bin/fm-busy-lib.sh`'s header, and [runtime backend verification](verification/runtime-backends.md#launch-prompt-backstop-signatures) owns the live evidence.

Missing, malformed, stale, untrusted, or unverified semantic state is unknown, never idle, and unknown is never promoted to busy either.
Ordinary task-state consumers act only on an exact busy verdict, so an unreadable worker surfaces for a closer look instead of being absorbed as still-working or written off as finished.
Endpoint death is the only process-level override and yields dead; child processes, CPU, process sleep state, and marker modification times are not state signals.
`state/<id>.turn-ended` files remain wake notifications, not current state.

Each record is bound to an incarnation token minted when the task's wiring is armed, so an event from a superseded incarnation is rejected rather than applied, and a record left behind by one classifies unknown.
One rendered-text check remains outside this contract because it answers a delivery question: submit acknowledgement consumes the shared delivery-footer matcher owned by `bin/fm-composer-lib.sh`.
All are harness-scoped rather than a global pattern union, and none is a recorded worker state source.

## Runtime session backends

The runtime backend is the session-provider layer below firstmate's scripts.
It owns task endpoint creation, bounded capture, text/key sends, current-path reads for spawn-time worktree discovery, live-window fallback lookup, agent-process liveness probes where verified, and endpoint teardown.
`bin/fm-backend.sh` centralizes backend selection, `state/<id>.meta` helpers, metadata-only cleanup identity validation, selector resolution, and operation dispatch.
The [Core adapter](../bin/backends/herdr-core.sh) delegates socket, process and viewport checks to [the local client](../bin/backends/herdr_core.py).
See [Core ownership and supervision](herdr-core-backend.md#ownership-and-supervision) for its lifecycle and input safeguards.
[`configuration.md`](configuration.md#runtime-backend-configbackend--fm_backend) owns new-spawn backend selection precedence, authorization, accepted backends, and task metadata compatibility.
Herdr supervision reads native agent state and uses the worker's report for task outcomes.
An attributed validation run still takes precedence in `fm-crew-state.sh`, and a trusted harness lifecycle event can corroborate a turn that Herdr shows as idle during a foreground tool call.
[Push events and polling fallback](herdr-backend.md#push-events-and-polling-fallback) owns the Herdr monitoring path, while [runtime backend verification](verification/runtime-backends.md#native-agent-supervision) records live results.
[`herdr-backend.md`](herdr-backend.md) owns current setup, CI coverage, and safety limits, and [`verification/runtime-backends.md`](verification/runtime-backends.md#herdr) owns active empirical evidence.
Herdr uses one tab per task; [Watching and task containers](herdr-backend.md#watching-and-task-containers) owns launcher-bound workspace placement, the label-only fallback, and recovery scope.
Its default-on presentation projection may place one clean new task in a disposable workspace without changing endpoint authority or lifecycle ownership; [Presentation spaces](herdr-backend.md#presentation-spaces) owns that conditional design, the Herdr version floor its unconfigured default is gated behind, and its narrow home-local restored-shell cleanup at locked session start.

## Worktrees, not branches in your checkout

Crewmates never intentionally touch your project clone; [task allocator configuration](configuration.md#task-worktree-allocator-configworktree-allocator) owns provider selection and supported cleanup limits.
The [`fm-spawn.sh` header](../bin/fm-spawn.sh) owns ship/scout worktree isolation and fresh-base refusal rules, including spawns from linked homes.
Portable regressions live in [`tests/fm-git-worktree.test.sh`](../tests/fm-git-worktree.test.sh) for native allocation, ownership, and base freshness, [`tests/fm-tangle-guard.test.sh`](../tests/fm-tangle-guard.test.sh) for the spawn isolation abort, and [`tests/fm-control-relaunch.test.sh`](../tests/fm-control-relaunch.test.sh) for preserving the recorded copy on relaunch.

The firstmate repo has one extra exposure because it can dispatch crewmates to work on itself.
Its operating checkout (`FM_ROOT`) and the disposable crewmate worktrees are all linked git worktrees of the same repository, so the valid discriminator is branch state, not whether the checkout is linked.
The primary checkout is healthy on its default branch, and linked worktrees are healthy at detached HEAD.
Only a named non-default branch checked out in `FM_ROOT` is a worktree tangle.

`fm-tangle-lib.sh` resolves the default branch from `origin/HEAD`, then local `main` or `master`, and classifies that named non-default primary branch as the tangle.
`fm-guard.sh` prints the repair command on the next mutable fleet action, while `bin/fm-session-start.sh` reports the same condition through bootstrap as a `TANGLE:` line at session start.
If another live session holds the fleet lock, both surfaces keep the alarm but switch to read-only wording with no repair command.
Ship briefs also tell the crewmate to verify `pwd -P` and `git rev-parse --show-toplevel` before creating its ship branch (`fm/<id>` by default, or the project's registered prefix), then stop with a blocked status if it landed in the primary checkout.
Placement is proven only at launch, so `bin/fm-spawn.sh` also exports the task id as `FM_TASK_ID` into every ship and scout pane, and `bin/fm-test-run.sh` refuses to execute the behavior suite from the primary checkout while that marker is set; the runner's header owns the predicate and [`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh) pins it.

## No-mistakes gate authority boundary

Firstmate's own no-mistakes gate runs agents inside a checkout that also contains the fleet-captain identity in `AGENTS.md`, so gate execution needs an authority boundary separate from ordinary crewmate worktree isolation.
The tracked `.no-mistakes.yaml` sets `disable_project_settings: true`; no-mistakes honors that setting only from the trusted default-branch copy, so a pushed branch cannot enable its own project instructions during validation.
The fleet lifecycle entrypoints and room mutations use [the gate refusal library](../bin/fm-gate-refuse-lib.sh) to block gate calls against the real fleet while permitting validation against a disposable lab home minted by `bin/fm-lab-home.sh`.
A normal primary checkout or crewmate worktree remains unaffected.
The refusal library's header owns the gate detection, lab-home exception, test-harness bypass, and relationship to no-mistakes' HEAD-continuity guard; the lab helper's header owns its usage.

## Two task shapes

Ship tasks change projects and ship by project mode (`no-mistakes`, `direct-PR`, or `local-only`); scout tasks leave standalone investigation reports at `data/<id>/report.md` and never push.
The intake and authority contract in `AGENTS.md` owns when separate scout research is warranted.

## Dispatch profiles

Crewmate and scout dispatch can stay on the static crewmate harness resolved by `config/crew-harness`, or it can use local dispatch profiles in `config/crew-dispatch.json`.
The dispatch file is intentionally judgment-based: firstmate reads the natural-language rules at intake, chooses the best matching rule, resolves profile arrays itself from current quota output under the `AGENTS.md` section 4 intake boundary and the `quota-array-dispatch` selection procedure, and passes only concrete `--harness`, `--model`, and `--effort` axes to `fm-spawn.sh`.
The shell scripts validate the JSON shape and verified harness/effort combinations, but they do not parse task intent, match natural-language rules, or own initial intake array selection.
Subsequent quota-driven substitution is owned by [`fm-quota-failover.sh`](../bin/fm-quota-failover.sh), with operator guidance in [configuration.md](configuration.md#crew-dispatch-profiles-configcrew-dispatchjson).
The session-start bootstrap step keeps valid dispatch configuration silent unless verbose facts are enabled and surfaces a concise invalid-config line when validation fails.
When the file exists, `fm-spawn.sh` refuses crewmate and scout launches without an explicit harness, so `config/crew-harness` is only automatic when no dispatch profile file is active.
Unsupported effort values are still recorded in task meta when passed to `fm-spawn.sh`, but the launch template omits any effort flag that the selected harness does not accept.
That keeps spawn launch compatible across claude, codex, pi, omp, and agy while preserving the requested profile for later audit.

## Delivery modes are explicit per task

`no-mistakes` tasks run the full validation pipeline, `direct-PR` tasks open PRs without that pipeline, and `local-only` tasks stay local until firstmate performs an approved fast-forward merge.
At intake, Firstmate records the task's delivery mode and a snapshot of its `yolo` merge posture.
[Ship landing](../.agents/skills/ship-landing/SKILL.md) resolves merge authority at landing from captain instructions and the project's current posture (`+yolo` or review before merge).
The mode is passed explicitly to `bin/fm-brief.sh`, and both values are passed explicitly to `bin/fm-spawn.sh` and `bin/fm-promote.sh`; each command refuses to guess the values it consumes.
A ship brief records its mode as a fixed machine-readable line and the spawn refuses to launch on a different one, so the worker's instructions and the recorded task delivery cannot diverge.
`bin/fm-dod-lib.sh` is the one owner of that mode's definition of done, rendered into a generated ship brief, the ship instructions a promoted scout receives, and that scout's own `brief.md` so a later relaunch reads the same contract, so a promoted worker cannot be handed a weaker contract than a briefed one.
Its [publication gate](../bin/fm-dod-lib.sh) owns named-head reachability and push target integrity across crew state, PR registration and merge.
It is also the one owner of the no-mistakes `--intent` contract those workers follow.
`data/projects.md` records each project's default delivery policy, including conditional `no-mistakes-prod-only`, and optional `+yolo` merge flag.
A ship spawn that drops below the registered rigor prints a deviation notice and continues.
Only GitHub and local delivery are supported; unsupported legacy forge bindings refuse dispatch.
Fleet sync uses `bin/fm-project-mode.sh` to resolve registered delivery posture and retained-history exclusions.
The registry's optional `branch=<prefix>` annotation overrides a project's ship-branch prefix (default `fm/`) the same way: firstmate resolves it via `bin/fm-project-mode.sh --branch-prefix` at intake and passes it explicitly to `bin/fm-brief.sh --branch-prefix`, which never reads the registry itself; each script's own header owns its side of that contract.
A task's base branch is a per-task choice with no registry entry: `bin/fm-brief.sh --base-branch` records it in the brief, spawn records `base_branch=` in task meta, and the worker's pull request targets that branch; review, cleanup, and promotion read the recorded value instead of the default branch.
The [`fm-spawn.sh` header](../bin/fm-spawn.sh) owns allocator-specific source selection and relaunch behavior.
When a selected delivery path calls for a diff, `bin/fm-review-diff.sh` refreshes the authoritative base and, when task meta records a GitHub pull-request `pr=`, always fetches and compares against `refs/pull/<n>/head` by default (recorded `pr_head=` is only an offline fallback) before falling back to the local branch with a warning.
Where a no-mistakes pipeline stores evidence in the repo, it publishes that PR-viewable validation evidence to an orphan evidence branch that shares no history with code branches, so it never enters the crew branch or the default branch.
This repo uses that setting, and its own `.no-mistakes/` directory remains local state that stays gitignored and is rejected by CI if tracked; [`configuration.md`](configuration.md) owns the setting.
PR-based task merges go through `bin/fm-pr-merge.sh`, which records `pr=` and any available `pr_head=` through `bin/fm-pr-check.sh` before calling the forge CLI.
The helper requires a full canonical URL and rejects malformed URLs or repo override flags before recording merge state.
A `https://github.com/<owner>/<repo>/pull/<n>` URL requires `gh` and `jq`, is merged only after live reads confirm the pull request is open, not a draft, mergeable, conflict-free, every unwaived check is green at the current head, and every unwaived check the base branch requires has reported at that head, then `gh pr merge` binds that verified head with `--match-head-commit`.
A required check that never reported is absent from the checks list rather than red; [`bin/fm-pr-merge.sh`](../bin/fm-pr-merge.sh)'s header owns required-context sources, producer identity, partial-read refusals, and attended check waivers.
A check run is green when its current run is green, because GitHub leaves a cancelled run in the rollup beside the passing re-run it triggered when the base branch advanced; `bin/fm-pr-merge.sh`'s `github_checks_not_green` owns the rule, which uses `startedAt` to clear only an older completed check run that a passing run with the same name provably replaced, while unfinished check runs and non-green status contexts stay red.
[`bin/fm-pr-merge.sh`](../bin/fm-pr-merge.sh)'s header owns extra-argument restrictions and attended overrides.
After the GitHub merge command returns, only a confirmed landing records a landed outcome; a queued or unconfirmed request leaves its poll armed.
On GitHub an outcome that is neither merged nor queued is refused loudly and non-zero, naming the observed state; [`bin/fm-pr-merge.sh`](../bin/fm-pr-merge.sh)'s header owns queue refusals and attended retry guidance.
When the forge already accepted an attended queue request and the pull request still has not entered the queue, that refusal points at the queue state to re-check instead of echoing back the flags the caller just ran.
An auto-merge request is held to the same standard: `--auto` that leaves the pull request neither merged nor queued is refused rather than reported as success.
Every GitHub refusal states what it could not observe as plainly as what it did, so an unreadable branch-rule response, an unrecognised queue method, and a merge queue no available read can see are each named rather than left to look like a base branch with no queue at all.
A confirmed synchronous merge records its canonical acknowledgement while the task remains locked, without queueing a notification back to its caller; a later poll retires quietly even after re-registration.
External and queued merges still publish a durable notification through [`bin/fm-merge-outcome-lib.sh`](../bin/fm-merge-outcome-lib.sh), whose header owns acknowledgement and publication ordering.
After the forge accepts firstmate's merge request, the merge path persists the resolved attended authority bound to the task's canonical PR identity.
A later merged poll consumes only that matching persisted value; with no match it records the landing as external.
[`bin/fm-merge-authority-lib.sh`](../bin/fm-merge-authority-lib.sh)'s header owns resolution, private atomic persistence, identity-checked consumption, and retirement, while only the merge path gates on the answer.
Teardown is fail-closed for ship worktrees: [`bin/fm-teardown.sh`](../bin/fm-teardown.sh) owns the delivery or explicit branch-retention proofs and clean-copy gates.
A native task copy is only removed after teardown passes [`bin/fm-git-worktree-lib.sh`](../bin/fm-git-worktree-lib.sh)'s exact ownership proof: a contradictory reservation or a supported live endpoint refuses without touching either task, and no discard authority relaxes that.
Worktree allocation and removal serialize on a per-project lock in the current Firstmate home's state directory.
Native teardown removes the task copy and retires its local task records after the landing, ownership, endpoint and process checks pass; no-mistakes run cancellation remains a separate pipeline action.
[`bin/fm-teardown.sh`](../bin/fm-teardown.sh)'s header owns the landed-work proofs, ownership proof, endpoint-close refusal, PR-discovery fallback, and stale-lock recovery procedure; [`tests/fm-teardown-endpoint-safety.test.sh`](../tests/fm-teardown-endpoint-safety.test.sh) pins the endpoint-close boundary.

## Project memory belongs to projects

Project-memory ownership and the crewmate corrections-only boundary are defined in [`AGENTS.md` section 6](../AGENTS.md#6-project-and-knowledge-management); `data/projects.md` stays a thin private registry.
For manual project initialization, [`bin/fm-ensure-agents-md.sh`](../bin/fm-ensure-agents-md.sh) owns the `CLAUDE.md` pointer, self-governance insertion, and case-variant file refusal; its header and help document the explicit mark for equivalent project-owned guidance.

## Operational memory routing

`/stow` sweeps the current session for durable knowledge that only exists in conversation and routes each finding to the most specific disk home.
The destination for each kind of knowledge, including project-intrinsic knowledge, is owned by [`AGENTS.md` section 6](../AGENTS.md#6-project-and-knowledge-management).
Memory writes use inspect-then-update rather than blind append; the internal [`stow` skill](../.agents/skills/stow/SKILL.md) owns tier markers, decay, cold archival, and offload.
The same pass also persists open-work record state the session is holding - filing a thread that was never recorded and correcting one the session knows went stale - bounded to the open work that session is actually holding.
The same skill owns the separate underway-work reconciliation against repository and PR evidence, using read-only proposals from [`bin/fm-reconcile-underway.sh`](../bin/fm-reconcile-underway.sh).
Task-scoped notes use `bin/fm-queue.sh show <id> --full` followed by `bin/fm-queue.sh update <id> --body-file <path>`; the native queue automatically preserves the superseded body in its existing note history.
The stow pass never writes a skill; the [offload destinations contract](../.agents/skills/stow/SKILL.md#destinations) owns where a separately approved migration may put conditional knowledge.

## Local clones stay fresh

The locked session-start deferred network stage, PR-based teardown, and merged-PR wake handling refresh remote-backed project clones when the clone is safe to move.
Wake-time refreshes can target a single clone by project name, so the local clone can catch up after a merge.
Clean default-branch clones fast-forward to `origin/<default>`, and a clean detached HEAD that holds no unique commits is re-attached to the default branch before the same fast-forward path runs.
Dirty clones, non-default branches, detached HEADs with unique commits, diverged defaults, and default branches checked out in another worktree are reported as `STUCK:` with their behind count and left untouched.
Fetches blocked by an orphaned `.git/packed-refs.lock` use bounded retries and remove the lock only when the shared staleness proof can prove it abandoned; [configuration.md](configuration.md#toolchain) owns the recovery details and tuning knobs.
Local-only projects, clones without an origin remote, and fetch failures remain benign skips.
The refresh also prunes local branches whose remote is gone and that no worktree still needs.

## Self-updates stay safe

`/updatefirstmate` fast-forwards the running firstmate repo from `origin` without touching project clones.
Dirty, diverged, offline, and off-default targets are reported and left untouched.
The procedure is owned by the [`/updatefirstmate` skill](../.agents/skills/updatefirstmate/SKILL.md); the relevant script headers own the guarded fast-forward mechanics.

## Restart-proof

Fleet state lives in each task's recorded runtime session, no-mistakes run records, status event logs, local markdown under `data/` including `data/captain.md`, `data/captain-shared.md`, and `data/learnings.md`.
For herdr, respawning after a server-restored layout closes and replaces confirmed no-agent or dead task-tab husks instead of requiring manual tab cleanup.
Use `/stow` before an intentional reset when the conversation may hold durable knowledge that has not yet been written to disk; after that, the next firstmate session can reconcile and carry on.

## Development notes

The current watcher reliability work combines always-on bash triage with a durable queue for actionable wakes, generation-bound post-handling acknowledgement, deterministic re-arm recovery after watcher downtime, a race-proof singleton lock, duplicate self-eviction, drain-time liveness assertion, and a self-verifying tracked-child arm wrapper.
