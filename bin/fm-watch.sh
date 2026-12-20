#!/usr/bin/env bash
# Firstmate watcher.
# Classifies supervision wakes in bash. In normal mode it absorbs benign wakes
# and keeps blocking; it queues and exits only for actionable wakes.
# See docs/architecture.md, "Event-driven supervision", for absorption,
# declared-wait rechecks, and endpoint recovery.
# Printed reason lines:
#   signal: <file>...      status/turn-end signals, surfaced when a listed status
#                          span has a captain-relevant event or the batch fails
#                          signal_crew_absorbable; routine working:, paused:,
#                          and resolved: progress and context-rotation reports
#                          never surface on their own
#   stale: <window>        a Herdr endpoint whose native agent state shows no
#                          agent (wedge_dead_record), reported once per agent
#                          incarnation rather than re-escalated, unless the
#                          finished task's worker was deliberately stopped
#                          (stopped_finished_endpoint); a declared
#                          external-wait pause or verified captain-held transfer
#                          is absorbed instead with its own long re-surface
#                          cadence, never as a wedge, and that recheck reason
#                          names which human the wait is on; a Herdr blocked
#                          transition is handled by handle_push_transition.
#                          No automatic interrupt, signal, or restart of the
#                          worker or its tool process ever follows.
#   stale: <window> (background wait ...)
#                          the cadence recheck of a turn-end absorbed on
#                          background-wait evidence (handle_background_wait_stale)
#   stale: <window> (unread firstmate instruction: ...)
#   stale: <window> (pending firstmate instruction: ...)
#   stale: <window> (steering-inbox ladder bookkeeping unwritable: ...)
#   stale: <window> (steering-inbox busy bookkeeping unwritable: ...)
#                          steering-inbox recovery; bin/fm-task-inbox-lib.sh owns
#                          delivery-attempt, busy-deferral, and unavailable-endpoint policy
#   stale: <window> (context rotation for <task> at <N>%: ...)
#                          the automatic context-rotation handoff
#                          (bin/fm-context-rotate.sh) could not proceed safely;
#                          a healthy handoff and relaunch never wake
#   stale: <window> (no report from <task> ...)
#                          the bounded recheck of routine progress absorbed
#                          without busy evidence (progress_recheck)
#   check: <script>: <out> authenticated check output, always actionable
#   check: process-event result captured: <keys>
#                          a durably captured process-to-event result is queued
#                          and has not been surfaced yet; reported once per
#                          captured generation, never again while that record
#                          stays queued and never once it is acknowledged
#   check: process-event source stranded: <keys>
#                          a registered process-to-event source has a claim
#                          reconcile will not displace and nothing collecting
#                          for it (bin/fm-procevent.sh reconcile queues it
#                          once per stranded claim generation); the queued
#                          payload names what clears it
#   check: process-event source failed to start: <keys>
#                          a registered process-to-event source was launched by
#                          reconcile and did not prove it took the claim within
#                          the confirm window, so nothing is confirmed to be
#                          collecting for it and every cycle will relaunch it
#                          (bin/fm-procevent.sh reconcile queues it once per
#                          failure episode, and a later cycle that finds the
#                          source owned closes that episode); the queued
#                          payload names what to check
#   check: no-mistakes CI wait has zero registered checks: <keys>
#                          bin/fm-procevent-ci.sh queued a zero-check notice; the
#                          queued payload carries the PR URL. These four kinds are
#                          joined with `;` when more than one surfaces in a cycle
#   check: rejected unauthenticated state checks: <paths>
#                          unsafe state checks were refused without execution
#   check: rejected unauthenticated PR poll retirement receipts: <paths>
#                          invalid pending retirements were preserved without
#                          running a check or removing poll artifacts
# A previously surfaced done delivery suppresses unchanged idle redraw alarms;
# new status generations and worker incarnations, observed activity and open
# captain calls re-arm it.
#   heartbeat              fleet-scan backstop found an unsurfaced captain-relevant
#                          status
#   check: inactive-outcome bounded poll-loop reconciliation found a suspicious
#                          inactive terminal outcome that still lacks its durable
#                          upstream receipt
# For normal supervision, resume the session-start primary-harness protocol
# after each printed reason. Direct duplicate invocations of this script still
# no-op through the watcher singleton lock. A live holder whose beacon is stale
# past the grace (FM_WATCHER_STALE_GRACE, default max(300, FM_POLL+60)) is
# refused with "lock held by live pid ... but heartbeat is stale"; one stale past
# the hard bound FM_WATCHER_STALL_BOUND (default 3x that grace) is instead
# evicted with TERM after its recorded identity is re-verified, and this arm
# starts in its place, printing "watcher: replaced stalled pid <N> (...)". A
# holder that survives TERM keeps the refusal and the nonzero exit.
# Once per poll the watcher also checks that its home (when it existed at
# start), its state directory, and its own bin directory still exist; when one
# is gone it logs "watcher: exiting - <what> no longer exists: <path>" to stderr
# and exits 1, so a watcher whose temporary home or disposable checkout was
# deleted stops itself instead of running on as an orphan. That check is scoped
# to this process alone and never signals another watcher.
set -u

SCRIPT_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
mkdir -p "$STATE"
# A home that never existed (a state-only test fixture) is not a home that
# disappeared, so the per-poll home-gone exit below applies only when it did.
WATCH_HOME_EXISTED=0
[ ! -d "$FM_HOME" ] || WATCH_HOME_EXISTED=1

# The native event fast-path and only its true dependencies have one narrow
# production owner. The Herdr event-wait smoke test consumes this same owner
# without sourcing the entire watcher graph.
# The shared transition owner is a canonical lint root itself. Stop duplicate
# source-graph expansion here: following its backend graph from this large
# runtime needlessly spends per-root CI lint memory while adding no uncovered file.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-push-transition-lib.sh"
# shellcheck source=bin/fm-supervision-lib.sh
. "$SCRIPT_DIR/fm-supervision-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# Only for the arm-time check on FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS below;
# the per-cycle reconcile itself runs as a separate process.
# shellcheck source=bin/fm-procevent-lib.sh
. "$SCRIPT_DIR/fm-procevent-lib.sh"
# Single owner of merge acknowledgement and poll publication, shared with
# bin/fm-pr-merge.sh; its header owns notification and recovery ordering.
# The watcher still owns immediate delivery of its actionable poll result and
# poll retirement.
# This library is a canonical lint root in its own right, and it reaches the
# wake queue and PR identity libraries. Keep it an analysis
# boundary here for the same reason as the transition and inbox owners above and
# below: following its graph from this large runtime needlessly spends per-root
# CI lint memory while adding no uncovered file.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-merge-outcome-lib.sh"
# The durable merge-authority owner is shared with bin/fm-pr-merge.sh. The
# watcher consumes only its identity-bound record after a poll observes landing.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-merge-authority-lib.sh"
# shellcheck source=bin/fm-check-lib.sh
. "$SCRIPT_DIR/fm-check-lib.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# Steering-inbox loss detection: bin/fm-task-inbox-lib.sh owns the record,
# doorbell, re-ring ladder, and unavailable-endpoint contracts; this watcher
# supplies their live endpoint and busy checks plus wake emission
# (inbox_steer_check below).
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"

WATCH_LOCK="$STATE/.watch.lock"
WATCH_PATH="$SCRIPT_DIR/fm-watch.sh"
WATCHER_DOWNTIME_MARKER="$STATE/.watcher-down"
# The singleton-lock acquisition, EXIT trap, and the blocking supervision loop
# all live below the source guard at the very bottom of this file (see "Main
# entry"). Sourcing this file for unit tests therefore loads the functions -
# including the event-wait splice below - and returns before acquiring the lock
# or starting the loop. Running it as a script executes the runtime exactly as
# before, byte-for-byte.

# Portable stat. macOS (BSD) stat uses `-f <fmt>`; Linux (GNU) stat uses `-c <fmt>`.
# Do NOT use the `stat -f <fmt> ... || stat -c <fmt> ...` fallback form: on Linux
# `stat -f` is *filesystem* stat and writes a partial filesystem dump ("File: ...",
# "Blocks: ...") to stdout before failing, so the fallback's correct output gets
# appended to that garbage. Arithmetic under `set -u` then aborts on the stray
# token (e.g. the word "File" read as an unset variable), which silently kills the
# watcher mid-cycle. Detect the platform once and pick the right form.
# On Darwin, call /usr/bin/stat rather than PATH-resolved stat so GNU coreutils
# cannot shadow the BSD `-f` syntax.
if [ "$(uname)" = Darwin ]; then
  stat_mtime() { /usr/bin/stat -f %m "$1" 2>/dev/null; }        # epoch seconds of mtime
else
  stat_mtime() { stat -c %Y "$1" 2>/dev/null; }
fi
# bin/fm-classify-lib.sh owns status reported-state signatures and presentation
# markers, while bin/fm-wake-lib.sh owns their wake-facing routing, the legacy
# turn-ended signature, annotation staleness checks, and guarded bookkeeping writes.

POLL=${FM_POLL:-15}                   # seconds between cycles
# The liveness beacon is touched once per cycle, immediately before the
# terminal wait below (event_wait_or_sleep) as well as at the top of the next
# one, so a healthy cycle's beacon can legitimately age up to POLL seconds
# between touches. fm_poll_derived_grace (bin/fm-wake-lib.sh, already sourced
# transitively above) is the single owner of the max(300, poll+60)
# derivation - see docs/turnend-guard.md "Guard grace and the poll cadence".
# This recomputes the library default above now that the real configured
# POLL is known.
WATCHER_STALE_GRACE=${FM_WATCHER_STALE_GRACE:-${FM_GUARD_GRACE:-$(fm_poll_derived_grace "$POLL")}}
# Hard bound on a live holder's beacon age. Under it a re-arm refuses and asks
# for inspection (the grace above); at or past it the re-arm evicts the holder
# instead, because a watcher whose beacon has stalled that long is not polling
# and nothing else would ever replace it (evict_stalled_holder below).
# fm_watcher_stall_bound (bin/fm-wake-lib.sh) owns the derivation, shared with
# the arm that follows this watcher.
WATCHER_STALL_BOUND=$(fm_watcher_stall_bound "$POLL")
HEARTBEAT=${FM_HEARTBEAT:-600}        # base seconds between heartbeat scans
HEARTBEAT_MAX=${FM_HEARTBEAT_MAX:-7200}  # heartbeat backoff cap
CHECK_INTERVAL=${FM_CHECK_INTERVAL:-300}  # seconds between *.check.sh sweeps
CHECK_TIMEOUT=${FM_CHECK_TIMEOUT:-30}     # seconds allowed per *.check.sh
CONTEXT_READ_TIMEOUT=5                # seconds allowed per worker context read
PROGRESS_RECHECK_SECS=${FM_PROGRESS_RECHECK_SECS:-1800}  # seconds before rechecking a worker after absorbed routine progress
case "$PROGRESS_RECHECK_SECS" in ''|*[!0-9]*) PROGRESS_RECHECK_SECS=1800 ;; esac
SIGNAL_GRACE=${FM_SIGNAL_GRACE:-30}  # seconds to linger after a signal so trailing
                                      # signals (a status write, then the same turn's
                                      # turn-end hook) coalesce into one wake
CLEANUP_LOCK_BOUND=${FM_WATCHER_CLEANUP_LOCK_BOUND:-2}  # seconds EXIT cleanup may
                                      # wait on the downtime-marker lock; a live
                                      # foreign holder must not strand a TERM'd
                                      # watcher inside its own trap
case "$CLEANUP_LOCK_BOUND" in
  ''|*[!0-9]*) CLEANUP_LOCK_BOUND=2 ;;
  *) CLEANUP_LOCK_BOUND=$((10#$CLEANUP_LOCK_BOUND)) ;;
esac
[ "$CLEANUP_LOCK_BOUND" -gt 0 ] || CLEANUP_LOCK_BOUND=2
# Busy state is decided by the semantic contract in bin/fm-busy-lib.sh, which
# is the single owner of per-harness sources, source attribution, and the one
# remaining rendered-text fallback (AGY only).
# A crew that declared a pause is idling on a known external wait, so its stale
# pane is absorbed rather than wedge-escalated.
# A declared wait uses this cadence while the endpoint remains live or ambiguous;
# confirmed endpoint death takes the recovery path first.
# These cases re-surface once for a recheck every PAUSE_RESURFACE_SECS -
# bounded so a forgotten wait cannot rot
# invisibly.
PAUSE_RESURFACE_SECS=${FM_PAUSE_RESURFACE_SECS:-$FM_PAUSE_RESURFACE_SECS_DEFAULT}
# A declared wait that names WHEN it clears (`paused: ... until <UTC ISO 8601>`,
# status_paused_until in fm-classify-lib.sh) is condition-aware: it is not
# rechecked before that time, and it is rechecked once as soon as that time
# passes even when the flat cadence has not elapsed, then held to the cadence.
# Consecutive event-path failures (fm_backend_wait_transition returning 2 -
# connect/subscribe failure) before the push fast-path is disabled for the rest
# of this watcher process and the loop reverts to pure polling (report section
# 5c trigger 3: proven-unreliable-at-runtime). A watcher restart re-probes
# capability, so a transient herdr hiccup self-heals on the next cycle chain.
EVENT_CAP_FAIL_MAX=${FM_EVENT_CAP_FAIL_MAX:-3}
# Per-process memo for the push-capability probe (fm_backend_events_capable runs
# a ~220KB `herdr api schema` read, too heavy to repeat every poll). Keyed by
# "<backend>:<session>"; re-probed only when that key changes.
_event_cap_key=""
_event_cap_ok=0
_event_cap_fails=0

# window_is_busy: 0 (busy) iff the task's harness is PROVABLY working, through
# the semantic busy-state contract (bin/fm-busy-lib.sh). Only an exact busy
# verdict returns 0: idle, unknown, and dead all return 1, so a converted
# adapter whose semantic state is missing, malformed, stale, or unverified is
# treated as not-provably-working and surfaces rather than being absorbed.
# <tail40> is the bounded capture supplied by the caller and is passed
# into the contract's harness-scoped rendered-text checks: the AGY busy
# fallback and the launch-prompt backstop that keeps a launch pinned at
# its fm-spawn seed from reading as provably working.
window_is_busy() {  # <window> <tail40>
  local w=$1 tail40=$2 task meta verdict
  task=$(window_to_task "$w" "$STATE")
  meta="$STATE/$task.meta"
  if [ -n "$task" ] && [ -f "$meta" ]; then
    verdict=$(fm_busy_classify_meta "$meta" "$task" "$STATE" "$tail40")
  else
    verdict=$(fm_busy_classify "$(window_backend "$w")" "$w" "$(window_harness "$w")" \
      "${task:-unknown}" "$STATE" "$tail40")
  fi
  [ "${verdict%% *}" = busy ]
}


# window_backend: the backend recorded in the meta whose window= matches <w>.
# An absent backend= names a legacy tmux record (bin/fm-backend.sh's
# legacy-record contract); tmux was removed, so no supervision path accepts it.
# A window with no matching meta is a Herdr endpoint, the only backend.
window_backend() {
  local w=$1 meta backend
  meta=$(fm_backend_meta_for_window "$w" "$STATE" 2>/dev/null || true)
  if [ -n "$meta" ]; then
    backend=$(grep '^backend=' "$meta" | cut -d= -f2- || true)
    [ -n "$backend" ] || backend=tmux
    echo "$backend"
    return 0
  fi
  echo herdr
}

window_harness() {
  local w=$1 meta
  meta=$(fm_backend_meta_for_window "$w" "$STATE" 2>/dev/null || true)
  [ -n "$meta" ] || return 0
  grep '^harness=' "$meta" | cut -d= -f2- || true
}

window_label() {
  local w=$1 task
  task=$(window_to_task "$w" "$STATE")
  [ -n "$task" ] && printf 'fm-%s' "$task"
}

# The ONE derivation of a window's per-window marker key: `:`, `/` and `.` become
# `_` so a window name is usable as a filename suffix. Every per-window file the
# watcher keeps is named by it (.stale-, .stale-since-, .dead-reported-,
# .paused-*), and live homes hold those markers on
# disk under the current format, so the format lives here alone: a second copy is
# how a future change to it silently orphans a window's markers instead of clearing
# them. The helpers below take the derived key rather than re-deriving it, so one
# poll of one window derives it once.
window_key() {  # <window>
  local key=${1//:/_}
  key=${key//\//_}
  printf '%s' "${key//./_}"
}

inbox_steer_escalate_unavailable() {  # <window> <task> <record>
  local w=$1 task=$2 rec=$3 reason
  reason="stale: $w (pending firstmate instruction: $rec is unhandled and the worker's agent has exited or its endpoint is missing; recover the worker)"
  if [ ! -d "${rec%/*}" ] || [ ! -f "$rec" ]; then
    fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
    return 0
  fi
  fm_wake_append stale "$w" "$reason" || exit 1
  if ! fm_task_inbox_record_escalated "$STATE" "$task" "$rec"; then
    echo "error: stale wake was queued for $task but its inbox escalation marker could not be written" >&2
    exit 1
  fi
  wake "$reason"
}

# Steering-inbox loss detection, one cheap check per recorded window per poll.
# bin/fm-task-inbox-lib.sh owns delivery, busy-deferral, retry, and escalation policy.
# Endpoint and busy checks precede delivery so recovery never types into a busy,
# dead, or missing worker; the ring helper protects pending composer text.
# Normal retries keep the watcher blocking rather than waking firstmate.
inbox_steer_check() {  # <window> <task>
  local w=$1 task=$2 action verb rec count tail40 reason='' ring_rc backend agent_state
  local unread_alert=0 busy_budget
  action=$(fm_task_inbox_due_action "$STATE" "$task") || return 0
  verb=${action%% *}
  if [ "$verb" = quiet ]; then
    if rec=$(fm_task_inbox_due_unavailable "$STATE" "$task"); then
      backend=$(window_backend "$w")
      case "$(fm_backend_agent_state "$backend" "$w" 2>/dev/null || true)" in
        dead|missing)
          inbox_steer_escalate_unavailable "$w" "$task" "$rec"
          ;;
      esac
    fi
    return 0
  fi
  if [ "$verb" = retry ] && [ -n "$(status_own_open_decisions "$STATE/$task.status")" ]; then
    return 0
  fi
  rec=${action#* }
  count=
  case "$verb" in
    escalate)
      count=${rec##* }
      rec=${rec% *}
      unread_alert=1
      ;;
  esac
  backend=$(window_backend "$w")
  agent_state=$(fm_backend_agent_state "$backend" "$w" 2>/dev/null || true)
  case "$agent_state" in
    dead|missing)
      if [ "$verb" = retry ]; then
        fm_task_inbox_clear_retry "$STATE" "$task" "$rec" || true
      else
        inbox_steer_escalate_unavailable "$w" "$task" "$rec"
      fi
      return 0
      ;;
  esac
  watcher_capture "$backend" "$w" 40 "$(window_label "$w")" || WATCHER_CAPTURE=
  tail40=$WATCHER_CAPTURE
  if window_is_busy "$w" "$tail40"; then
    [ "$verb" != retry ] || return 0
    busy_budget=
    printf '%s\n' "$tail40" | fm_task_inbox_doorbell_queued && busy_budget=queued
    if ! count=$(fm_task_inbox_record_busy "$STATE" "$task" "$rec"); then
      [ -f "$rec" ] || return 0
      unread_alert=0
      reason="stale: $w (steering-inbox busy bookkeeping unwritable: ${rec%/*}/.busy-state cannot be written while $rec stays unhandled; inspect the inbox directory)"
    elif [ "$count" -ge "$(fm_task_inbox_busy_max "$busy_budget")" ]; then
      unread_alert=1
      reason="stale: $w (unread firstmate instruction: stuck-busy after $count consecutive busy-deferred due doorbells; $rec stays unhandled and no doorbell was typed; inspect the worker)"
    else
      return 0
    fi
    verb=escalate
  elif [ "$verb" != retry ] && ! fm_task_inbox_clear_busy "$STATE" "$task"; then
    unread_alert=0
    reason="stale: $w (steering-inbox busy bookkeeping unwritable: ${rec%/*}/.busy-state cannot be reset after a non-busy check; inspect the inbox directory)"
    verb=escalate
  fi
  case "$verb" in
    ring)
      ring_rc=0
      fm_task_inbox_ring "$backend" "$w" "$rec" "$(window_label "$w")" || ring_rc=$?
      if [ "$ring_rc" -eq 3 ]; then
        inbox_steer_escalate_unavailable "$w" "$task" "$rec"
        return 0
      fi
      if [ "$ring_rc" -eq 4 ] || ! fm_task_inbox_delivery_pending "$rec"; then
        fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
        return 0
      fi
      if ! fm_task_inbox_record_ring "$STATE" "$task" "$rec"; then
        if ! fm_task_inbox_delivery_pending "$rec"; then
          fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
          return 0
        fi
        if [ -d "${rec%/*}" ]; then
          reason="stale: $w (steering-inbox ladder bookkeeping unwritable: ${rec%/*}/.ring-state cannot be written while $rec stays unhandled; the doorbell cannot advance toward escalation - inspect the inbox directory)"
          fm_wake_append stale "$w" "$reason" || exit 1
          wake "$reason"
        fi
      fi
      triage_log "steer-inbox delivery attempt: $task ${rec##*/} result=$ring_rc"
      ;;
    retry)
      ring_rc=0
      fm_task_inbox_ring "$backend" "$w" "$rec" "$(window_label "$w")" || ring_rc=$?
      if ! fm_task_inbox_clear_retry "$STATE" "$task" "$rec" && fm_task_inbox_delivery_pending "$rec"; then
        reason="stale: $w (steering-inbox retry mark unremovable: ${rec%/*}/.retry-ring cannot be removed, so $rec would ring on every poll - inspect the inbox directory)"
        fm_wake_append stale "$w" "$reason" || exit 1
        wake "$reason"
      fi
      triage_log "steer-inbox retry ring: $task ${rec##*/} result=$ring_rc"
      ;;
    escalate)
      reason=${reason:-"stale: $w (unread firstmate instruction: $rec still unhandled after $count doorbell delivery attempts with an idle pane; inspect the worker)"}
      if [ ! -d "${rec%/*}" ] || [ ! -f "$rec" ]; then
        fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
        return 0
      fi
      if [ "$unread_alert" -eq 1 ] && fm_task_inbox_has_read_receipt "$rec"; then
        fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
        return 0
      fi
      fm_wake_append stale "$w" "$reason" || exit 1
      if ! fm_task_inbox_record_escalated "$STATE" "$task" "$rec"; then
        echo "error: stale wake was queued for $task but its inbox escalation marker could not be written" >&2
        exit 1
      fi
      wake "$reason"
      ;;
  esac
}


recorded_windows() {
  local meta w seen=
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    fm_meta_is_worker "$meta" || continue
    w=$(fm_backend_target_of_meta "$meta")
    [ -n "$w" ] || continue
    case "$seen" in
      *"|$w|"*) continue ;;
    esac
    seen="$seen|$w|"
    printf '%s\n' "$w"
  done
}

# One bounded re-surface for a pane the watcher is deliberately absorbing, so no
# absorb can rot invisibly. <age> is how long the current absorb has held and
# <throttle> is the per-window marker whose mtime records the last re-surface, so
# once past PAUSE_RESURFACE_SECS the pane wakes once per window rather than every
# poll. An optional <scope> binds that cadence to its current declaration; callers
# without a scoped declaration keep the timestamp body.
# Returns without waking while either the absorb or the throttle is inside the
# window; wake() itself exits the cycle, exactly as it does inline. An optional
# <min-age> replaces the cadence as the absorb-age gate for one call (0 lets a
# declared `until` time that has just passed re-surface at once), while the
# throttle keeps the cadence between repeats.
resurface_absorbed() {  # <window> <throttle-marker> <age> <reason> [scope] [min-age]
  local win=$1 throttle=$2 age=$3 reason=$4 scope=${5-} min_age=${6:-$PAUSE_RESURFACE_SECS}
  if [ -z "$scope" ] || [ ! -e "$throttle" ] \
    || [ "$(cat "$throttle" 2>/dev/null || true)" = "$scope" ]; then
    [ "$age" -ge "$min_age" ] || return 0
    [ "$(age_of "$throttle")" -ge "$PAUSE_RESURFACE_SECS" ] || return 0   # 999999 when no prior re-surface
  fi
  fm_wake_append stale "$win" "$reason" || exit 1
  if [ -n "$scope" ]; then printf '%s' "$scope" > "$throttle"; else date +%s > "$throttle"; fi
  wake "$reason"
}

# Drop a window's write-deferral chain wherever its stale bookkeeping resets, so
# the bounded re-surface cadence is measured from the CURRENT quiet stretch and a
# long-finished one cannot make the next deferral resurface immediately.
clear_write_tracking() {  # <window-key>
  local key=$1
  rm -f "$STATE/.writing-since-$key" "$STATE/.writing-resurfaced-$key"
}

# Report an endpoint that holds no agent ONCE rather than on every poll: an
# agent that is gone never moves again, so a repeat is exactly the noise this
# exists to stop. docs/architecture.md owns that contract and why only the two
# recovery-grade verdicts license it.
#
# fm_backend_agent_state (bin/fm-backend.sh) owns the vocabulary and the
# process-level proof behind it. Every verdict short of proof - `alive`,
# `ambiguous`, `unreadable`, `unverified`, or a read that failed outright -
# returns 1 and reports nothing here.
#
# The marker records the verdict together
# with the agent incarnation it was reported for: the task's per-incarnation busy
# gen (bin/fm-busy-lib.sh, state/<id>.busy-gen), which changes exactly when the
# agent is replaced, so a repeat is absorbed only while BOTH still match, a read
# that stops being gone still drops it, and no other reset site has to know this
# file exists. The incarnation half re-arms a relaunch: a successor's own later
# death is reported in full even when its dead display hashes identically to the
# reported one. Only when no incarnation token is readable for the task does the
# <fallback-id> stand in as the discriminator, so an unreadable token never means
# re-report on every poll.
# Returns 0 when it has handled the window, 1 when there is nothing to report.
wedge_dead_record() {  # <window> <since-file> <triage-label> <idle-age> <fallback-id> <task> [agent-state]
  local win=$1 since_file=$2 label=$3 age=$4 hash=$5 task=$6 key marker agent_state=${7:-} detail reason gen id verdict
  key=$(window_key "$win")
  marker="$STATE/.dead-reported-$key"
  if [ -z "$agent_state" ]; then
    agent_state=$(fm_backend_agent_state "$(window_backend "$win")" "$win" 2>/dev/null) || agent_state=unreadable
  fi
  case "$agent_state" in
    dead) detail='the endpoint is still there with no agent running in it' ;;
    missing) detail='the recorded endpoint is gone' ;;
    *) rm -f "$marker"; return 1 ;;
  esac
  date +%s > "$since_file"
  id=$hash
  if gen=$(fm_busy_current_gen "$STATE" "$task"); then
    id=$gen
  fi
  verdict=$agent_state
  [ "$(window_backend "$win")" != herdr ] || verdict=gone
  if [ "$(cat "$marker" 2>/dev/null || true)" = "$verdict $id" ]; then
    triage_log "absorbed $label (agent $agent_state, already reported once, idle ${age}s): $win"
    return 0
  fi
  reason="stale: $win (idle ${age}s, agent $agent_state - $detail, so this is not a wedge; reported once and not re-escalated while it stays that way - reconcile this record, and check for unlanded work before any cleanup)"
  # Append before the marker: a marker
  # written ahead of a failed append outlives it, and the next sighting would then
  # absorb the retry - the one way this bound could swallow the report outright
  # rather than deliver it once.
  if [ "$(window_backend "$win")" = herdr ]; then
    reason="stale: $win (herdr: agent $agent_state - $detail, recovery required - reconcile this record, and check for unlanded work before any cleanup)"
  fi
  fm_wake_append stale "$win" "$reason" || exit 1
  printf '%s %s' "$verdict" "$id" > "$marker"
  clear_write_tracking "$key"
  wake "$reason"
}

# Read without taking the task-control lock so a probe cannot block a lifecycle command.
# The receipt contract is in docs/agent-control.md, "Stop receipts".
stopped_finished_endpoint() {  # <task>
  local task=$1 meta stopped gen kind current
  [ -n "$task" ] || return 1
  meta="$STATE/$task.meta"
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 1
  stopped=$(fm_meta_get "$meta" worker_stopped)
  [ -n "$stopped" ] || return 1
  gen=$(fm_meta_get "$meta" spawn_gen)
  [ "$stopped" = "${gen:-legacy}" ] || return 1
  kind=$(fm_meta_get "$meta" kind)
  current=$(status_current_line "$STATE/$task.status" "${kind:-ship}")
  [ "$(status_line_verb "$current")" = "done" ]
}

# Absorb a stale pane under a declared external-wait pause (paused:) or a
# dead-agent captain-held transfer, and re-surface it once every
# PAUSE_RESURFACE_SECS for a recheck so it cannot rot invisibly. Called on every
# poll of a declared wait, so it must be cheap: it NEVER re-reads crew state. The re-surface age is anchored on the
# status file mtime, not a per-hash marker, so a churny idle pane (a ticking
# clock, a token counter) cannot keep resetting the cadence the way a hash-tied
# timer would. The bounded re-surface itself is the shared resurface_absorbed
# above, throttled by this window's own .paused-resurfaced-<key> marker. Flags
# the key paused.
#
# The recheck distinguishes the declared dependency from a captain decision:
# the legacy external-wait wording for paused: (bin/fm-classify-lib.sh), and the
# captain themself for a verified hold. Only the captain-held verb takes the second
# wording; a caller that reached the bounded cadence off pause tracking alone, with
# no declaring verb left on the log, keeps the external-wait wording it always had.
handle_paused_stale() {  # <window> <task>
  local win=$1 task=$2 key statusf mtime age detail reason declaration last until now min_age
  key=$(window_key "$win")
  : > "$STATE/.paused-$key"
  statusf="$STATE/$task.status"
  mtime=$(stat_mtime "$statusf")
  case "$mtime" in ''|*[!0-9]*) mtime=$(date +%s) ;; esac
  now=$(date +%s)
  age=$(( now - mtime ))
  last=$(status_declared_wait_line "$statusf")
  min_age=$PAUSE_RESURFACE_SECS
  declaration="declared:$(fm_wake_signal_sig "$statusf" || true)"
  if status_is_captain_held "$last"; then
    detail="captain-held, awaiting the captain"
    reason="captain-held ${age}s, awaiting the captain - verified hold transfer, rechecked on a long cadence not a wedge; answer the held decision or release the hold"
  elif until=$(status_paused_until "$last"); then
    if [ "$now" -lt "$until" ] && [ "$age" -lt "$PAUSE_RESURFACE_SECS" ]; then
      triage_log "absorbed stale (paused until $(( until - now ))s from now, declared time not reached): $win"
      return 0
    elif [ "$now" -lt "$until" ]; then
      detail="paused, declared time beyond recheck cadence"
      reason="paused ${age}s, awaiting external - the declared time is beyond the recheck cadence; confirm the wait still holds"
    else
      # The declared time has passed: recheck now, once per declaration, then
      # hold the cadence.
      detail="paused, declared time reached"
      reason="paused ${age}s, awaiting external - the declared clearing time has passed, rechecked on a long cadence not a wedge; confirm the wait cleared"
      declaration="$declaration:due"
      min_age=0
    fi
  else
    detail="paused, awaiting external"
    reason="paused ${age}s, awaiting external - declared pause, rechecked on a long cadence not a wedge; confirm the wait still holds"
  fi
  resurface_absorbed "$win" "$STATE/.paused-resurfaced-$key" "$age" "stale: $win ($reason)" "$declaration" "$min_age"
  triage_log "absorbed stale ($detail, age ${age}s): $win"
}

clear_pause_state() {  # <window-key>
  local key=$1
  rm -f "$STATE/.paused-$key" "$STATE/.paused-rechecked-$key" "$STATE/.paused-resurfaced-$key"
}

# The per-window stale markers outside the DECLARATION-scoped pause state, which
# clear_pause_tracking also drops.
clear_stale_hash_tracking() {  # <window-key>
  local key=$1
  clear_write_tracking "$key"
  rm -f "$STATE/.stale-$key" "$STATE/.stale-since-$key" "$STATE/.wedge-escalations-$key" \
    "$STATE/.waiting-resurfaced-$key"
}

clear_pause_tracking() {  # <window-key>
  local key=$1
  clear_pause_state "$key"
  clear_stale_hash_tracking "$key"
}

# Background-wait bookkeeping for a turn-end absorbed on background-wait
# evidence (signal_crew_absorbable, bin/fm-classify-lib.sh). state/.bgwait-<task>
# marks the absorbed turn-end, with wait start initially in its mtime and then
# in its contents alongside the first missing observation while settling.
# .bgwait-resurfaced-<task> throttles the recheck. Every classified signal batch
# re-records its tasks: an absorb on that evidence restarts the wait, and any
# other outcome - a surfaced wake, a working, paused, or trailing-done absorb -
# drops it, because the worker has since taken a turn or written status.
background_wait_record() {  # <file>...
  local f base task
  for f in "$@"; do
    base=${f##*/}
    case "$base" in
      *.status) task=${base%.status} ;;
      *.turn-ended) task=${base%.turn-ended} ;;
      *) continue ;;
    esac
    case " $FM_SIGNAL_BACKGROUND_WAIT_TASKS " in
      *" $task "*)
        rm -f "$STATE/.bgwait-resurfaced-$task"
        : > "$STATE/.bgwait-$task"
        ;;
      *) clear_background_wait "$task" ;;
    esac
  done
}
clear_background_wait() {  # <task>
  [ -n "$1" ] || return 0
  rm -f "$STATE/.bgwait-$1" "$STATE/.bgwait-resurfaced-$1"
}

# Routine-progress recheck for a status-only batch absorbed without busy proof
# (FM_SIGNAL_PROGRESS_TASKS, signal_crew_absorbable). state/.progress-<task>'s
# mtime is the last absorbed report; any other classified outcome for the task
# drops it. Once PROGRESS_RECHECK_SECS pass without a newer report, the pane
# sweep re-reads the worker once: positive working, declared-wait, or agy
# background-step evidence restarts the window, and otherwise it wakes once,
# so a worker without turn-end hooks that reports progress and stops still
# surfaces.
progress_record() {  # <file>...
  local f base task
  for f in "$@"; do
    base=${f##*/}
    case "$base" in
      *.status) task=${base%.status} ;;
      *.turn-ended) task=${base%.turn-ended} ;;
      *) continue ;;
    esac
    case " $FM_SIGNAL_PROGRESS_TASKS " in
      *" $task "*) : > "$STATE/.progress-$task" ;;
      *) rm -f "$STATE/.progress-$task" ;;
    esac
  done
}

progress_recheck() {  # <window> <task>
  local w=$1 task=$2 mark="$STATE/.progress-$2" statusf="$STATE/$2.status" reason
  [ "$(age_of "$mark")" -ge "$PROGRESS_RECHECK_SECS" ] || return 0
  case "$(status_line_verb "$(last_status_line "$statusf")")" in
    done|failed) rm -f "$mark"; return 0 ;;
  esac
  if status_is_paused_or_captain_held "$(status_declared_wait_line "$statusf")"; then
    rm -f "$mark"
    return 0
  fi
  case "$(crew_absorb_class "$task")" in
    working|paused) : > "$mark"; return 0 ;;
  esac
  case "$(window_harness "$w")" in
    agy*)
      if watcher_capture "$(window_backend "$w")" "$w" 40 "$(window_label "$w")" \
        && printf '%s\n' "$WATCHER_CAPTURE" | fm_busy_agy_tail_background; then
        : > "$mark"
        return 0
      fi
      ;;
  esac
  rm -f "$mark"
  reason="stale: $w (no report from $task in the ${PROGRESS_RECHECK_SECS}s since its last routine progress update, and it shows no busy evidence; inspect the worker)"
  fm_wake_append stale "$w" "$reason" || exit 1
  wake "$reason"
}

handle_background_wait_stale() {  # <window> <task>
  local win=$1 task=$2 mark="$STATE/.bgwait-$2" age now since='' missing_since='' verdict=0
  crew_background_wait_evidence "$STATE" "$task" >/dev/null || verdict=$?
  if [ "$verdict" -eq 2 ]; then
    clear_background_wait "$task"
    return 0
  fi
  fm_epoch_seconds_to now
  read -r since missing_since 2>/dev/null < "$mark" || [ -f "$mark" ] || return 0
  case "$since" in ''|*[!0-9]*) since=$(stat_mtime "$mark") || since=$now ;; esac
  case "$missing_since" in *[!0-9]*) missing_since='' ;; esac
  if [ "$verdict" -eq 0 ]; then
    if [ -n "$missing_since" ]; then
      printf '%s\n' "$since" > "$mark"
    fi
    age=$((now - since))
    resurface_absorbed "$win" "$STATE/.bgwait-resurfaced-$task" "$age" \
      "stale: $win (background wait ${age}s - the worker is still idle with background work running; confirm the job is still expected)"
    return 0
  fi
  if [ -z "$missing_since" ]; then
    printf '%s %s\n' "$since" "$now" > "$mark" && return 0
  elif ! awk -v elapsed="$((now - missing_since))" -v grace="$SIGNAL_GRACE" 'BEGIN { exit !(elapsed > grace) }'; then
    return 0
  fi
  local reason="stale: $win (background wait ended without the worker resuming)"
  fm_wake_append stale "$win" "$reason" || exit 1
  clear_background_wait "$task"
  wake "$reason"
}

# Hand a worker to bin/fm-context-rotate.sh once its context use reaches the
# rotation threshold (bin/fm-classify-lib.sh), sampled at most once per spawn
# generation. state/<task>.context-rotation holds "<generation> <threshold
# reached or 0>", and its mtime bounds reads to once per CHECK_INTERVAL. A new
# generation only starts that interval, so a relaunch does not immediately read
# a possibly stale frame. The helper owns the handoff itself and its
# idempotence; the watcher only queues the escalations it prints.
context_rotation_generation() {  # <meta>
  local gen
  _fm_meta_get_to gen "$1" spawn_gen
  printf '%s' "${gen:-legacy}"
}

context_rotation_reported() {  # <task> <generation>
  local seen_gen seen
  { read -r seen_gen seen < "$STATE/$1.context-rotation"; } 2>/dev/null || return 1
  [ "$seen_gen" = "$2" ] || return 1
  case "$seen" in ''|*[!0-9]*) return 1 ;; esac
  [ "$seen" -ge "$FM_CONTEXT_ROTATION_PERCENT" ]
}

context_rotation_write_marker() {  # <task> <generation> <threshold-or-zero>
  [ -f "$STATE/$1.meta" ] || return 1
  printf '%s %s\n' "$2" "$3" > "$STATE/$1.context-rotation"
}

context_rotation_status_allows_sample() {  # <status-file>
  case "$(status_line_verb "$(last_status_line "$1")")" in done|failed) return 1 ;; esac
  ! status_is_paused_or_captain_held "$(status_declared_wait_line "$1")"
}

# Run one bin/fm-context-rotate.sh step and queue each escalation it prints;
# CONTEXT_ROTATION_WAKE keeps the first for the caller to wake on. A healthy
# handoff prints nothing and costs the supervisor no turn. The beacon is fresh
# on both sides because a relaunch step can take minutes.
CONTEXT_ROTATION_WAKE=''
context_rotation_run() {  # <start|ready|sweep> [task] [arg]
  local out rc line key win=''
  [ -z "${2-}" ] || win=$(fm_backend_target_of_meta "$STATE/$2.meta" 2>/dev/null) || win=
  touch "$STATE/.last-watcher-beat"
  out=$(FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE FM_CONFIG_OVERRIDE=$CONFIG \
    "$SCRIPT_DIR/fm-context-rotate.sh" "$@" 2>/dev/null)
  rc=$?
  touch "$STATE/.last-watcher-beat"
  if [ "$rc" -ne 0 ]; then
    out="stale: ${win:-context-rotation} (context rotation ${1} for ${2:-the fleet} failed with exit $rc; follow the Context rotation section of stuck-crewmate-recovery)"
  fi
  if [ -z "$out" ]; then
    triage_log "context rotation $* handled without a wake"
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in 'stale: '*) ;; *) continue ;; esac
    key=${line#stale: }; key=${key%% *}
    fm_wake_append stale "$key" "$line" || exit 1
    CONTEXT_ROTATION_WAKE=${CONTEXT_ROTATION_WAKE:-$line}
  done <<< "$out"
}

context_rotation_read() {  # <meta>
  local meta=$1 task mark gen seen_gen='' win used
  task=${meta##*/}; task=${task%.meta}
  mark="$STATE/$task.context-rotation"
  gen=$(context_rotation_generation "$meta")
  context_rotation_reported "$task" "$gen" && return 0
  { read -r seen_gen _ < "$mark"; } 2>/dev/null || true
  if [ "${seen_gen:-}" != "$gen" ]; then
    context_rotation_write_marker "$task" "$gen" 0 2>/dev/null || true
    return 0
  fi
  [ "$(age_of "$mark")" -ge "$CHECK_INTERVAL" ] || return 0
  context_rotation_status_allows_sample "$STATE/$task.status" || return 0
  fm_procevent_ci_waiting "$STATE" "$task" "$FM_ROOT" && return 0
  win=$(fm_backend_target_of_meta "$meta")
  [ -n "$win" ] || return 0
  context_rotation_write_marker "$task" "$gen" 0 2>/dev/null || return 0
  FM_STATE_OVERRIDE=$STATE CHECK_TIMEOUT=$CONTEXT_READ_TIMEOUT \
    run_check_capture "$SCRIPT_DIR/fm-context-use.sh" --busy "$task" || return 0
  used=${FM_CHECK_RESULT%\%}
  case "$used" in ''|*[!0-9]*) return 0 ;; esac
  [ "$used" -ge "$FM_CONTEXT_ROTATION_PERCENT" ] || return 0
  CONTEXT_ROTATION_READINGS+="$task $gen $win $used"$'\n'
}

context_rotation_check() {  # <task> <generation> <window> <percent>
  local task=$1 gen=$2 win=$3 used=$4 meta="$STATE/$1.meta"
  context_rotation_status_allows_sample "$STATE/$task.status" || return 0
  [ "$(fm_backend_target_of_meta "$meta")" = "$win" ] \
    && [ "$(context_rotation_generation "$meta")" = "$gen" ] || return 0
  context_rotation_write_marker "$task" "$gen" "$FM_CONTEXT_ROTATION_PERCENT" \
    || { [ ! -f "$meta" ] || exit 1; }
  context_rotation_run start "$task" "$used"
}

context_rotation_scan() {
  local meta task gen win used CONTEXT_ROTATION_READINGS=''
  CONTEXT_ROTATION_WAKE=''
  for meta in "$STATE"/*.meta; do
    fm_meta_is_worker "$meta" || continue
    [ "$(fm_backend_of_meta "$meta")" = herdr ] || continue
    context_rotation_read "$meta"
  done
  while read -r task gen win used; do
    [ -n "$task" ] || continue
    context_rotation_check "$task" "$gen" "$win" "$used"
  done <<< "$CONTEXT_ROTATION_READINGS"
  if [ -n "$(find "$STATE" -maxdepth 1 -name '*.rotation-handoff' -print -quit 2>/dev/null)" ]; then
    context_rotation_run sweep
  fi
  [ -z "$CONTEXT_ROTATION_WAKE" ] || wake "$CONTEXT_ROTATION_WAKE"
}

# Hand each context-rotation report in the batch's new status spans to the
# helper before the batch is classified, so the reports never need the
# supervisor and a relaunched worker's fresh session is what the batch's
# trailing turn-end is checked against.
context_rotation_signal_events() {  # <file>...
  local f task event a
  for f in "$@"; do
    case "$f" in *.status) ;; *) continue ;; esac
    task=${f##*/}; task=${task%.status}
    [ -f "$STATE/$task.meta" ] || continue
    fm_meta_is_worker "$STATE/$task.meta" || continue
    while read -r event a _; do
      case "$event" in
        at) context_rotation_run start "$task" "$a" ;;
        ready) context_rotation_run ready "$task" "$a" ;;
      esac
    done < <(status_span_rotation_events "$f" "$(fm_wake_signal_seen_size "$STATE" "$f")")
  done
}

# Check and heartbeat cadence must survive actionable exits and restarts: the
# watcher may be relaunched before in-memory counters reach their threshold on a
# busy fleet. Persist the schedule as file mtimes instead.
age_of() {  # seconds since file mtime; "due immediately" if missing
  local f=$1 m now
  m=$(stat_mtime "$f") || { echo 999999; return; }
  fm_epoch_seconds_to now
  [ "$m" -le "$now" ] || { echo 999999; return; }
  echo $(( now - m ))
}

# Layer 2 + 3 signal scan: status files and turn-end markers.
# Each file is compared against its persisted reported signature in .seen-* rather
# than mtime-vs-a-startup-touch, so signals that land while no watcher is running
# are caught by the next one and same-second writes cannot slip through a strict
# -nt comparison.
# Status signatures include observable file and readability state, while turn-end
# markers retain their size-and-mtime signature.
# A status file is asked the wider wake question instead, so it also stays quiet
# when the only bytes it grew past the classified offset are this home's own
# bookkeeping appends; fm_wake_signal_seen_current (bin/fm-wake-lib.sh) owns that
# rule and every other signature change still reads as unreported.
# Pure read: prints one "<seen-file>\t<sig>\t<file>" line per changed file.
# The caller records reported state only after surfacing or intentional absorption,
# and commits a status classification position only after a successful span read.
scan_signals() {
  local f sig sf
  for f in "$STATE"/*.status "$STATE"/*.turn-ended; do
    if [ ! -e "$f" ]; then
      case "$f" in *.status) [ -L "$f" ] || continue ;; *) continue ;; esac
    fi
    sig=$(fm_wake_signal_sig "$f") || continue
    [ -n "$sig" ] || continue
    sf=$(fm_wake_signal_seen_path "$STATE" "$f")
    case "$f" in
      *.status) fm_wake_signal_seen_current "$STATE" "$f" && continue ;;
      *) [ "$(cat "$sf" 2>/dev/null)" = "$sig" ] && continue ;;
    esac
    fm_meta_is_worker "${f%.*}.meta" || continue
    printf '%s\t%s\t%s\n' "$sf" "$sig" "$f"
  done
  return 0
}

# Deliver queued process-event results and diagnostics to firstmate. Publication
# belongs to bin/fm-procevent.sh's runner/reconcile and, for zero-check notices,
# bin/fm-procevent-ci.sh, so this decides only whether a queued check record has been
# surfaced yet, then reports it through the same actionable exit every other wake
# uses. Without it a captured result sits on the queue until something else
# happens to wake firstmate, which is exactly the missed delivery this repairs.
# Dedup uses the same .seen-* discipline as scan_signals: the durable record is
# always written before its marker, so nothing is suppressed before it is queued,
# and re-announcement, drain-time deduplication, and the handled acknowledgement
# keep their existing owners untouched.
procevent_surfaced_marker() {  # <queue-key>
  printf '%s/.seen-procevent-%s' "$STATE" "$(printf '%s' "$1" | LC_ALL=C od -An -tx1 | tr -d ' \n')"
}

procevent_surface_after_output() {
  local output_status=$1 key marker tmp status=0
  if [ "$output_status" -eq 0 ]; then
    for key in $PROCEVENT_SURFACED; do
      marker=$(procevent_surfaced_marker "$key")
      tmp=$(umask 077; mktemp "$STATE/.seen-procevent.XXXXXX") || { status=1; continue; }
      if ! mv -f -- "$tmp" "$marker"; then
        rm -f -- "$tmp"
        status=1
      fi
    done
  fi
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  return "$status"
}

procevent_surface_queued() {
  local key reason captured="" stranded="" unstarted="" no_checks=""
  PROCEVENT_SURFACED=
  [ -s "$FM_WAKE_QUEUE" ] || return 0
  while IFS= read -r key; do
    case "$key" in procevent:*|ci-no-checks:*) ;; *) continue ;; esac
    [ -e "$(procevent_surfaced_marker "$key")" ] && continue
    PROCEVENT_SURFACED="$PROCEVENT_SURFACED $key"
    # A stranded source or one whose launch never proved itself is the opposite
    # of a captured result: nothing is collecting for it. Headlining either as
    # a capture would present it as healthy, which is the shape of defect
    # these wakes exist to surface.
    case "$key" in
      procevent:*:stranded:*) stranded="$stranded $key" ;;
      procevent:*:launch-failed:*) unstarted="$unstarted $key" ;;
      ci-no-checks:*) no_checks="$no_checks $key" ;;
      *) captured="$captured $key" ;;
    esac
  done < <(fm_wake_queued_keys_locked check)
  if [ -z "$PROCEVENT_SURFACED" ]; then
    return 0
  fi
  reason="check:"
  [ -z "$captured" ] || reason="$reason process-event result captured:$captured"
  if [ -n "$stranded" ]; then
    [ "$reason" = "check:" ] || reason="$reason;"
    reason="$reason process-event source stranded:$stranded"
  fi
  if [ -n "$unstarted" ]; then
    [ "$reason" = "check:" ] || reason="$reason;"
    reason="$reason process-event source failed to start:$unstarted"
  fi
  if [ -n "$no_checks" ]; then
    [ "$reason" = "check:" ] || reason="$reason;"
    reason="$reason no-mistakes CI wait has zero registered checks:$no_checks"
  fi
  # shellcheck disable=SC2034 # Consumed by wake() in the separately linted transition owner.
  FM_WAKE_POST_OUTPUT_ACTION=procevent_surface_after_output
  wake "$reason"
}

run_check_process() {
  local c=$1
  shift
  if [ "${FM_CHECK_FORCE_FALLBACK:-0}" != 1 ] && command -v timeout >/dev/null 2>&1; then
    exec timeout "$CHECK_TIMEOUT" bash "$c" "$@"
  elif [ "${FM_CHECK_FORCE_FALLBACK:-0}" != 1 ] && command -v gtimeout >/dev/null 2>&1; then
    exec gtimeout "$CHECK_TIMEOUT" bash "$c" "$@"
  else
    # shellcheck disable=SC2016  # single quotes are deliberate: Perl expands its own variables.
    exec perl -e 'my $t = shift; my $owned = shift; my $pid = fork; die "fork failed" unless defined $pid; if (!$pid) { setpgrp(0, 0) unless $owned; exec @ARGV } my $group = $owned ? getpgrp(0) : $pid; my $stop = sub { $SIG{HUP} = $SIG{INT} = $SIG{TERM} = "IGNORE"; kill "TERM", -$group; select undef, undef, undef, 0.2; kill "KILL", -$group; waitpid $pid, 0; exit 124 }; local $SIG{ALRM} = $stop; local $SIG{HUP} = $stop; local $SIG{INT} = $stop; local $SIG{TERM} = $stop; alarm $t; waitpid $pid, 0; exit($? >> 8)' "$CHECK_TIMEOUT" "${FM_CHECK_OWNED_GROUP:-0}" bash "$c" "$@"
  fi
}

run_check() {
  ( run_check_process "$@" ) 2>/dev/null || true
}

FM_ACTIVE_CHECK_PID=
FM_ACTIVE_CHECK_PGID=
FM_CHECK_OUTPUT=
FM_CHECK_RESULT=
FM_CHECK_SIGNAL_PENDING=

fm_check_output_cleanup() {
  [ -z "$FM_CHECK_OUTPUT" ] || rm -f -- "$FM_CHECK_OUTPUT"
  FM_CHECK_OUTPUT=
}

fm_active_check_stop() {
  local pid=${FM_ACTIVE_CHECK_PID:-} pgid=${FM_ACTIVE_CHECK_PGID:-} i
  [ -n "$pid" ] || [ -n "$pgid" ] || return 0
  [ -z "$pgid" ] || kill -TERM -- "-$pgid" 2>/dev/null || true
  [ -z "$pid" ] || kill -TERM "$pid" 2>/dev/null || true
  i=0
  while [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null && [ "$i" -lt 20 ]; do
    sleep 0.01
    i=$((i + 1))
  done
  [ -z "$pgid" ] || kill -KILL -- "-$pgid" 2>/dev/null || true
  [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null || true
  [ -z "$pid" ] || wait "$pid" 2>/dev/null || true
  i=0
  while [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null && [ "$i" -lt 100 ]; do
    sleep 0.01
    i=$((i + 1))
  done
  if [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null; then
    return 1
  fi
  FM_ACTIVE_CHECK_PID=
  FM_ACTIVE_CHECK_PGID=
}

# Stop-signal dispositions, installed with the EXIT trap below. HUP and TERM
# keep bash's native fatal-signal handling, which runs watcher_cleanup through
# the EXIT trap and then exits on every supported bash. A trap body such as
# 'exit 1' is not reliable for them: bash 5.2 runs a pending trap inside the
# parse of the next command substitution, the body then fails to parse ("trap:
# line 2: unexpected EOF while looking for matching `)'", or nothing at all),
# and the signal is consumed, so a stop request could leave this watcher
# polling forever while its stopper waits (fixed upstream in bash 5.3). Bash
# 3.2 holds HUP and TERM until a running command substitution's child exits, so
# fm_backend_capture pane reads go through watcher_capture instead. INT keeps
# its trap because bash ignores a direct SIGINT while a child runs.
watcher_stop_signals() {
  trap - HUP TERM
  trap 'exit 1' INT
}

run_check_capture() {
  local pgid
  fm_check_output_cleanup
  FM_CHECK_RESULT=
  FM_CHECK_OUTPUT=$(mktemp "$STATE/.fm-check-output.XXXXXX") || return 1
  chmod 0600 "$FM_CHECK_OUTPUT" || { fm_check_output_cleanup; return 1; }
  FM_CHECK_SIGNAL_PENDING=
  # Defer stop signals only until the check's process group is recorded for
  # watcher_cleanup. Keep command substitutions out of this window: bash 5.2
  # can drop a trap that is pending when one is parsed (watcher_stop_signals).
  trap 'FM_CHECK_SIGNAL_PENDING=1' HUP INT TERM
  set -m
  ( FM_CHECK_OWNED_GROUP=1 run_check_process "$@" ) > "$FM_CHECK_OUTPUT" 2>/dev/null &
  FM_ACTIVE_CHECK_PID=$!
  FM_ACTIVE_CHECK_PGID=$FM_ACTIVE_CHECK_PID
  set +m
  watcher_stop_signals
  [ -z "$FM_CHECK_SIGNAL_PENDING" ] || exit 1
  pgid=$(ps -o pgid= -p "$FM_ACTIVE_CHECK_PID" 2>/dev/null | tr -d '[:space:]')
  if [ -n "$pgid" ] && [ "$pgid" != "$FM_ACTIVE_CHECK_PGID" ]; then
    fm_active_check_stop || true
    fm_check_output_cleanup
    return 1
  fi
  wait "$FM_ACTIVE_CHECK_PID" 2>/dev/null || true
  FM_ACTIVE_CHECK_PID=
  fm_active_check_stop || return 1
  FM_CHECK_RESULT=$(cat "$FM_CHECK_OUTPUT" 2>/dev/null || true)
  fm_check_output_cleanup
}

FM_CAPTURE_OUTPUT=
WATCHER_CAPTURE=

fm_capture_output_cleanup() {
  [ -z "$FM_CAPTURE_OUTPUT" ] || rm -f -- "$FM_CAPTURE_OUTPUT"
  FM_CAPTURE_OUTPUT=
}

# watcher_capture: fm_backend_capture into WATCHER_CAPTURE with its exit status.
# The read runs as a waited background process group rather than inside $(...),
# so a stop is not held for a blocked read (watcher_stop_signals). The group is
# recorded like a check's, so watcher_cleanup stops a read still in flight.
watcher_capture() {  # <backend> <target> <lines> [expected-label]
  local rc pgid
  fm_capture_output_cleanup
  WATCHER_CAPTURE=
  FM_CAPTURE_OUTPUT=$(mktemp "$STATE/.fm-capture-output.XXXXXX") || return 1
  FM_CHECK_SIGNAL_PENDING=
  trap 'FM_CHECK_SIGNAL_PENDING=1' HUP INT TERM
  # The group's stderr is redirected before the fork: bash 3.2 on macOS can
  # print a harmless "child setpgid ... Operation not permitted" race from the
  # child before the command's own redirections apply.
  set -m
  { fm_backend_capture "$@" < /dev/null > "$FM_CAPTURE_OUTPUT" & } 2>/dev/null
  FM_ACTIVE_CHECK_PID=$!
  FM_ACTIVE_CHECK_PGID=$FM_ACTIVE_CHECK_PID
  set +m
  watcher_stop_signals
  [ -z "$FM_CHECK_SIGNAL_PENDING" ] || exit 1
  pgid=$(ps -o pgid= -p "$FM_ACTIVE_CHECK_PID" 2>/dev/null | tr -d '[:space:]')
  if [ -n "$pgid" ] && [ "$pgid" != "$FM_ACTIVE_CHECK_PGID" ]; then
    fm_active_check_stop || true
    fm_capture_output_cleanup
    return 1
  fi
  wait "$FM_ACTIVE_CHECK_PID"
  rc=$?
  FM_ACTIVE_CHECK_PID=
  fm_active_check_stop || { fm_capture_output_cleanup; return 1; }
  WATCHER_CAPTURE=$(cat "$FM_CAPTURE_OUTPUT" 2>/dev/null || true)
  fm_capture_output_cleanup
  return "$rc"
}

# Collect notices from classified events and emit them only after the
# corresponding wake has been recorded.
collect_status_notifications() {  # <task> <events>
  local task=$1 events=$2 meta="$STATE/$1.meta" target line verb note category
  [ -n "$events" ] && [ "$(fm_backend_of_meta "$meta")" = herdr ] || return 0
  fm_meta_is_worker "$meta" || return 0
  target=$(fm_backend_target_of_meta "$meta") || return 0
  case "$target" in ?*:?*) ;; *) return 0 ;; esac
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    status_line_verb "$line" verb
    case "$verb" in
      needs-decision|captain-held) category=decision ;;
      blocked|failed|working|paused|resolved) continue ;;
      *)
        note=$line
        [ "$verb" != "done" ] || note=$(status_line_note "$line")
        case "$note" in
          'PR https://'*|'PR ready'*) category=ready ;;
          *) continue ;;
        esac
        ;;
    esac
    FM_STATUS_NOTIFICATIONS="$FM_STATUS_NOTIFICATIONS${target%%:*}"$'\t'"$category"$'\t'"$task"$'\n'
  done <<EOF
$events
EOF
}

send_status_notifications() {
  local session category task selected_session='' selected_category='' selected_task=''
  while IFS=$'\t' read -r session category task; do
    case "$category" in
      decision)
        selected_session=$session
        selected_category=$category
        selected_task=$task
        break
        ;;
      ready)
        if [ -z "$selected_category" ]; then
          selected_session=$session
          selected_category=$category
          selected_task=$task
        fi
        ;;
    esac
  done <<EOF
$FM_STATUS_NOTIFICATIONS
EOF
  case "$selected_category" in
    ready) notify_herdr_task "$selected_session" 'Firstmate: review ready' "$selected_task" "done" ;;
    decision) notify_herdr_task "$selected_session" 'Firstmate: decision needed' "$selected_task" request ;;
  esac
}

# 0 when any signaled status file carries a captain-relevant event in the bytes
# appended since this watcher last classified it. The start offset is the
# classified-position field in that file's .seen-* marker, and fm-classify-lib.sh's
# status-span contract owns both that format and what counts as actionable in
# the span. Reading the SPAN rather than the last line is what stops a later
# routine append - a `working:` note landing inside SIGNAL_GRACE below - from
# hiding the `needs-decision`, `blocked`, `failed`, or `done` event that arrived
# just before it: the .seen-* marker advances either way, so an event absorbed
# here is never re-read. Non-.status arguments (.turn-ended markers, which carry
# no verb) are skipped. A 1 here is NOT "benign" on its own: a no-verb signal,
# including a newly declared captain hold, still needs the authoritative working
# proof before it is benign.
# Also populates FM_SIGNAL_NEEDS_DECISION_FILES (space-separated status-file
# paths) with exactly the files whose newly classified span carries one of the
# decision-owned classes defined by the status-span contract. Stale and
# heartbeat rows retain their existing eligibility rules.
signal_files_actionable() {  # <status-file> ...
  local f task record rest endpoint ident needs_decision notification_events rc found=1
  FM_STATUS_NOTIFICATIONS=''
  FM_SIGNAL_SURFACE_ENDPOINTS=''
  FM_SIGNAL_NEEDS_DECISION_FILES=''
  for f in "$@"; do
    case "$f" in *.status) ;; *) continue ;; esac
    [ -e "$f" ] || [ -L "$f" ] || continue
    task=$(basename "$f"); task="${task%.status}"
    record=''; needs_decision=0
    status_span_first_actionable_record "$f" \
      "$(fm_wake_signal_seen_size "$STATE" "$f")" record needs_decision notification_events
    rc=$?
    [ "$rc" -eq 1 ] && [ -z "$record" ] && continue
    if [ "$rc" -eq 2 ]; then
      # Could not classify this log. Surface it rather than absorbing it, and
      # record NO classified endpoint for it below, so its content is classified
      # again once it is readable. The wake signature still advances, which is
      # what bounds this to one report per distinct file state.
      found=0
      continue
    fi
    endpoint=${record%%$'\t'*}; rest=${record#*$'\t'}; ident=${rest%%$'\t'*}
    FM_SIGNAL_SURFACE_ENDPOINTS="${FM_SIGNAL_SURFACE_ENDPOINTS}${f}"$'\t'"${endpoint}"$'\t'"${ident}"$'\n'
    if [ "$needs_decision" -eq 1 ]; then
      FM_SIGNAL_NEEDS_DECISION_FILES="${FM_SIGNAL_NEEDS_DECISION_FILES} ${f}"
    fi
    if [ "$rc" -eq 0 ] || [ "$needs_decision" -eq 1 ]; then
      collect_status_notifications "$task" "${notification_events:-}"
      found=0
    fi
  done
  return "$found"
}

# Surfaced-marker bookkeeping for the heartbeat backstop is owned by
# fm-push-transition-lib.sh because push and poll paths must write one format.
# Mark each actionable status log through the endpoint captured by the heartbeat
# scan. Called after the backstop enqueues its wake, so the same events are not
# re-surfaced by the next heartbeat.
mark_all_captain_relevant_surfaced() {
  local f endpoint ident rc=0
  while IFS=$(printf '\t') read -r f endpoint ident; do
    [ -n "$f" ] || continue
    if [ "$endpoint" = ERROR ]; then
      mark_surface_reported "$f" "$ident" || rc=1
    else
      mark_surfaced "$f" "$endpoint" "$ident" || rc=1
    fi
  done <<EOF
$FM_HEARTBEAT_SURFACE_ENDPOINTS
EOF
  return "$rc"
}

# Cheap heartbeat fleet-scan backstop. 0 if
# any status log carries a captain-relevant event past the position already
# surfaced to firstmate (.hb-surfaced-<task>). It walks every log rather than only
# those whose LAST line looks captain-relevant, because the event this backstop
# most needs to catch is precisely one a later routine append has already moved
# past. Pure detect, no side effects: the caller enqueues first, then marks
# surfaced. Because every captain-relevant signal/stale already marks itself
# surfaced when it wakes firstmate, this normally finds nothing and the heartbeat
# is absorbed; it surfaces only an event the per-wake path absorbed by mistake -
# the fail-safe backstop.
heartbeat_scan_finds_actionable() {
  local f task record rest endpoint ident notification_events rc found=1 sig marker
  FM_STATUS_NOTIFICATIONS=''
  FM_HEARTBEAT_SURFACE_ENDPOINTS=''
  for f in "$STATE"/*.status; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    fm_meta_is_worker "${f%.status}.meta" || continue
    task=$(basename "$f"); task="${task%.status}"
    record=''
    status_span_first_actionable_record "$f" "$(hb_surfaced_offset "$task")" record '' notification_events
    rc=$?
    [ "$rc" -eq 1 ] && [ -z "$record" ] && continue
    if [ "$rc" -eq 2 ]; then
      sig=$(status_observed_signature "$f")
      marker=$(_hb_surfaced_path "$task")
      status_presentation_marker_reported_matches "$marker" "$sig" && continue
      FM_HEARTBEAT_SURFACE_ENDPOINTS="${FM_HEARTBEAT_SURFACE_ENDPOINTS}${f}"$'\t'"ERROR"$'\t'"${sig}"$'\n'
      found=0
      continue
    fi
    endpoint=${record%%$'\t'*}; rest=${record#*$'\t'}; ident=${rest%%$'\t'*}
    FM_HEARTBEAT_SURFACE_ENDPOINTS="${FM_HEARTBEAT_SURFACE_ENDPOINTS}${f}"$'\t'"${endpoint}"$'\t'"${ident}"$'\n'
    if [ "$rc" -eq 0 ]; then
      collect_status_notifications "$task" "${notification_events:-}"
      found=0
    fi
  done
  return "$found"
}

# event_wait_or_sleep: the terminal wait of each supervision cycle. For a home
# with push-capable windows (herdr), it replaces the blind `sleep POLL` with a
# bounded wait on the backend's native transition stream, so a crew going
# `blocked` wakes the supervisor sub-second instead of after the stale-pane
# wedge timer. For every other home - no push-capable window, backend not
# capable, or the event path proven unreliable this process - it sleeps POLL,
# byte-for-byte today's behavior. The poll loop above still runs every cycle, so
# this only ever SHORTENS latency; it can never drop an escalation (the poll
# loop is the permanent fail-closed backstop). This preserves the single live
# supervision cycle: the reader is a short-lived subprocess of THIS watcher, not
# a second watcher, so every guard/beacon/arm/turn-end mechanism is unchanged.
event_wait_or_sleep() {
  local w b session first_backend="" first_session="" rec rc
  local windows=()
  while IFS= read -r w; do
    b=$(window_backend "$w")
    fm_backend_has_push "$b" || continue
    session=${w%%:*}
    if [ -z "$first_backend" ]; then first_backend=$b; first_session=$session; fi
    # One socket connection covers one backend+session; a home normally has a
    # single herdr session. A window in a different backend/session stays on the
    # poll path this cycle.
    if [ "$b" != "$first_backend" ] || [ "$session" != "$first_session" ]; then
      continue
    fi
    windows+=("$w")
  done < <(recorded_windows)

  if [ "${#windows[@]}" -eq 0 ]; then
    sleep "$POLL"
    return
  fi

  # Memoized capability probe (fm_backend_events_capable runs a heavy schema
  # read); re-probed only when the backend/session key changes.
  if [ "$_event_cap_key" != "$first_backend:$first_session" ]; then
    _event_cap_key="$first_backend:$first_session"
    if fm_backend_events_capable "$first_backend" "$first_session"; then
      _event_cap_ok=1
    else
      _event_cap_ok=0
    fi
    _event_cap_fails=0
  fi
  if [ "$_event_cap_ok" != 1 ]; then
    sleep "$POLL"
    return
  fi

  rec=$(FM_BACKEND_EVENTS_CAPABILITY_CONFIRMED=1 fm_backend_wait_transition "$first_backend" "$first_session" "$POLL" "$STATE" "${windows[@]}")
  rc=$?
  case "$rc" in
    0)
      _event_cap_fails=0
      handle_push_transition "$first_backend" "$first_session" "$rec"
      ;;
    2)
      # Event path unusable this cycle (connect/subscribe failure). Sleep the
      # budget and count toward the runtime-disable threshold; past it, drop to
      # pure polling for the rest of this watcher process.
      _event_cap_fails=$((_event_cap_fails + 1))
      [ "$_event_cap_fails" -ge "$EVENT_CAP_FAIL_MAX" ] && _event_cap_ok=0
      sleep "$POLL"
      ;;
    *)
      # 1: a clean full-budget wait with no actionable edge - the reader already
      # blocked ~POLL, so just continue; the next cycle re-scans.
      _event_cap_fails=0
      ;;
  esac
}

# --- Main entry: the runtime below runs only when this file is executed as a
# script. When sourced (unit tests loading the functions above), return here
# before acquiring the singleton lock or entering the blocking loop.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0
fi

# FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS is validated here, at arm time, and an
# unusable value refuses to arm. This is deliberately NOT symmetry with the
# tunables above, which this watcher only defaults and never validates. The
# reason is specific: every supervision cycle runs `fm-procevent.sh reconcile`
# with its output and exit status discarded, and reconcile refuses an unusable
# window by name before it launches anything. Under this watcher that refusal
# is invisible - every cycle would exit early, no source would ever start, and
# the whole home would sit disarmed while presenting as supervised. A watcher
# that refuses to arm is loud through an existing, independent, proven path:
# the liveness guard's WATCHER DOWN banner in firstmate's own session. The
# message shape is reconcile's own, so the operator reads one refusal in both
# places. The refusal goes to stdout because bin/fm-watch-arm.sh relays the
# child's stdout and recognises `watcher: FAILED` as the typed failure line.
if ! fm_procevent_launch_confirm_seconds >/dev/null; then
  echo "watcher: FAILED - FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS must be whole seconds from $FM_PROCEVENT_LAUNCH_CONFIRM_MIN_SECONDS to $FM_PROCEVENT_LAUNCH_CONFIRM_MAX_SECONDS"
  exit 1
fi

# evict_stalled_holder <pid>: retire a live lock holder whose beacon stalled past
# WATCHER_STALL_BOUND. The pid is signalled only while it still proves the
# lock's own recorded identity (fm_watcher_lock_matches_pid: this home, this
# script, and the starttime+cmdline proof the lock carries), so a recycled pid
# is never touched; TERM only, never KILL, and never a name or pattern match.
# Succeeds only once the holder has exited within the bounded wait.
evict_stalled_holder() {
  local pid=$1 i=0
  fm_watcher_lock_matches_pid "$STATE" "$WATCH_PATH" "$pid" "$FM_HOME" || return 1
  kill -TERM "$pid" 2>/dev/null || return 1
  while [ "$i" -lt 50 ] && fm_pid_alive "$pid"; do
    sleep 0.1
    i=$((i + 1))
  done
  ! fm_pid_alive "$pid"
}

EVICTED_PID=
EVICTED_BEAT_AGE=
BEAT="$STATE/.last-watcher-beat"
while ! fm_lock_try_acquire "$WATCH_LOCK"; do
  if [ -n "${FM_LOCK_HELD_PID:-}" ]; then
    if [ -e "$BEAT" ]; then
      beat_age=$(fm_path_age "$BEAT")
      if [ "$beat_age" -ge "$WATCHER_STALE_GRACE" ]; then
        # One eviction per arm: the retry re-reads the lock and beacon, so a
        # holder that exited leaves a dead-pid lock the normal reclaim takes,
        # and a rival arm that won first reads as a fresh running watcher.
        if [ -z "$EVICTED_PID" ] && [ "$beat_age" -ge "$WATCHER_STALL_BOUND" ] \
          && evict_stalled_holder "$FM_LOCK_HELD_PID"; then
          EVICTED_PID=$FM_LOCK_HELD_PID
          EVICTED_BEAT_AGE=$beat_age
          continue
        fi
        echo "watcher: lock held by live pid $FM_LOCK_HELD_PID but heartbeat is stale for ${beat_age}s (>${WATCHER_STALE_GRACE}s); inspect or stop that watcher before re-arming." >&2
        exit 1
      fi
    elif [ "$(fm_path_age "$WATCH_LOCK")" -ge "$WATCHER_STALE_GRACE" ]; then
      echo "watcher: lock held by live pid $FM_LOCK_HELD_PID but no heartbeat exists; inspect or stop that watcher before re-arming." >&2
      exit 1
    fi
    echo "watcher: already running pid $FM_LOCK_HELD_PID"
  else
    echo "watcher: already running"
  fi
  exit 0
done
if [ -n "$EVICTED_PID" ]; then
  echo "watcher: replaced stalled pid $EVICTED_PID (beacon ${EVICTED_BEAT_AGE}s past hard bound ${WATCHER_STALL_BOUND}s)"
fi
WATCHER_RECOVERY_PENDING=0
if [ -n "${FM_LOCK_RECOVERED_PID:-}" ]; then
  WATCHER_RECOVERY_PENDING=1
fi
# A cycle that continues one a confirmed take-over just stopped
# (bin/fm-watch-arm.sh --take-over) is not a re-arm after a gap, so it leaves an
# announced episode announced exactly as a foreground checkpoint does
# (docs/watcher-continuity.md "Announcement").
if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" != 1 ] \
  && [ "${FM_WATCH_FOREGROUND_CHECKPOINT:-0}" != 1 ] \
  && [ "${FM_WATCH_TAKEN_OVER_CYCLE:-0}" != 1 ]; then
  if ! fm_recovery_marker_reopen_announced "$WATCHER_DOWNTIME_MARKER"; then
    echo "watcher: recovery state could not be reopened safely; retaining stale lock evidence" >&2
    exit 1
  fi
fi
if ! fm_recovery_marker_arm_check "$WATCHER_DOWNTIME_MARKER"; then
  echo "watcher: recovery state could not be consumed safely; retaining stale lock evidence" >&2
  exit 1
fi
if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" = 1 ]; then
  WATCHER_RECOVERY_PENDING=0
elif [ "$FM_RECOVERY_MARKER_ACTION" = recover ]; then
  WATCHER_RECOVERY_PENDING=1
fi






PR_POLL_CONTROL_LOCK=
PR_POLL_PUBLISH_LOCK=

pr_poll_control_release() {
  [ -z "$PR_POLL_CONTROL_LOCK" ] || fm_lock_release "$PR_POLL_CONTROL_LOCK" || return 1
  PR_POLL_CONTROL_LOCK=
}

pr_poll_publish_release() {
  [ -z "$PR_POLL_PUBLISH_LOCK" ] || fm_lock_release "$PR_POLL_PUBLISH_LOCK" || return 1
  PR_POLL_PUBLISH_LOCK=
}

watcher_cleanup() {
  local cleanup_status=0 owns_lock=0 transition=release-lock
  pr_poll_publish_release || cleanup_status=1
  pr_poll_control_release || cleanup_status=1
  if [ "$(cat "$WATCH_LOCK/pid" 2>/dev/null || true)" = "${WATCHER_PID:-}" ]; then
    owns_lock=1
    if [ "${WATCHER_RECOVERY_PENDING:-0}" -eq 1 ] \
      && [ "${FM_WATCH_DELIVERED_REASON:-}" = "check: rearm-resurface" ]; then
      transition=release-lock-existing
    fi
  fi
  fm_active_check_stop || cleanup_status=1
  fm_check_output_cleanup
  fm_capture_output_cleanup
  fm_custom_check_snapshot_cleanup
  if [ "$owns_lock" -eq 1 ] \
    && ! fm_recovery_transition "$WATCHER_DOWNTIME_MARKER" "$transition" "$WATCH_LOCK" \
      downtime "$CLEANUP_LOCK_BOUND"; then
    echo "watcher: recovery state could not be persisted; retaining stale lock evidence" >&2
    cleanup_status=1
  fi
  return "$cleanup_status"
}
trap watcher_cleanup EXIT
watcher_stop_signals
# This watcher's own pid, as recorded in the lock by fm_lock_claim (which writes
# ${BASHPID:-$$} from this same main shell). Read directly, never via a command
# substitution, so it matches the stored holder pid for the self-eviction check.
WATCHER_PID=${BASHPID:-$$}
printf '%s\n' "$FM_HOME" > "$WATCH_LOCK/fm-home" || true
printf '%s\n' "$WATCH_PATH" > "$WATCH_LOCK/watcher-path" || true
# shellcheck disable=SC2034 # Consumed by wake() in the separately linted transition owner.
FM_WATCH_DELIVERY_PID=$WATCHER_PID
FM_WATCH_DELIVERY_IDENTITY=$(fm_pid_identity "$WATCHER_PID" 2>/dev/null || true)
printf '%s\n' "$FM_WATCH_DELIVERY_IDENTITY" > "$WATCH_LOCK/pid-identity" 2>/dev/null || true

[ -e "$STATE/.last-heartbeat" ] || touch "$STATE/.last-heartbeat"

# A merged poll may have queued its terminal wake and then lost the process
# between receipt publication and fixed-path removal.
# Finish only identity-bound retirement receipts before any check can run.
if ! fm_pr_poll_retirement_recover_all "$STATE" "$SCRIPT_DIR/fm-pr-poll.sh"; then
  reason="check: rejected unauthenticated PR poll retirement receipts:$FM_PR_POLL_RETIREMENT_REJECTED"
  fm_wake_append check pr-poll-retirement "$reason" || exit 1
  touch "$STATE/.last-check"
  wake "$reason"
fi

# Shared by both the first-notification and already-notified paths below so
# the retirement sequence (bin/fm-pr-lib.sh) is stated once.
retire_merged_pr_poll() {  # <id>
  local id=$1
  if fm_pr_poll_retirement_publish "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" merged; then
    fm_pr_poll_retirement_recover_one "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" \
      || triage_log "merged PR poll retirement remains recoverable for $id"
  else
    triage_log "merged PR poll retirement deferred because its canonical snapshot changed for $id"
  fi
}

# A poll armed before a state volume remount can fail capture only because its
# registration names the old device number; bin/fm-pr-lib.sh
# fm_pr_poll_registration_rerecord_device owns the proof and the rewrite.
# Returns 0 when a re-record was attempted under the control lock, so the caller
# captures again whatever the outcome: a concurrent re-arm may have published a
# valid poll instead, and the strict capture decides either way.
rerecord_device_shifted_pr_poll() {  # <id>
  local id=$1
  fm_pr_poll_registration_device_shifted "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" || return 1
  PR_POLL_CONTROL_LOCK="$STATE/.control-$id.lock"
  fm_lock_acquire_wait "$PR_POLL_CONTROL_LOCK" || exit 1
  PR_POLL_PUBLISH_LOCK="$STATE/.pr-poll-publish-$id.lock"
  fm_lock_acquire_wait "$PR_POLL_PUBLISH_LOCK" || exit 1
  if fm_pr_poll_registration_rerecord_device "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; then
    triage_log "re-recorded PR poll identity for $id after its state volume device number changed"
  else
    triage_log "PR poll identity for $id was not re-recorded; the locked proof or rewrite did not hold"
  fi
  pr_poll_publish_release || exit 1
  pr_poll_control_release || exit 1
  return 0
}

# wake() passes its output status; either result releases the selection lock.
recovery_surface_after_output() {
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
}

resurface_after_downtime() {
  # Handling successors already have a predecessor-delivered wake on the way.
  # Re-announcing from this cycle is what turned a lost handshake into an
  # unbounded recovery loop; stay in the poll loop and supervise instead.
  if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" = 1 ]; then
    return 0
  fi
  if [ "$WATCHER_RECOVERY_PENDING" -ne 1 ]; then
    if ! fm_recovery_marker_arm_check_locked "$WATCHER_DOWNTIME_MARKER"; then
      fm_lock_release "$FM_WAKE_QUEUE_LOCK"
      echo "watcher: recovery state could not be consumed safely" >&2
      exit 1
    fi
    [ "$FM_RECOVERY_MARKER_ACTION" = recover ] || return 0
  fi
  # shellcheck disable=SC2034 # Consumed by wake() in the transition owner.
  FM_WAKE_POST_OUTPUT_ACTION=recovery_surface_after_output
  wake "check: rearm-resurface"
}

while :; do
  # Home-gone exit: a deleted home, state directory, or code root means this
  # watcher's world is gone (a torn-down temporary home or a discarded
  # disposable checkout). Exit with a logged reason rather than writing state
  # into nothing, or into a live home from a checkout that no longer exists.
  # A detached helper this watcher started (such as reconcile)
  # can recreate a deleted state directory before the next poll, so a lock
  # with no holder at all is read as the same teardown: only a fresh watcher
  # ever recreates the lock, and that case is the self-eviction below.
  # Scoped to this process alone: no other watcher is signalled.
  if [ "$WATCH_HOME_EXISTED" -eq 1 ] && [ ! -d "$FM_HOME" ]; then
    echo "watcher: exiting - home no longer exists: $FM_HOME" >&2
    exit 1
  elif [ ! -d "$STATE" ]; then
    echo "watcher: exiting - state directory no longer exists: $STATE" >&2
    exit 1
  elif [ ! -e "$WATCH_LOCK/pid" ]; then
    echo "watcher: exiting - state directory was torn down (singleton lock removed): $STATE" >&2
    exit 1
  elif [ ! -d "$SCRIPT_DIR" ]; then
    echo "watcher: exiting - code root no longer exists: $SCRIPT_DIR" >&2
    exit 1
  fi

  # Self-eviction: if the singleton lock no longer names this process, a second
  # watcher has taken over (e.g. a transient duplicate from a racy arm). Stand
  # down so the rightful singleton continues alone. The EXIT trap's release
  # no-ops because the lock pid is not ours, so the survivor's lock is untouched.
  # This makes any duplicate self-resolve within one poll instead of persisting
  # and doubling every wake.
  if [ "$(cat "$WATCH_LOCK/pid" 2>/dev/null || true)" != "$WATCHER_PID" ]; then
    exit 0
  fi

  # Liveness beacon for fm-guard.sh: a fresh mtime here means a watcher is
  # alive. Supervision scripts warn when this goes stale with tasks in flight.
  touch "$STATE/.last-watcher-beat"

  # Opt-in fleet activity ledger (docs/fleet-ledger.md): pick up newly appended
  # status lines before this cycle can exit on a wake. Off costs one file test.
  [ ! -e "$CONFIG/fleet-ledger" ] || FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE FM_CONFIG_OVERRIDE=$CONFIG "$SCRIPT_DIR/fm-fleet-ledger.sh" capture || true

  # Process-to-event liveness repair. This never discovers a result by polling:
  # each registered source has its own child blocking on that source, and this
  # only republishes results already captured durably and restarts a source
  # whose owner is gone. It is a no-op with nothing registered.
  if [ -d "$STATE/procevent" ]; then
    FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-procevent.sh" reconcile >/dev/null 2>&1 || true
  fi
  # Then deliver any queued-but-unsurfaced result, including one a runner
  # published while this watcher was between cycles.
  # Select specialized delivery and generic recovery from the same snapshot.
  # An append publishes downtime before its queue row; observing those across
  # separate locks can announce recovery and then repeat the row on a successor.
  fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK" || continue
  procevent_surface_queued
  resurface_after_downtime
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"

  context_rotation_scan

  # The existing poll loop also owns the bounded inactive-outcome cadence.
  # This is mechanical and silent unless a durable terminal-outcome obligation
  # was created, so quiet cycles never wake firstmate or consume model tokens.
  inactive_out=
  if inactive_out=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-inactive-reconcile.sh" scan 2>/dev/null); then
    if [ -n "$inactive_out" ]; then
      wake "check: inactive-outcome"
    fi
  else
    triage_log "inactive-outcome reconciliation unavailable"
  fi

  # Slow per-task checks (firstmate writes these, e.g. a merged-PR poll).
  # Time-based via .last-check mtime so the cadence survives watcher restarts.
  # Evaluated BEFORE the signal scan: wake() exits the cycle, so a check placed
  # after the signal scan would be starved whenever a chatty sibling crewmate
  # keeps producing signals - the slow poll (e.g. merge detection) would then
  # never run until the fleet went quiet. Checks are due only every
  # CHECK_INTERVAL, so most cycles skip this block and fall straight through.
  if [ "$(age_of "$STATE/.last-check")" -ge "$CHECK_INTERVAL" ]; then
    rejected_checks=
    contribution_check_output=
    for c in "$STATE"/*.check.sh; do
      [ -e "$c" ] || continue
      is_pr_poll=0
      if [ "$(basename "$c")" = x-watch.check.sh ]; then
        rejected_checks="$rejected_checks $c"
        continue
      else
        id=$(basename "$c" .check.sh)
        fm_meta_is_worker "$STATE/$id.meta" || continue
        if fm_pr_poll_snapshot_capture "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" \
          || { rerecord_device_shifted_pr_poll "$id" \
            && fm_pr_poll_snapshot_capture "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; }; then
          is_pr_poll=1
          provider=$FM_PR_POLL_SNAPSHOT_PROVIDER
          url=$FM_PR_POLL_SNAPSHOT_URL
          host=$FM_PR_POLL_SNAPSHOT_HOST
          path=$FM_PR_POLL_SNAPSHOT_PATH
          number=$FM_PR_POLL_SNAPSHOT_NUMBER
          PR_POLL_CONTROL_LOCK="$STATE/.control-$id.lock"
          fm_lock_acquire_wait "$PR_POLL_CONTROL_LOCK" || exit 1
          if ! fm_pr_poll_snapshot_matches "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; then
            pr_poll_control_release || exit 1
            triage_log "PR poll for $id changed before its validated check; skipping the stale snapshot"
            continue
          fi
          run_check_capture "$SCRIPT_DIR/fm-pr-poll.sh" --validated \
            "$provider" "$url" "$host" "$path" "$number" || exit 1
          out=$FM_CHECK_RESULT
        elif fm_custom_check_snapshot_prepare "$STATE" "$id"; then
          custom_snapshot=$FM_CUSTOM_CHECK_SNAPSHOT
          run_check_capture "$custom_snapshot" || exit 1
          out=$FM_CHECK_RESULT
          fm_custom_check_snapshot_cleanup
        else
          fm_custom_check_snapshot_cleanup
          rejected_checks="$rejected_checks $c"
          continue
        fi
      fi
      if [ -n "$out" ]; then
        if [ "$(basename "$c")" = contributions.check.sh ]; then
          contribution_check_output=
          contribution_check_diagnostics=
          while IFS= read -r contribution_check_line; do
            case "$contribution_check_line" in
              'contribution-wake: check: contributions '*)
                contribution_check_output="${contribution_check_output}${contribution_check_line#contribution-wake: }"$'\n'
                ;;
              *) contribution_check_diagnostics="${contribution_check_diagnostics}${contribution_check_line}"$'\n' ;;
            esac
          done <<EOF
$out
EOF
          if [ -n "$contribution_check_diagnostics" ]; then
            out=${contribution_check_diagnostics%$'\n'}
          elif [ -n "$contribution_check_output" ]; then
            continue
          fi
        fi
        reason="check: $c: $out"
        if [ "$is_pr_poll" -eq 1 ] && [ "$out" = merged ]; then
          if ! fm_merge_authority_read "$STATE" "$id" \
              "$provider" "$host" "$path" "$number"; then
            triage_log "no matching persisted merge authority for $id; recording an external merge outcome"
          fi
          merge_authority=$FM_MERGE_AUTHORITY
          merge_authority_record_identity=$FM_MERGE_AUTHORITY_RECORD_IDENTITY
          merge_outcome_rc=0
          fm_merge_outcome_report "$FM_HOME" "$STATE" "$id" "$url" poll \
            "$merge_authority" || merge_outcome_rc=$?
          if [ "$merge_outcome_rc" -ne 0 ]; then
            triage_log "merge outcome for $id could not be recorded (rc=$merge_outcome_rc)"
            exit 1
          fi
          if [ -n "$merge_authority_record_identity" ] \
            && ! fm_merge_authority_remove_if_matches "$STATE" "$id" \
              "$provider" "$host" "$path" "$number" "$merge_authority" \
              "$merge_authority_record_identity"; then
            triage_log "published merge outcome for $id but could not retire its authority record"
            exit 1
          fi
          retire_merged_pr_poll "$id"
          pr_poll_control_release || exit 1
          touch "$STATE/.last-check"
          if [ "$FM_MERGE_OUTCOME_ALREADY_RECORDED" = true ]; then
            triage_log "absorbed duplicate merged PR poll result for $id"
            continue
          fi
          wake "$reason"
        fi
        pr_poll_control_release || exit 1
        fm_wake_append check "$c" "$reason" || exit 1
        touch "$STATE/.last-check"
        wake "$reason"
      fi
      pr_poll_control_release || exit 1
    done
    if [ -n "$rejected_checks" ]; then
      reason="check: rejected unauthenticated state checks:$rejected_checks"
      fm_wake_append check unauthenticated-state-checks "$reason" || exit 1
      touch "$STATE/.last-check"
      wake "$reason"
    fi
    touch "$STATE/.last-check"
    if [ -n "$contribution_check_output" ]; then
      wake "$contribution_check_output"
    fi
  fi

  # On the first changed signal, linger one grace period and re-scan before
  # classifying: a crewmate's final status write and the same turn's turn-end
  # hook land seconds apart, and reporting them as separate actionable wakes
  # costs a full firstmate turn each. The re-scan also picks up a newer
  # signature for an already-pending file (last write wins below).
  pending=$(scan_signals)
  if [ -n "$pending" ]; then
    sleep "$SIGNAL_GRACE"
    pending=$(printf '%s\n%s' "$pending" "$(scan_signals)")

    files=""
    while IFS=$(printf '\t') read -r sf sig f; do
      [ -n "$sf" ] || continue
      case " $files " in *" $f "*) ;; *) files="$files $f" ;; esac
    done <<EOF
$pending
EOF
    reason="signal:$files"
    CONTEXT_ROTATION_WAKE=''
    # shellcheck disable=SC2086  # $files is a space-separated status-path list (ids carry no spaces)
    context_rotation_signal_events $files
    # See docs/architecture.md for signal absorption. Check the whole new status
    # span first so an actionable event wins even if later lines look routine.
    # The || ordering also avoids gathering per-task evidence, including a
    # bounded no-mistakes call, for batches that already need to surface.
    FM_SIGNAL_SURFACE_ENDPOINTS=''
    FM_SIGNAL_NEEDS_DECISION_FILES=''
    # shellcheck disable=SC2086  # $files is a space-separated status-path list (ids carry no spaces)
    signal_files_actionable $files
    signal_actionable=$?
    # A decision-owned file's queued row payload is marked "needs-decision:"
    # instead of the ordinary "signal:" below (other files in the same batch
    # keep the ordinary payload). The wake reason line itself, and every
    # harness-arm consumer that pattern-matches it, stays byte-identical -
    # only the per-row payload changes.
    # shellcheck disable=SC2086  # same space-separated status-path list
    if [ "$signal_actionable" -eq 0 ] \
      || ! signal_crew_absorbable $files; then
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        file_reason="$reason"
        case " $FM_SIGNAL_NEEDS_DECISION_FILES " in *" $f "*) file_reason="needs-decision:$files" ;; esac
        fm_wake_append signal "$(basename "$f")" "$file_reason" || exit 1
      done <<EOF
$pending
EOF
      # The wake signature advances for every file in this batch, including one
      # whose span could not be classified: it has now been reported, and this is
      # what bounds an unreadable log to one report per distinct file state. Only
      # a SUCCESSFULLY classified log commits a classification position below, so
      # an unreadable log's content is still classified once it becomes readable.
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        case "$f" in
          *.status)
            fm_wake_status_reported_commit "$STATE" "$f" "$sig" || true
            mark_surface_reported "$f" "$sig" || true
            ;;
          *) printf '%s' "$sig" > "$sf" ;;
        esac
      done <<EOF
$pending
EOF
      while IFS=$(printf '\t') read -r f surface_end surface_ident; do
        [ -n "$f" ] || continue
        fm_wake_status_seen_commit "$STATE" "$f" "$surface_end" "$surface_ident" || true
        mark_surfaced "$f" "$surface_end" "$surface_ident"
      done <<EOF
$FM_SIGNAL_SURFACE_ENDPOINTS
EOF
      FM_SIGNAL_BACKGROUND_WAIT_TASKS=''
      FM_SIGNAL_PROGRESS_TASKS=''
      # shellcheck disable=SC2086  # same space-separated status-path list
      background_wait_record $files
      # shellcheck disable=SC2086  # same space-separated status-path list
      progress_record $files
      send_status_notifications
      wake "$reason"
    else
      # shellcheck disable=SC2086  # same space-separated status-path list
      background_wait_record $files
      # shellcheck disable=SC2086  # same space-separated status-path list
      progress_record $files
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        case "$f" in *.status) ;; *) printf '%s' "$sig" > "$sf" ;; esac
      done <<EOF
$pending
EOF
      signal_commit_error=0
      while IFS=$(printf '\t') read -r f surface_end surface_ident; do
        [ -n "$f" ] || continue
        fm_wake_status_seen_commit "$STATE" "$f" "$surface_end" "$surface_ident" \
          || signal_commit_error=1
      done <<EOF
$FM_SIGNAL_SURFACE_ENDPOINTS
EOF
      if [ "$signal_commit_error" -ne 0 ]; then
        while IFS=$(printf '\t') read -r sf sig f; do
          [ -n "$sf" ] || continue
          fm_wake_append signal "$(basename "$f")" "$reason" || exit 1
        done <<EOF
$pending
EOF
        wake "$reason"
      fi
      [ -z "$FM_SIGNAL_BACKGROUND_WAIT_TASKS" ] \
        || triage_log "background wait (idle worker still running background work): $FM_SIGNAL_BACKGROUND_WAIT_TASKS"
      [ -z "$FM_SIGNAL_DONE_TRAILING_TASKS" ] \
        || triage_log "turn-end trailing an already-surfaced done: $FM_SIGNAL_DONE_TRAILING_TASKS"
      [ -z "$FM_SIGNAL_PROGRESS_TASKS" ] \
        || triage_log "routine progress (bounded recheck armed): $FM_SIGNAL_PROGRESS_TASKS"
      triage_log "absorbed benign $reason"
      [ -z "$CONTEXT_ROTATION_WAKE" ] || wake "$CONTEXT_ROTATION_WAKE"
    fi
  fi

  # Herdr uses agent status and the native blocked transition handler.
  while IFS= read -r w; do
    task=$(window_to_task "$w" "$STATE")
    [ -z "$task" ] || inbox_steer_check "$w" "$task"
    # The CI adapter owns liveness and actionable outcomes, including restart
    # repair. An unchanged parked worker needs no pane-stale recheck as well.
    if [ -n "$task" ] && fm_procevent_ci_waiting "$STATE" "$task" "$FM_ROOT"; then
      continue
    fi
    [ -z "$task" ] || [ ! -e "$STATE/.progress-$task" ] || progress_recheck "$w" "$task"
    key=$(window_key "$w")
    last=$(status_declared_wait_line "$STATE/$task.status")
    if ! status_is_paused_or_captain_held "$last" && [ -e "$STATE/.paused-$key" ]; then
      clear_pause_tracking "$key"
    fi
    backend=$(window_backend "$w")
    if [ "$backend" = herdr ]; then
      fm_backend_source herdr || continue
      transition=$(fm_backend_herdr_check_transition "$STATE" "${w%%:*}" "${w#*:}")
      transition_rc=$?
      if [ "$transition_rc" -eq 3 ]; then
        clear_background_wait "$task"
        if ! stopped_finished_endpoint "$task"; then
          wedge_dead_record "$w" "$STATE/.stale-since-$key" "$task" 0 "$w" "$task" \
            "$transition"
        fi
      elif status_is_paused_or_captain_held "$last"; then
        clear_background_wait "$task"
        handle_paused_stale "$w" "$task"
      elif [ "$transition_rc" -eq 0 ]; then
        handle_push_transition herdr "${w%%:*}" "$transition"
      fi
      [ -z "$task" ] || [ ! -e "$STATE/.bgwait-$task" ] || handle_background_wait_stale "$w" "$task"
      continue
    fi
    # A legacy record from a removed backend (including tmux) has no supported
    # staleness source; crew state reports it and teardown refuses it.
  done < <(recorded_windows)

  # Heartbeat: the watcher runs a cheap fleet-scan at a regular cadence no matter
  # what. Time-based via .last-heartbeat mtime; interval doubles per consecutive
  # no-change heartbeat (idle fleet) up to HEARTBEAT_MAX, and resets on any
  # surfaced non-heartbeat wake.
  streak=$(cat "$STATE/.heartbeat-streak" 2>/dev/null || echo 0)
  [ "$streak" -gt 12 ] && streak=12
  hb=$(( HEARTBEAT * (1 << streak) ))
  [ "$hb" -gt "$HEARTBEAT_MAX" ] && hb=$HEARTBEAT_MAX
  if [ "$(age_of "$STATE/.last-heartbeat")" -ge "$hb" ]; then
    # Triage: a heartbeat is benign unless the cheap fleet-scan turns up a
    # captain-relevant status the per-wake path missed. Absorb the no-change
    # case (advance the schedule and back off exactly as wake() would, without
    # exiting).
    if heartbeat_scan_finds_actionable; then
      # Backstop: a captain-relevant event the per-wake path absorbed by mistake.
      # Enqueue first, then record every status log surfaced through its end so the
      # next heartbeat does not re-fire it (enqueue-before-suppress preserved);
      # this wake sends firstmate to the whole fleet, so every log is read.
      fm_wake_append heartbeat heartbeat heartbeat || exit 1
      touch "$STATE/.last-heartbeat"
      mark_all_captain_relevant_surfaced || true
      send_status_notifications
      wake "heartbeat"
    else
      if ! mark_all_captain_relevant_surfaced; then
        fm_wake_append heartbeat heartbeat heartbeat || exit 1
        touch "$STATE/.last-heartbeat"
        wake "heartbeat"
      fi
      touch "$STATE/.last-heartbeat"
      echo $(( $(cat "$STATE/.heartbeat-streak" 2>/dev/null || echo 0) + 1 )) > "$STATE/.heartbeat-streak"
      triage_log "absorbed heartbeat (no captain-relevant change)"
    fi
  fi

  # The tracked agy command ends when its home becomes idle. Sweep first so
  # already-observed status and check results keep their ordinary delivery.
  if [ "${FM_WATCH_EXIT_WHEN_IDLE:-0}" = 1 ] && ! fm_supervision_needed "$STATE"; then
    wake "$FM_SUP_IDLE_NOTICE"
  fi

  # Terminal wait: a bounded native-event wait for push-capable homes (herdr),
  # else the blind poll sleep. See event_wait_or_sleep.
  event_wait_or_sleep
done
