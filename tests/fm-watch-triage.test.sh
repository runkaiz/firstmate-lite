#!/usr/bin/env bash
# tests/fm-watch-triage.test.sh - the always-on wake triage built into
# bin/fm-watch.sh and the shared classifier (bin/fm-classify-lib.sh). The watcher
# now absorbs the benign majority of wakes in bash and exits ONLY on an actionable
# wake, so firstmate's LLM re-arms once per actionable event instead of once per
# wake. These tests cover the classifier predicates as pure functions, then drive
# a real fm-watch.sh subprocess to assert the behavioral contract:
# provably-working no-verb wakes absorbed (no exit, no queue entry, suppressor
# advanced, beacon fresh), stopped-crew no-verb wakes surfaced (queue + exit),
# provably-working stale panes absorbed-then-escalated past the threshold,
# terminal-looking stale status lines overridden by an active run, the heartbeat
# backstop fail-safe, and afk coherence (no double-triage while the away-mode
# daemon owns supervision).
#
# Daemon-side classification/injection lives in fm-daemon.test.sh; watcher/lock
# liveness in fm-watcher-lock.test.sh; the durable-queue safety matrix in
# fm-wake-queue.test.sh.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-classify-lib.sh"

WATCH="$ROOT/bin/fm-watch.sh"
DRAIN="$ROOT/bin/fm-wake-drain.sh"

TMP_ROOT=$(fm_test_tmproot fm-watch-triage-tests)

ack_stopped_cycle() {  # <state>
  local state=$1 err sequence generation
  err="$state/.test-cycle-drain.err"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2> "$err" || return 1
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$err")
  rm -f "$err"
  [ -n "$sequence" ] && [ -n "$generation" ] || return 1
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" \
    --recovery-generation "$generation"
}

# Common watcher knobs: tight poll/grace, no check or heartbeat cadence unless a
# test overrides them, so a test only exercises the path it targets. FM_CREW_STATE_BIN
# points at the case's hermetic fake fm-crew-state.sh (installed by make_case) so the
# absorb-only-when-provably-working triage reads a canned verdict; a test fixes that
# verdict via FM_FAKE_CREW_STATE in its environment before calling watch_bg.
watch_bg() {  # <state> <fakebin> <out> [extra env assignments...]
  local state=$1 fakebin=$2 out=$3
  shift 3
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    "$@" "$WATCH" > "$out" &
}

# Wait up to <limit> 0.1s ticks while <pid> stays alive; 0 if still alive, 1 if it died.
wait_live() {
  local pid=$1 limit=${2:-30} i=0
  while [ "$i" -lt "$limit" ]; do
    kill -0 "$pid" 2>/dev/null || return 1
    sleep 0.1
    i=$((i + 1))
  done
  return 0
}

# Wait until <pid>'s watcher has completed a whole poll cycle, or exited first.
# A fixed wait_live budget only proves the process is still ALIVE: fm-watch.sh
# does bounded startup work (the recovery-marker snapshot, lock acquisition)
# before its first stale scan, so on a loaded
# machine a short fixed budget can reap a round before the cycle it asserts on
# ever ran - and then every "no wake, no marker" assertion passes vacuously
# while every "marker written" assertion fails spuriously.
# The liveness beacon is touched at the TOP of every poll, so this drops any
# beacon left by an earlier round, waits for THIS watcher to write a fresh one
# (some poll's top), then waits for that one to advance (the next poll's top) -
# and the whole cycle in between is what the caller's assertions describe.
# 0 if the watcher is still alive after a completed cycle, 1 if it exited.
wait_poll_cycle() {  # <state> <pid> [limit-ticks]
  local state=$1 pid=$2 limit=${3:-300} beat first now i=0
  beat="$state/.last-watcher-beat"
  rm -f "$beat"
  first=""
  while [ "$i" -lt "$limit" ]; do
    kill -0 "$pid" 2>/dev/null || return 1
    first=$(file_mtime "$beat")
    [ -n "$first" ] && break
    sleep 0.1
    i=$((i + 1))
  done
  while [ "$i" -lt "$limit" ]; do
    kill -0 "$pid" 2>/dev/null || return 1
    now=$(file_mtime "$beat")
    if [ -n "$now" ] && [ "$now" != "$first" ]; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# Every wait_for_exit budget in this file is 100 ticks (10s), not because any
# watcher takes that long to decide, but because fm-watch.sh does bounded
# startup work before its first poll: a tighter budget reaps the process while
# it is still starting and reports a spurious "did not surface" failure. A
# generous budget can only remove that false negative - a watcher that never
# exits still fails the assertion when the budget runs out.
wait_numeric_file() {
  local file=$1 limit=${2:-30} i=0 value
  while [ "$i" -lt "$limit" ]; do
    value=$(cat "$file" 2>/dev/null || true)
    case "$value" in
      ''|*[!0-9]*) ;;
      *) return 0 ;;
    esac
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# Portable mtime in epoch seconds. Platform-detected, never the `stat -f || stat -c`
# fallback (which writes a partial filesystem dump on Linux; see fm-watch.sh).
file_mtime() {
  if [ "$(uname)" = Darwin ]; then stat -f %m "$1" 2>/dev/null; else stat -c %Y "$1" 2>/dev/null; fi
}

# Set <file>'s mtime to exactly <epoch> seconds, for aging a busy-turn marker by
# a precise amount (touch -t takes a local-time stamp, not an epoch, on both
# platforms, so convert via BSD `date -r` or GNU `date -d @`).
set_mtime() {  # <epoch> <file>
  local epoch=$1 f=$2 stamp
  if stamp=$(date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null); then
    touch -t "$stamp" "$f"
  else
    stamp=$(date -d "@$epoch" +%Y%m%d%H%M.%S)
    touch -t "$stamp" "$f"
  fi
}

# Signature a primed .seen-* marker must hold so the per-poll signal scan does not
# fire on a pre-existing status (mirrors fm-watch.sh's stat_sig exactly).
seen_sig() {
  local reported size ident
  case "$1" in
    *.status)
      reported=$(status_observed_signature "$1")
      size=$(size_of "$1")
      ident=$(_fm_open_decisions_file_ident "$1")
      printf 'v2\t%s\t%s@%s' "$reported" "$size" "$ident"
      ;;
    *)
      bash -c '. "$1"; fm_wake_signal_sig "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$1"
      ;;
  esac
}

# Stop an owned watcher. TERM must end it through its EXIT cleanup, so one still
# alive after the file's standard 100-tick budget fails the case here, with the
# process evidence wait_for_exit prints, instead of an unbounded wait hanging
# the whole suite until the CI job timeout.
reap() {
  local rc
  kill "$1" 2>/dev/null || true
  wait_for_exit "$1" 100
  rc=$?
  [ "$rc" -ne 124 ] || fail "watcher pid $1 did not exit within 10s of TERM"
}

# --- pure classifier predicates (fm-classify-lib.sh) ------------------------

size_of() { LC_ALL=C wc -c < "$1" | tr -d '[:space:]'; }

test_status_span_actionable_classifier() {
  local dir state offset
  dir=$(make_case classify-signal); state="$dir/state"
  printf 'working: step 1\nworking: step 2\n' > "$state/a.status"
  status_span_has_actionable "$state/a.status" 0 && fail "benign working: span classified actionable"
  printf 'working: x\nneeds-decision: pick A or B\n' > "$state/b.status"
  status_span_has_actionable "$state/b.status" 0 || fail "captain-relevant span classified benign"
  # A failure and a merge result are captain-relevant and must always wake.
  printf 'failed: build broke on main\n' > "$state/d.status"
  status_span_has_actionable "$state/d.status" 0 || fail "a failed: line was not actionable"
  printf 'merged\n' > "$state/e.status"
  status_span_has_actionable "$state/e.status" 0 || fail "a legacy merged line was not actionable"
  # An offset past the whole log has nothing left to classify: an event already
  # classified must not re-fire on the next append.
  offset=$(size_of "$state/b.status")
  status_span_has_actionable "$state/b.status" "$offset" \
    && fail "an already-classified needs-decision re-fired from its own end offset"
  printf 'working: tidying up\n' >> "$state/b.status"
  status_span_has_actionable "$state/b.status" "$offset" \
    && fail "a routine append after a classified decision was classified actionable"
  # An unusable offset (absent, malformed, or past a truncated log) reads the
  # whole file rather than losing the events it cannot account for.
  status_span_has_actionable "$state/b.status" "" || fail "an empty offset did not read the whole log"
  status_span_has_actionable "$state/b.status" "not-a-number" || fail "a malformed offset did not read the whole log"
  status_span_has_actionable "$state/b.status" 99999 || fail "an offset past the log did not read the whole log"
  pass "status_span_has_actionable: benign absorbed, captain events surfaced, classified events not re-fired"
}

# The reported bug, at the classifier: an actionable event followed by a ROUTINE
# append must stay actionable, and must be reported as ITSELF rather than as the
# routine line that happens to sit last.
test_status_span_survives_a_later_routine_append() {
  local dir state event
  dir=$(make_case classify-masked); state="$dir/state"
  printf 'working: setup\nneeds-decision: pick A or B\nworking: still tidying the branch\n' \
    > "$state/mask.status"
  status_span_has_actionable "$state/mask.status" 0 \
    || fail "a needs-decision hidden behind a later working: line was classified routine"
  event=$(status_span_first_actionable "$state/mask.status" 0)
  [ "$event" = "needs-decision: pick A or B" ] \
    || fail "the span reported '$event' instead of the decision it found"
  # The captain-reported shape: a finished release/install reported as done and
  # then followed by routine cleanup chatter must still reach the captain.
  printf 'working: publishing\ndone: release 1.4.0 published and installed\nworking: cleaning the build dir\nnote: cache pruned\n' \
    > "$state/release.status"
  status_span_has_actionable "$state/release.status" 0 \
    || fail "a done: completion hidden behind later routine appends was classified routine"
  event=$(status_span_first_actionable "$state/release.status" 0)
  [ "$event" = "done: release 1.4.0 published and installed" ] \
    || fail "the span reported '$event' instead of the completion it found"
  # A blocker is the away-mode shape of the same masking.
  printf 'blocked: cannot reach the release host\npaused: waiting for release access\n' \
    > "$state/blocked.status"
  status_span_has_actionable "$state/blocked.status" 0 \
    || fail "a blocked: event hidden behind a current wait was classified routine"
  pass "an actionable event is not hidden by later routine appends, and is named as itself"
}

# Closure is the one thing that may retire an event inside a span, and only
# through status_open_decisions' own open/closed rule.
test_status_span_respects_decision_closure() {
  local dir state event open
  dir=$(make_case classify-closure); state="$dir/state"
  printf 'needs-decision [key=api]: pick A or B\nresolved [key=api]: took A\n' > "$state/closed.status"
  status_span_has_actionable "$state/closed.status" 0 \
    && fail "a decision the same span already closed was still classified actionable"
  # Reopening the SAME key after a close must survive: the close belongs to the
  # earlier opening, not to the one that came after it.
  printf 'needs-decision [key=api]: pick A or B\nresolved [key=api]: took A\nneeds-decision: [key=api] pick A or B\n' \
    > "$state/reopened.status"
  event=$(status_span_first_actionable "$state/reopened.status" 0) \
    || fail "a decision reopened under a key that was closed earlier was classified routine"
  [ "$event" = "needs-decision: [key=api] pick A or B" ] \
    || fail "the reopened key surfaced its closed opening instead of the live reopening: $event"
  # A terminal event is never retired by a later closure line.
  printf 'failed: build broke on main\nresolved [key=api]: unrelated\n' > "$state/term.status"
  status_span_has_actionable "$state/term.status" 0 \
    || fail "a failed: event was retired by an unrelated closure"
  # A live decision must survive a NEWER closure that belongs to another key.
  printf 'needs-decision [key=api]: pick A or B\nneeds-decision [key=db]: pick a store\nresolved [key=db]: took sqlite\n' \
    > "$state/two.status"
  event=$(status_span_first_actionable "$state/two.status" 0) \
    || fail "a still-open decision was retired by a newer closure under another key"
  [ "$event" = "needs-decision [key=api]: pick A or B" ] \
    || fail "the span reported '$event' instead of the decision still open"
  printf 'needs-decision [key=pending-reply-x]: unrelated request\nworking: awaiting reconciliation\n' \
    > "$state/rejected-reserved.status"
  event=$(status_span_first_actionable "$state/rejected-reserved.status" 0) \
    || fail "a rejected reserved-key request was silently dropped"
  [ "$event" = "reconciliation-required: needs-decision [key=pending-reply-x]: unrelated request" ] \
    || fail "a rejected reserved-key request was not labeled for reconciliation: $event"
  open=$(status_open_decisions "$state/rejected-reserved.status")
  [ -z "$open" ] \
    || fail "span classification treated a rejected reserved-key request as an open decision: $open"
  pass "span classification retires closed decisions and surfaces rejected transitions for reconciliation"
}

# The same closure rule, classified from a nonzero offset: only the appended span
# is folded, so an opening's liveness is decided by the lines after it.
test_status_span_closure_from_an_offset() {
  local dir state f offset event
  dir=$(make_case classify-closure-offset); state="$dir/state"; f="$state/offset.status"
  printf 'needs-decision [key=api]: pick A or B\nworking: prototyping both\n' > "$f"
  offset=$(size_of "$f")
  printf 'resolved [key=api]: took A\nworking: shipping A\n' >> "$f"
  status_span_has_actionable "$f" "$offset" \
    && fail "a close appended for a decision opened before the span was classified actionable"
  offset=$(size_of "$f")
  printf 'needs-decision [key=db]: pick a store\nresolved [key=db]: took sqlite\nneeds-decision [key=api]: revisit A or B\nworking: waiting\n' >> "$f"
  event=$(status_span_first_actionable "$f" "$offset") \
    || fail "a decision reopened inside a span from an offset was classified routine"
  [ "$event" = "needs-decision [key=api]: revisit A or B" ] \
    || fail "classifying from an offset reported '$event' instead of the one decision still open"
  pass "span classification from an offset keeps closed decisions closed and live ones live"
}

test_malformed_seen_signature_reads_the_whole_log() {
  local dir state f marker offset
  dir=$(make_case malformed-seen); state="$dir/state"; f="$state/task.status"
  printf 'needs-decision: choose the release target\nworking: cleanup\n' > "$f"
  marker="$state/.seen-task_status"
  printf '40' > "$marker"
  offset=$(bash -c '. "$1"; fm_wake_signal_seen_size "$2" "$3"' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$state" "$f")
  [ "$offset" = 0 ] \
    || fail "a digits-only malformed seen signature was accepted as an offset"
  status_span_has_actionable "$f" "$offset" \
    || fail "a malformed seen signature skipped the actionable start of the log"
  pass "a malformed seen signature causes the whole status log to be classified"
}

test_classifier_primitives() {
  local dir state open activity
  dir=$(make_case classify-primitives); state="$dir/state"
  printf 'working: a\n\ndone: b\n\n' > "$state/x.status"
  [ "$(last_status_line "$state/x.status")" = "done: b" ] || fail "last_status_line did not return the last non-blank line"
  printf 'paused [corr=aaaa1111bbbb2222]: waiting for release\nMore detail: still waiting.\n\n' > "$state/x.status"
  [ "$(last_status_line "$state/x.status")" = 'paused [corr=aaaa1111bbbb2222]: waiting for release' ] \
    || fail "continuation prose hid the last declared status verb"
  printf 'merged\n\n' > "$state/x.status"
  [ "$(last_status_line "$state/x.status")" = merged ] || fail "legacy free-text status was lost"
  status_is_captain_relevant "done: b" || fail "done: not recognized as captain-relevant"
  status_is_captain_relevant "needs-decision [key=q1]: b" || fail "keyed needs-decision not recognized as captain-relevant"
  status_is_captain_relevant "working: b" && fail "working: wrongly recognized as captain-relevant"
  # Incident regression: free-text "merged" inside a nonterminal working: line must
  # not become captain-relevant (AFK false-terminal path).
  status_is_captain_relevant \
    "working: stage 2 setup complete on PR #74 exact source branch rebased onto merged #76; task dates preserved" \
    && fail "working: ... merged #N wrongly recognized as captain-relevant"
  status_is_captain_relevant "working: rebased onto predecessor #76" \
    && fail "working: predecessor prose wrongly recognized as captain-relevant"
  status_is_captain_relevant "working: PR ready checks green merged ready in branch" \
    && fail "working: free-text tokens wrongly recognized as captain-relevant"
  status_is_captain_relevant "done: PR https://x/pull/76 checks green" \
    || fail "genuine done: checks green not captain-relevant"
  status_is_terminal_verb "done: PR https://x/pull/76 checks green" \
    || fail "done: not a terminal verb"
  status_is_terminal_verb "working: rebased onto merged #76" \
    && fail "working: wrongly classed as terminal verb"
  status_is_captain_relevant "merged" || fail "legacy bare merged free-text not captain-relevant"
  status_is_captain_relevant "PR ready https://x/pull/2" \
    || fail "legacy bare PR ready free-text not captain-relevant"
  [ "$(window_to_task "sess:fm-fix-login-k3")" = "fix-login-k3" ] || fail "window_to_task did not strip session+fm- prefix"
  fm_write_meta "$state/herdr-task.meta" "window=default:w1:p2" "backend=herdr"
  [ "$(window_to_task "default:w1:p2" "$state")" = "herdr-task" ] || fail "window_to_task did not resolve opaque backend target through metadata"
  FM_CAPTAIN_RE='custom-verb:' status_is_captain_relevant "custom-verb: x" || fail "FM_CAPTAIN_RE override not honored"
  FM_CAPTAIN_RE='custom-verb:' status_is_captain_relevant "done: x" && fail "FM_CAPTAIN_RE override did not replace the default verb set"
  FM_CAPTAIN_RE='merged|custom-verb:' status_is_captain_relevant "working: rebased onto merged #76" \
    && fail "FM_CAPTAIN_RE override bypassed working: suppression"
  FM_CAPTAIN_RE='checks green|custom-verb:' status_is_captain_relevant "paused: checks green pending approval" \
    && fail "FM_CAPTAIN_RE override bypassed paused: suppression"
  FM_CAPTAIN_RE='custom-verb:' status_is_captain_relevant "custom-verb: x" \
    || fail "nonterminal suppression weakened custom bare-line behavior"
  printf 'needs-decision: should docs mention [key=prose]?\nneeds-decision [key=q1]: real choice\nresolved: docs still mention [key=q1]\nneeds-decision [key=bad key]: malformed\n' > "$state/keys.status"
  open=$(status_open_decisions "$state/keys.status")
  printf '%s' "$open" | grep -F $'q1\t' >/dev/null \
    || fail "a key token in resolved note prose closed the keyed decision"
  printf '%s' "$open" | grep -F $'prose\t' >/dev/null \
    && fail "a key token in note prose changed the decision key"
  printf '%s' "$open" | grep -F $'bad key\t' >/dev/null \
    && fail "an invalid key slug entered the open-decision set"
  cat > "$state/activity.status" <<'EOF'
working [key=phase7]: Phase 7 started
working [key=phase6]: Phase 6 started
working [key=legal]: reviewing legal dependency
done [key=phase6]: Phase 6 completed
resolved [key=phase7]: Phase 7 completed and moved to Done
paused [key=legal]: awaiting external counsel
resolved [key=legal]: legal item returned to the queue
working [key=phase8]: Phase 8 started
EOF
  activity=$(status_open_activities "$state/activity.status")
  printf '%s' "$activity" | grep -F $'phase8\tworking\tPhase 8 started' >/dev/null \
    || fail "the current keyed working phase was not retained"
  printf '%s' "$activity" | grep -F $'phase7\t' >/dev/null \
    && fail "a keyed resolved event did not close the older working phase"
  printf '%s' "$activity" | grep -F $'phase6\t' >/dev/null \
    && fail "a same-key terminal event did not supersede the older working phase"
  printf '%s' "$activity" | grep -F $'legal\t' >/dev/null \
    && fail "a keyed resolved event did not close the declared pause"
  printf 'working: legacy start\ndone: legacy completion\n' > "$state/legacy-activity.status"
  [ -z "$(status_open_activities "$state/legacy-activity.status")" ] \
    || fail "a legacy terminal event did not supersede the default working phase"
  pass "classifier primitives: keyed decisions and activity phases, captain relevance, window-to-task, and overrides"
}

# An unknown status prefix, and a known verb whose correlation token did not
# parse, must reach the supervisor as that line. Recognized verbs stay on their
# existing classification, and continuation prose must not become a prefix.
test_unrecognized_status_prefix_is_visible() {
  local dir state event continuation
  dir=$(make_case unrecognized-prefix); state="$dir/state"
  printf 'working: still on it\nparked: waiting for upstream\n' > "$state/parked.status"
  [ "$(last_status_line "$state/parked.status")" = 'parked: waiting for upstream' ] \
    || fail "parked: stayed behind the earlier working line"
  event=$(status_span_first_actionable "$state/parked.status" 0) \
    || fail "parked: produced no supervisor event"
  [ "$event" = 'parked: waiting for upstream' ] || fail "parked: was rewritten to '$event'"
  status_is_paused "$event" && fail "parked: was classified as a pause"
  status_is_terminal_verb "$event" && fail "parked: was classified as terminal"

  printf 'working: still on it\nholding: for review\n' > "$state/holding.status"
  [ "$(last_status_line "$state/holding.status")" = 'holding: for review' ] \
    || fail "holding: stayed behind the earlier working line"
  event=$(status_span_first_actionable "$state/holding.status" 0) \
    || fail "holding: produced no supervisor event"
  [ "$event" = 'holding: for review' ] || fail "holding: was rewritten to '$event'"

  printf 'working: still on it\ndone corr=deadbeef: shipped\n' > "$state/bad-token.status"
  [ "$(last_status_line "$state/bad-token.status")" = 'done corr=deadbeef: shipped' ] \
    || fail "a mismatched correlation token stayed behind the earlier working line"
  event=$(status_span_first_actionable "$state/bad-token.status" 0) \
    || fail "a mismatched correlation token produced no supervisor event"
  [ "$event" = 'done corr=deadbeef: shipped' ] || fail "mismatched token was rewritten to '$event'"
  status_is_terminal_verb "$event" && fail "a mismatched done token became a terminal verb"
  printf 'working [at=1]: still on it\nparked [at=17:00]: waiting upstream\n' > "$state/stamped-parked.status"
  [ "$(last_status_line "$state/stamped-parked.status")" = 'parked [at=17:00]: waiting upstream' ] \
    || fail "a readable stamp hid parked: behind the earlier working line"
  event=$(status_span_first_actionable "$state/stamped-parked.status" 0) \
    || fail "a readable-stamped parked: produced no supervisor event"
  [ "$event" = 'parked [at=17:00]: waiting upstream' ] || fail "stamped parked: was rewritten to '$event'"
  printf 'working [at=1]: still on it\ndone corr=deadbeef [at=17:00]: shipped\n' > "$state/stamped-bad-token.status"
  [ "$(last_status_line "$state/stamped-bad-token.status")" = 'done corr=deadbeef [at=17:00]: shipped' ] \
    || fail "a readable stamp hid a mismatched correlation token behind the earlier working line"
  event=$(status_span_first_actionable "$state/stamped-bad-token.status" 0) \
    || fail "a readable-stamped mismatched token produced no supervisor event"
  status_is_terminal_verb "$event" && fail "a readable-stamped mismatched done token became a terminal verb"
  printf 'working [at=17:00]: still on it\n' > "$state/stamped-working.status"
  status_span_has_actionable "$state/stamped-working.status" 0 \
    && fail "a readable-stamped working: became a supervisor event"
  printf 'needs-decision [key=kept]: a real decision\ndone corr=deadbeef: shipped\n' > "$state/bad-close.status"
  printf '%s' "$(status_open_decisions "$state/bad-close.status")" | grep -F $'kept\t' >/dev/null \
    || fail "a mismatched done token closed a real decision"

  printf 'needs-decision corr=: choose A or B\n' > "$state/missing-token.status"
  event=$(status_span_first_actionable "$state/missing-token.status" 0) \
    || fail "a missing correlation token produced no supervisor event"
  [ "$event" = 'needs-decision corr=: choose A or B' ] || fail "missing token was rewritten to '$event'"
  [ -z "$(status_open_decisions "$state/missing-token.status")" ] \
    || fail "a missing correlation token opened a decision"

  printf 'corr=deadbeef needs-decision [key=ahead]: token first\n' > "$state/token-first.status"
  event=$(status_span_first_actionable "$state/token-first.status" 0) \
    || fail "a token-first line produced no supervisor event"
  [ "$event" = 'corr=deadbeef needs-decision [key=ahead]: token first' ] \
    || fail "token-first line was rewritten to '$event'"
  [ -z "$(status_open_decisions "$state/token-first.status")" ] \
    || fail "a token-first line opened a decision"

  printf 'working: still on it\n' > "$state/working.status"
  status_span_has_actionable "$state/working.status" 0 \
    && fail "working: became a supervisor event"
  printf 'paused: waiting on the upstream release\nMore detail: still waiting.\n' > "$state/prose.status"
  [ "$(last_status_line "$state/prose.status")" = 'paused: waiting on the upstream release' ] \
    || fail "continuation prose hid the paused declaration"
  status_is_paused "$(last_status_line "$state/prose.status")" \
    || fail "continuation prose cleared the pause classification"
  status_span_has_actionable "$state/prose.status" 0 \
    && fail "a paused declaration or its continuation became a supervisor event"
  for continuation in 'https://github.com/o/r/pull/12' 'Reason: upstream is slow' \
    'Note: see above' 'e.g.: the release notes' '10:30 retry scheduled'; do
    printf 'paused: waiting on the upstream release\n%s\n' "$continuation" > "$state/paused-cont.status"
    [ "$(last_status_line "$state/paused-cont.status")" = 'paused: waiting on the upstream release' ] \
      || fail "continuation '$continuation' hid the paused declaration"
    status_is_paused "$(last_status_line "$state/paused-cont.status")" \
      || fail "continuation '$continuation' cleared the pause classification"
    status_span_has_actionable "$state/paused-cont.status" 0 \
      && fail "continuation '$continuation' after paused: became a supervisor event"
    printf 'working: opened PR\n%s\n' "$continuation" > "$state/working-cont.status"
    [ "$(last_status_line "$state/working-cont.status")" = 'working: opened PR' ] \
      || fail "continuation '$continuation' hid the working declaration"
    status_span_has_actionable "$state/working-cont.status" 0 \
      && fail "continuation '$continuation' after working: became a supervisor event"
  done
  printf 'done: shipped\n' > "$state/done.status"
  event=$(status_span_first_actionable "$state/done.status" 0) \
    || fail "done: stopped reaching the supervisor"
  [ "$event" = 'done: shipped' ] || fail "done: was rewritten to '$event'"
  status_is_terminal_verb "$event" || fail "done: stopped being terminal"
  printf 'note: for the record\n' > "$state/note.status"
  status_span_has_actionable "$state/note.status" 0 \
    && fail "note: became a supervisor event"
  status_is_captain_relevant 'merged' || fail "legacy merged free-text stopped being captain-relevant"

  (
    export FM_CLASSIFY_PAUSED_VERB=holding
    printf 'holding: for the upstream release\n' > "$state/renamed-pause.status"
    status_is_paused "$(last_status_line "$state/renamed-pause.status")" \
      || fail "an overridden pause verb was treated as unrecognized"
    status_span_has_actionable "$state/renamed-pause.status" 0 \
      && fail "an overridden pause verb became a supervisor event"
    return 0
  ) || fail "an overridden pause verb was treated as unrecognized"

  pass "unrecognized status prefixes are visible and recognized prefixes are unchanged"
}

# crew_is_provably_working: the absorb-only-when-provably-working predicate. It is
# benign (absorb) ONLY when fm-crew-state.sh reports the crew as working from an
# actively-running pipeline step (source run-step) or a busy pane (source pane);
# everything else - a stale working: status-log line, a finished/parked/failed run,
# an unknown/torn-down crew, or an empty id - is NOT provable, so it surfaces. The
# fake fm-crew-state.sh (FM_CREW_STATE_BIN) returns a canned verdict per case.
test_crew_is_provably_working_classifier() {
  local dir fakebin
  dir=$(make_case provably-working); fakebin="$dir/fakebin"
  # Point the predicate at this case's hermetic fake and drive its verdict per case.
  # export marks the var for the fake subprocess; it is unset again at the end so it
  # cannot leak into a later test (every behavioral test sets its own verdict anyway).
  export FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh"
  export FM_FAKE_CREW_STATE
  FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  crew_is_provably_working a || fail "active run-step not treated as provably working"
  FM_FAKE_CREW_STATE='state: working · source: pane · harness busy'
  crew_is_provably_working a || fail "busy pane not treated as provably working"
  FM_FAKE_CREW_STATE='state: working · source: status-log · working: compiling'
  ! crew_is_provably_working a || fail "stale status-log working: treated as provably working"
  FM_FAKE_CREW_STATE='state: done · source: run-step · checks green'
  ! crew_is_provably_working a || fail "finished run treated as provably working"
  FM_FAKE_CREW_STATE='state: parked · source: run-step · parked at review'
  ! crew_is_provably_working a || fail "parked run treated as provably working"
  FM_FAKE_CREW_STATE='state: failed · source: run-step · run failed'
  ! crew_is_provably_working a || fail "failed run treated as provably working"
  FM_FAKE_CREW_STATE='state: unknown · source: none · worktree gone'
  ! crew_is_provably_working a || fail "unknown crew treated as provably working"
  FM_FAKE_CREW_STATE='state: working · source: run-step · x'
  ! crew_is_provably_working "" || fail "empty id treated as provably working"
  unset FM_FAKE_CREW_STATE
  pass "crew_is_provably_working: only working+run-step/pane is provable; idle/finished/parked/failed/unknown surface"
}

# status_is_paused: the shared pause verb test both consumers read (so neither
# hardcodes the literal). Matches only the verb before the first colon, so a reason
# that merely mentions "paused" does not false-match, and a genuine blocker stays a
# blocker.
test_status_is_paused_classifier() {
  status_is_paused 'paused: holding for the upstream release' || fail "paused verb not recognized"
  status_is_paused '  paused:   waiting on a rate-limit reset' || fail "leading-space paused verb not recognized"
  status_is_paused 'blocked: the build is paused upstream' && fail "a blocked line mentioning paused false-matched"
  status_is_paused 'working: paused the animation loop' && fail "a working line mentioning paused false-matched"
  status_is_paused 'done: shipped' && fail "done classified as paused"
  status_is_paused '' && fail "empty line classified as paused"
  # A pause is deliberately NOT captain-relevant: it is a stop-nagging signal, not
  # work to keep surfacing.
  status_is_captain_relevant 'paused: holding for the upstream release' && fail "paused is captain-relevant (should not be)"
  status_is_paused_or_captain_held 'paused: holding for the upstream release' \
    || fail "declared pause not recognized by the bounded-idle classifier"
  status_is_paused_or_captain_held 'captain-held [key=route]: tracked by task-decision-route' \
    || fail "captain-held transfer not recognized by the bounded-idle classifier"
  status_is_paused_or_captain_held 'resolved [key=route]: captain answered' \
    && fail "resolved decision remained classed as captain-held"
  # The two declarations share one cadence but block on different humans, so the
  # combined predicate cannot be the only discriminator: a recheck has to know which
  # verb it is naming.
  status_is_captain_held 'captain-held [key=route]: tracked by task-decision-route' \
    || fail "captain-held verb not recognized"
  status_is_captain_held 'paused: holding for the upstream release' \
    && fail "a declared pause matched the captain-held verb"
  status_is_captain_held 'working: the captain-held backlog item is next' \
    && fail "a working line mentioning captain-held false-matched"
  status_is_captain_held '' && fail "empty line classified as captain-held"
  pass "status_is_paused: only the leading paused verb matches, paused is not captain-relevant, and the two declared-wait verbs stay separable"
}

# crew_absorb_class: the single fm-crew-state.sh read that returns BOTH absorb
# reasons - working (active run/busy pane), paused (declared external wait), or none
# (surface it) - so the watcher's stale path gets both for one bounded call.
# crew_is_paused delegates to it exactly as crew_is_provably_working does.
test_crew_absorb_class_classifier() {
  local dir fakebin
  dir=$(make_case absorb-class); fakebin="$dir/fakebin"
  export FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh"
  export FM_FAKE_CREW_STATE
  FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  [ "$(crew_absorb_class a)" = working ] || fail "active run-step not classed working"
  FM_FAKE_CREW_STATE='state: working · source: pane · harness busy'
  [ "$(crew_absorb_class a)" = working ] || fail "busy pane not classed working"
  FM_FAKE_CREW_STATE='state: paused · source: status-log · awaiting upstream'
  [ "$(crew_absorb_class a)" = paused ] || fail "declared pause not classed paused"
  crew_is_paused a || fail "crew_is_paused did not recognize a paused verdict"
  ! crew_is_provably_working a || fail "a paused crew was treated as provably working"
  FM_FAKE_CREW_STATE='state: working · source: status-log · working: compiling'
  [ "$(crew_absorb_class a)" = none ] || fail "stale working: status-log classed absorbable"
  FM_FAKE_CREW_STATE='state: unknown · source: none · worktree gone'
  [ "$(crew_absorb_class a)" = none ] || fail "unknown crew classed absorbable"
  ! crew_is_paused a || fail "unknown crew classed paused"
  [ "$(crew_absorb_class "")" = none ] || fail "empty id not classed none"
  unset FM_FAKE_CREW_STATE
  pass "crew_absorb_class: working/paused/none from one read; crew_is_paused and crew_is_provably_working agree"
}

# signal_crew_absorbable: a no-verb "signal:" wake is benign ONLY when EVERY
# task it references is provably working or in a declared paused: wait; if any
# crew has neither, or no task can be resolved, it surfaces. Files map to ids by
# stripping .status / .turn-ended.
test_signal_crew_absorbable_classifier() {
  local dir fakebin state
  dir=$(make_case signal-provably-working); fakebin="$dir/fakebin"; state="$dir/state"
  export FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh"
  export FM_FAKE_CREW_STATE_a='state: working · source: run-step · running'
  export FM_FAKE_CREW_STATE_b='state: done · source: run-step · run passed'
  export FM_FAKE_CREW_STATE_p='state: paused · source: status-log · waiting on the test suite'
  export FM_FAKE_CREW_STATE_i='state: idle · source: pane · Herdr agent is idle'
  signal_crew_absorbable "$state/a.status" "$state/a.turn-ended" \
    || fail "a single provably-working crew (status+turn-end) was not benign"
  ! signal_crew_absorbable "$state/a.status" "$state/b.turn-ended" \
    || fail "a coalesced batch including a stopped crew was treated as benign"
  ! signal_crew_absorbable "$state/b.turn-ended" \
    || fail "a stopped crew's bare turn-end was treated as benign"
  printf 'kind=ship\n' > "$state/p.meta"
  signal_crew_absorbable "$state/p.status" "$state/p.turn-ended" \
    || fail "a declared paused: crew's status and turn-end were not benign"
  printf 'kind=scout\n' > "$state/p.meta"
  signal_crew_absorbable "$state/p.turn-ended" "$state/a.turn-ended" \
    || fail "a batch of a paused crew and a working crew was not benign"
  ! signal_crew_absorbable "$state/p.turn-ended" "$state/i.turn-ended" \
    || fail "a batch including an undeclared idle crew was treated as benign"
  rm -f "$state/p.meta"
  ! signal_crew_absorbable "$state/p.turn-ended" || fail "a pause without a recorded task was absorbed"
  ! signal_crew_absorbable "$state/i.turn-ended" \
    || fail "an undeclared idle crew's bare turn-end was treated as benign"
  ! signal_crew_absorbable "$state/a.meta" \
    || fail "a non-signal file resolved to a benign verdict"
  ! signal_crew_absorbable \
    || fail "an empty signal file list was treated as benign"
  unset FM_FAKE_CREW_STATE_a FM_FAKE_CREW_STATE_b FM_FAKE_CREW_STATE_p FM_FAKE_CREW_STATE_i
  pass "signal_crew_absorbable: benign only when every referenced crew is provably working or declared paused"
}

# --- benign wakes are absorbed ONLY when the crew is provably working ---------

test_provably_working_signal_absorbed() {
  local dir state fakebin out status_file pid
  dir=$(make_case provably-working-signal); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'working: compiling step 2\n' > "$status_file"
  # The crew's pipeline is in an actively-running step: positive evidence it is
  # still working, so a no-verb working: signal is absorbed (the original low-churn
  # case during a long validation).
  export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a working: signal whose crew is provably working (should absorb): $(cat "$out")"
  fi
  [ ! -s "$out" ] || fail "provably-working signal printed a wake reason: $(cat "$out")"
  [ ! -s "$state/.wake-queue" ] || fail "provably-working signal enqueued a durable wake record"
  [ -s "$state/.seen-task_status" ] || fail "provably-working signal did not advance its .seen-* suppressor"
  [ -e "$state/.last-watcher-beat" ] || fail "watcher beacon was not touched while absorbing"
  reap "$pid"
  pass "a no-verb signal whose crew is provably working is absorbed (no exit, no queue, suppressor advanced, beacon present)"
}

test_turn_ended_provably_working_absorbed() {
  local dir state fakebin out pid
  dir=$(make_case turn-ended-working); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  : > "$state/task.turn-ended"
  # A busy pane is the second form of positive evidence (covers a queued
  # continuation right after the turn-end).
  export FM_FAKE_CREW_STATE='state: working · source: pane · harness busy'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a turn-end whose crew is provably working (should absorb): $(cat "$out")"
  fi
  [ ! -s "$out" ] || fail "provably-working turn-end printed a wake reason: $(cat "$out")"
  [ ! -s "$state/.wake-queue" ] || fail "provably-working turn-end enqueued a durable wake record"
  reap "$pid"
  pass "a bare turn-end whose crew is provably working (busy pane) is absorbed"
}

# --- a declared paused: wait is absorbed on the signal path ------------------
# A worker that appends paused: before backgrounding a job and ending its turn
# is idle by declaration; its status write and later turn-ends need no turn,
# because the stale path's bounded cadence is the declared wait's recheck.

test_paused_signal_and_turn_end_absorbed() {
  local dir state fakebin out status_file pid
  dir=$(make_case paused-signal-absorbed); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'kind=ship\n' > "$state/task.meta"
  printf 'working: tests written\npaused [at=1]: full suite running in the background; resume when it exits\n' > "$status_file"
  : > "$state/task.turn-ended"
  export FM_FAKE_CREW_STATE='state: paused · source: status-log · full suite running in the background'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a declared paused: status and turn-end (should absorb): $(cat "$out")"
  fi
  [ ! -s "$out" ] || { reap "$pid"; fail "paused signal printed a wake reason: $(cat "$out")"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "paused signal enqueued a durable wake record"; }
  [ -s "$state/.seen-task_status" ] || { reap "$pid"; fail "paused signal did not advance its status suppressor"; }
  [ -s "$state/.seen-task_turn-ended" ] || { reap "$pid"; fail "paused signal did not advance its turn-end suppressor"; }
  grep -F "absorbed benign signal:" "$state/.watch-triage.log" >/dev/null \
    || { reap "$pid"; fail "paused signal absorption was not logged to the triage log"; }
  # A later turn-end while the wait still stands is absorbed the same way.
  printf 'x' >> "$state/task.turn-ended"
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a turn-end during a declared paused: wait: $(cat "$out")"
  fi
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] \
    || { reap "$pid"; fail "a turn-end during a declared paused: wait woke firstmate: $(cat "$out")"; }
  reap "$pid"
  unset FM_FAKE_CREW_STATE
  pass "a declared paused: status write and later turn-ends are absorbed (no exit, no queue, suppressors advanced, logged)"
}

test_paused_signal_with_captain_relevant_event_surfaced() {
  local dir state fakebin out pid span name
  for span in 'done [at=1]: PR https://github.com/example/test/pull/9 checks green' \
      'needs-decision [key=shape]: pick an API shape' 'blocked [at=1]: missing credential' \
      'failed [at=1]: build broke'; do
    name=$(printf '%s' "${span%%[ :]*}" | tr -c 'A-Za-z0-9' '-')
    dir=$(make_case "paused-relevant-$name"); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
    printf 'kind=ship\n' > "$state/task.meta"
    printf '%s\npaused [at=2]: waiting on the background suite\n' "$span" > "$state/task.status"
    : > "$state/task.turn-ended"
    export FM_FAKE_CREW_STATE='state: paused · source: status-log · waiting on the background suite'
    watch_bg "$state" "$fakebin" "$out"
    pid=$!
    wait_for_exit "$pid" 100 || { reap "$pid"; fail "'$span' followed by paused: was absorbed"; }
    grep -F "signal:" "$out" | grep -F "$state/task.status" >/dev/null \
      || fail "'$span' followed by paused: did not surface its status signal: $(cat "$out")"
  done
  unset FM_FAKE_CREW_STATE
  pass "a captain-relevant event in the same span as a paused: declaration still surfaces"
}

test_paused_signal_with_unproven_sibling_surfaced() {
  local dir state fakebin out pid
  dir=$(make_case paused-unproven-sibling); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf 'kind=ship\n' > "$state/waiter.meta"
  printf 'paused [at=1]: waiting on the GPU lock\n' > "$state/waiter.status"
  : > "$state/stopper.turn-ended"
  export FM_FAKE_CREW_STATE_waiter='state: paused · source: status-log · waiting on the GPU lock'
  export FM_FAKE_CREW_STATE_stopper='state: idle · source: pane · Herdr agent is idle'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a paused batch with an undeclared idle sibling was absorbed"; }
  grep -F "$state/stopper.turn-ended" "$out" >/dev/null \
    || fail "the undeclared idle sibling's turn-end was not surfaced: $(cat "$out")"
  unset FM_FAKE_CREW_STATE_waiter FM_FAKE_CREW_STATE_stopper
  pass "a paused: signal batched with an undeclared idle sibling still surfaces the batch"
}

# A fake herdr CLI for one recorded pane (session "test"), driven by files under
# the case's state directory: native-presence (present|missing), native-process
# (agent|shell), and native-agent (the reported agent_status).
install_fake_herdr() {  # <fakebin> <state>
  local fakebin=$1 state=$2
  cat > "$fakebin/herdr" <<'SH'
#!/usr/bin/env bash
set -u
FM_STATE_OVERRIDE=${FM_STATE_OVERRIDE:-$FM_HOME/state}
args=("$@")
n=${#args[@]}
[ "$n" -ge 2 ] && [ "${args[$((n-2))]}" = --session ] && [ "${args[$((n-1))]}" = test ] || exit 1
case "$1 $2" in
  'pane get')
    if [ -f "$FM_STATE_OVERRIDE/stop-after-pane-get" ]; then
      mv "$FM_STATE_OVERRIDE/stop-after-pane-get" "$FM_STATE_OVERRIDE/server-stopped"
    fi
    case "$(cat "$FM_STATE_OVERRIDE/native-presence")" in
      missing) printf '{"error":{"code":"pane_not_found"}}\n' ;;
      *) printf '{"result":{"pane":{"pane_id":"%s"}}}\n' "$3" ;;
    esac
    ;;
  'pane process-info')
    case "$(cat "$FM_STATE_OVERRIDE/native-process")" in
      shell) processes='[]' ;;
      *)
        agent_pid=$(cat "$FM_STATE_OVERRIDE/native-agent-pid" 2>/dev/null || echo 12345)
        processes='[{"pid":'"$agent_pid"',"name":"claude","argv0":"claude"}]'
        ;;
    esac
    printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":%s,"foreground_processes":%s}}}\n' "$4" "$$" "$processes"
    ;;
  'status --json')
    if [ -f "$FM_STATE_OVERRIDE/server-stopped" ]; then
      printf '{"server":{"running":false}}\n'
    else
      printf '{"server":{"running":true}}\n'
    fi
    ;;
  'server --session')
    state="$(dirname "$0")/../state"
    touch "$state/server-start-attempt"
    rm -f "$state/server-stopped"
    ;;
  'pane send-text')
    [ -n "${FM_TEST_BUSY_EVENT:-}" ] || exit 1
    printf '%s' "$4" > "$FM_STATE_OVERRIDE/typed-prompt"
    ;;
  'pane send-keys')
    [ "$4" = enter ] && [ -s "$FM_STATE_OVERRIDE/typed-prompt" ] || exit 1
    "$FM_TEST_BUSY_EVENT" apply "$FM_STATE_OVERRIDE" task busy --current-gen \
      --source claude-hook --event user-prompt-submit || exit 1
    printf 'working\n' > "$FM_STATE_OVERRIDE/native-agent"
    ;;
  'pane read')
    screen="$FM_STATE_OVERRIDE/native-screen"
    if [ "$3" = w1:p2 ]; then
      screen="$FM_STATE_OVERRIDE/second-screen"
      if [ -f "$FM_STATE_OVERRIDE/finish-on-second-read" ]; then
        cat "$FM_STATE_OVERRIDE/finish-on-second-read" >> "$FM_STATE_OVERRIDE/native.status"
        rm -f "$FM_STATE_OVERRIDE/finish-on-second-read"
      fi
    elif [ -f "$FM_STATE_OVERRIDE/native-relaunch" ]; then
      mv "$FM_STATE_OVERRIDE/native-relaunch" "$FM_STATE_OVERRIDE/native.meta"
    fi
    if [ -p "$screen" ]; then
      printf '%s\n' "$$" > "$screen.reader"
    else
      [ -f "$screen" ] || exit 1
    fi
    exec cat "$screen"
    ;;
  'agent get')
    [ ! -f "$FM_STATE_OVERRIDE/server-stopped" ] || exit 1
    status=$(cat "$FM_STATE_OVERRIDE/native-agent")
    [ "$status" != unreadable ] || exit 1
    printf '{"result":{"agent":{"agent_status":"%s"}}}\n' "$status"
    ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/herdr"
  printf 'present\n' > "$state/native-presence"
  printf 'agent\n' > "$state/native-process"
  printf 'done\n' > "$state/native-agent"
}

test_herdr_unreadable_pause_signals_surface() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr unreadable pause test skipped without jq"; return; }
  local signal dir state fakebin out pid
  for signal in status turn-ended; do
    dir=$(make_case "herdr-unreadable-pause-$signal"); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
    fm_git_init_commit "$dir/worktree" || fail "could not initialize the pause test worktree"
    git -C "$dir/worktree" checkout --quiet --detach || fail "could not detach the pause test worktree"
    fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" "worktree=$dir/worktree"
    install_fake_herdr "$fakebin" "$state"
    printf 'unreadable\n' > "$state/native-agent"
    printf 'paused: waiting for the background suite\n' > "$state/native.status"
    if [ "$signal" = turn-ended ]; then
      printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
      : > "$state/native.turn-ended"
    fi
    watch_bg "$state" "$fakebin" "$out" env FM_CREW_STATE_BIN="$ROOT/bin/fm-crew-state.sh" FM_BACKEND_HERDR_EVENTS_FORCE=0
    pid=$!
    wait_for_exit "$pid" 100 || { reap "$pid"; fail "unverified liveness absorbed the paused $signal"; }
    grep -F "signal: $state/native.$signal" "$out" >/dev/null \
      || fail "unverified liveness did not surface the paused $signal: $(cat "$out")"
    [ -s "$state/.wake-queue" ] || fail "the paused $signal did not queue a wake"
  done
  pass "an unverified Herdr worker's pause status and turn-end each surface"
}

# The absorbed paused: signal leaves the declared wait's bounded recheck intact:
# a live idle paused pane still re-surfaces once its cadence elapses, and at once
# when its declared `until` time has passed.
test_herdr_paused_wait_still_resurfaces_on_cadence() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr paused cadence test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(make_case herdr-paused-cadence); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship"
  install_fake_herdr "$fakebin" "$state"
  printf 'paused [at=1]: full suite running in the background\n' > "$state/native.status"
  export FM_FAKE_CREW_STATE='state: paused · source: status-log · full suite running in the background'
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=3600
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a fresh declared paused: wait woke firstmate before its cadence: $(cat "$out")"
  fi
  absorbed_lines "$state" 'absorbed stale (paused, awaiting external' 1 \
    || { reap "$pid"; fail "an unchanged declared wait was not logged exactly once: $(cat "$state/.watch-triage.log")"; }
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "a fresh declared wait surfaced"; }
  set_mtime "$(( $(date +%s) - 7200 ))" "$state/native.status"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "an overdue declared paused: wait never re-surfaced"; }
  grep -F 'stale: test:w1:p1 (paused' "$out" | grep -F 'awaiting external' >/dev/null \
    || fail "the overdue declared wait did not re-surface as a paused recheck: $(cat "$out")"
  absorbed_lines "$state" 'absorbed stale (paused, awaiting external' 2 \
    || fail "the cadence cycle did not log the recheck before exiting"
  ack_stopped_cycle "$state" || fail "could not acknowledge the paused recheck"
  expect_no_repeat "$state" "$fakebin" "$out" 'an unchanged declared wait'
  printf 'resolved [at=2] [key=review]: an unrelated question was answered\n' >> "$state/native.status"
  expect_no_repeat "$state" "$fakebin" "$out" 'a declared wait followed by an unrelated answer'

  printf 'paused [at=2]: waiting on a rate-limit reset until 2020-01-01T00:00Z\n' >> "$state/native.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=3600
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a declared wait whose until time passed never re-surfaced"; }
  grep -F 'declared clearing time has passed' "$out" >/dev/null \
    || fail "a passed until time did not re-surface its recheck: $(cat "$out")"
  ! grep -q '^signal:' "$out" || fail "the paused: status write itself surfaced as a signal wake: $(cat "$out")"
  absorbed_lines "$state" 'absorbed stale (paused, declared time reached' 1 \
    || fail "the deadline cycle did not log the recheck before exiting"
  ack_stopped_cycle "$state" || fail "could not acknowledge the until-time recheck"

  expect_no_repeat "$state" "$fakebin" "$out" 'a wait past its declared time'
  absorbed_lines "$state" 'absorbed stale (paused, declared time reached' 1 \
    || fail "a changed declaration was not logged exactly once: $(cat "$state/.watch-triage.log")"
  unset FM_FAKE_CREW_STATE
  pass "an absorbed paused: signal re-surfaces once per declaration and once when its until time passes"
}

# Require silence for an already announced wait even with every cadence elapsed.
expect_no_repeat() {  # <state> <fakebin> <out> <what>
  local pid
  watch_bg "$1" "$2" "$3" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=0
  pid=$!
  if ! wait_poll_cycle "$1" "$pid" || ! wait_poll_cycle "$1" "$pid"; then
    reap "$pid"; fail "$4 was announced again: $(cat "$3")"
  fi
  reap "$pid"
}

absorbed_lines() {  # <state> <text> <expected-count>
  [ "$(grep -cF "$2" "$1/.watch-triage.log" 2>/dev/null || true)" = "$3" ]
}

# A finished task whose worker task control stopped (worker_stopped= for its
# spawn_gen) and whose idle endpoint cleanup then closed is not a recovery case;
# every other dead or missing endpoint still is.
test_herdr_stopped_finished_endpoint_absorbed() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr stopped-endpoint test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(make_case herdr-stopped-finished); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" \
    "spawn_gen=s100.1.2" "worker_stopped=s100.1.2"
  install_fake_herdr "$fakebin" "$state"
  printf 'done [at=1]: PR https://github.com/example/test/pull/7 checks green\n' > "$state/native.status"
  printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
  printf 'shell\n' > "$state/native-process"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a deliberately stopped finished worker's dead pane woke firstmate: $(cat "$out")"
  fi
  printf 'missing\n' > "$state/native-presence"
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a deliberately closed finished endpoint woke firstmate: $(cat "$out")"
  fi
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] \
    || { reap "$pid"; fail "a deliberately closed finished endpoint was queued: $(cat "$out")"; }
  reap "$pid"
  # A decision opened after the stop makes the task unfinished again.
  printf 'needs-decision [key=cleanup]: retain the oversize cache?\n' >> "$state/native.status"
  printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "an open decision on a stopped finished task hid its missing endpoint"; }
  grep -q 'herdr: agent missing' "$out" || fail "open-decision endpoint recovery was lost: $(cat "$out")"
  ack_stopped_cycle "$state" || fail "could not acknowledge the open-decision recovery"

  # A stop receipt for an older incarnation does not cover the current worker.
  printf 'done [at=3]: PR https://github.com/example/test/pull/7 checks green\n' > "$state/native.status"
  printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" \
    "spawn_gen=s200.1.2" "worker_stopped=s100.1.2"
  printf 'incarnation-two\n' > "$state/native.busy-gen"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a stale stop receipt hid the current worker's missing endpoint"; }
  grep -q 'herdr: agent missing' "$out" || fail "stale-receipt endpoint recovery was lost: $(cat "$out")"
  ack_stopped_cycle "$state" || fail "could not acknowledge the stale-receipt recovery"

  # A stopped worker that had not finished still needs recovery.
  printf 'paused [at=4]: waiting on the background suite\n' > "$state/native.status"
  printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" \
    "spawn_gen=s300.1.2" "worker_stopped=s300.1.2"
  printf 'incarnation-three\n' > "$state/native.busy-gen"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a stopped unfinished worker's missing endpoint was absorbed"; }
  grep -q 'herdr: agent missing' "$out" || fail "stopped unfinished endpoint recovery was lost: $(cat "$out")"
  pass "a deliberately stopped finished worker's closed endpoint is absorbed; open decisions, stale receipts, and unfinished tasks still surface"
}

# --- a turn-end while background work still runs is absorbed ---------------
# A Claude Code worker that backgrounds a long command and ends its turn to wait
# for its exit wakeup is idle on known work. The kernel signal is a live child
# of the agent process in another process group (Claude's run_in_background
# shells are detached that way, while its MCP servers share the agent's group);
# the rendered footer cell is the independent second signal.

# Start a stand-in agent process: a bash whose first child runs in its own
# process group (the background shell) and whose second child shares the
# agent's group (an MCP-server-like helper). Prints "<agent> <detached> <same>".
start_fake_agent_tree() {  # <dir>
  local dir=$1 agent i detached='' same=''
  # Detach its output so a caller's command substitution does not wait for it.
  bash -c 'set -m; sleep 300 & echo "$!" > "$1/detached.pid"; set +m; sleep 300 & echo "$!" > "$1/same.pid"; wait' \
    _ "$dir" > /dev/null 2>&1 < /dev/null &
  agent=$!
  i=0
  while [ "$i" -lt 50 ]; do
    detached=$(cat "$dir/detached.pid" 2>/dev/null || true)
    same=$(cat "$dir/same.pid" 2>/dev/null || true)
    [ -n "$detached" ] && [ -n "$same" ] && break
    sleep 0.1
    i=$((i + 1))
  done
  [ -n "$detached" ] && [ -n "$same" ] || fail "the stand-in agent tree did not start"
  # The construction must actually diverge: one child in another process group,
  # one in the agent's own.
  [ "$(ps -o pgid= -p "$detached" | tr -d ' ')" != "$(ps -o pgid= -p "$agent" | tr -d ' ')" ] \
    || fail "the stand-in background child shares the agent's process group"
  [ "$(ps -o pgid= -p "$same" | tr -d ' ')" = "$(ps -o pgid= -p "$agent" | tr -d ' ')" ] \
    || fail "the stand-in helper child left the agent's process group"
  printf '%s %s %s\n' "$agent" "$detached" "$same"
}
stop_fake_agent_tree() {  # <agent> <detached> <same>
  kill "$2" "$3" 2>/dev/null || true
  kill "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
}
claude_turn_arm() {
  "$ROOT/bin/fm-busy-event.sh" arm "$1" "$2" >/dev/null || fail "could not arm Claude lifecycle"
}

claude_turn_start() {
  "$ROOT/bin/fm-busy-event.sh" apply "$1" "$2" busy --current-gen --source claude-hook \
    --event user-prompt-submit || fail "could not start Claude turn"
}

claude_turn_stop() {
  "$ROOT/bin/fm-busy-event.sh" apply "$1" "$2" idle --current-gen --source claude-hook \
    --event stop || fail "could not stop Claude turn"
  touch "$1/$2.turn-ended"
}

claude_background_screen() {  # <transcript> <footer>
  printf '%s\n────────────\n❯\n────────────\nOpus | ctx 20%%\n%s\n' "$1" "$2"
}

background_wait_case() {  # <name>  -> echoes the case dir
  local dir state
  dir=$(make_case "$1"); state="$dir/state"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" "harness=claude"
  install_fake_herdr "$dir/fakebin" "$state"
  printf 'idle\n' > "$state/native-agent"
  printf 'working [at=1]: suite started\n' > "$state/native.status"
  printf '%s' "$(seen_sig "$state/native.status")" > "$state/.seen-native_status"
  printf '%s\n' "$dir"
}

test_background_wait_turn_end_absorbed() {
  command -v jq >/dev/null 2>&1 || { pass "background-wait turn-end test skipped without jq"; return; }
  local dir state fakebin out pid tree agent detached same
  dir=$(background_wait_case background-wait-absorbed); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  claude_turn_arm "$state" native
  sleep 2
  tree=$(start_fake_agent_tree "$dir")
  read -r agent detached same <<EOF
$tree
EOF
  printf '%s\n' "$agent" > "$state/native-agent-pid"
  sleep 3
  claude_turn_stop "$state" native
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"
    fail "a turn-end with a background shell still running woke firstmate: $(cat "$out")"
  fi
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] \
    || { reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"; fail "background-wait turn-end was queued: $(cat "$out")"; }
  grep -F 'background wait (idle worker still running background work): native' "$state/.watch-triage.log" >/dev/null \
    || { reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"; fail "background-wait absorb was not logged"; }
  [ -e "$state/.bgwait-native" ] \
    || { reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"; fail "background-wait absorb left no recheck marker"; }
  # The background shell exits; a turn-end with only same-group helpers left
  # is an undeclared idle stop and surfaces.
  kill "$detached" 2>/dev/null || true
  wait_for_exit "$pid" 100 || { reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"; fail "a turn-end with no background work left was absorbed"; }
  grep -F "background wait ended without the worker resuming" "$out" >/dev/null \
    || { stop_fake_agent_tree "$agent" "$detached" "$same"; fail "the no-background turn-end did not surface: $(cat "$out")"; }
  [ ! -e "$state/.bgwait-native" ] || { stop_fake_agent_tree "$agent" "$detached" "$same"; fail "a surfaced turn-end kept its background-wait marker"; }
  stop_fake_agent_tree "$agent" "$detached" "$same"
  pass "a turn-end with a detached background shell still running is absorbed; once only same-group helpers remain it surfaces"
}

test_background_wait_footer_absorbed() {
  command -v jq >/dev/null 2>&1 || { pass "background-wait footer test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(background_wait_case background-wait-footer); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  # The process signal reads nothing here (this test shell has no child in
  # another process group), so the footer alone must carry the verdict.
  printf '%s\n' "$$" > "$state/native-agent-pid"
  [ "$(bash -c '. "$1" && fm_agent_process_detached_jobs "$2" 0' _ "$ROOT/bin/fm-agent-process-lib.sh" "$$")" = 0 ] \
    || fail "the footer case's agent unexpectedly has detached children"
  claude_background_screen '' '⏵⏵ bypass permissions on · 2 shells still running · ↓ to manage' > "$state/native-screen"
  claude_turn_arm "$state" native
  claude_turn_stop "$state" native
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a turn-end under a background-shell footer woke firstmate: $(cat "$out")"
  fi
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "footer background wait was queued: $(cat "$out")"; }
  reap "$pid"
  dir=$(background_wait_case background-wait-lookalike); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf '%s\n' "$$" > "$state/native-agent-pid"
  printf '2 shells still running\n❯\n⏵⏵ bypass permissions on\n' > "$state/native-screen"
  claude_turn_arm "$state" native
  claude_turn_stop "$state" native
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a turn-end without a background footer was absorbed"; }
  grep -F "signal: $state/native.turn-ended" "$out" >/dev/null || fail "the footer-less turn-end did not surface: $(cat "$out")"
  pass "the background-shell footer alone carries a background-wait absorb, and transcript text does not"
}

test_later_turn_with_old_background_work_surfaces() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr test skipped without jq"; return; }
  local dir state out pid tree agent detached same
  dir=$(background_wait_case background-wait-old-job); state="$dir/state"; out="$dir/watch.out"
  claude_turn_arm "$state" native
  tree=$(start_fake_agent_tree "$dir")
  read -r agent detached same <<< "$tree"
  printf '%s\n' "$agent" > "$state/native-agent-pid"
  sleep 3
  claude_turn_stop "$state" native
  claude_turn_start "$state" native
  claude_background_screen '' '⏵⏵ bypass permissions on · 1 shell · esc to interrupt' > "$state/native-screen"
  claude_turn_stop "$state" native
  watch_bg "$state" "$dir/fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; stop_fake_agent_tree "$agent" "$detached" "$same"; fail "an old job swallowed a later turn-end"; }
  stop_fake_agent_tree "$agent" "$detached" "$same"
  grep -F "signal: $state/native.turn-ended" "$out" >/dev/null || fail "the later turn-end did not surface: $(cat "$out")"
  pass "a live job and genuine footer from an earlier turn leave a later stop actionable"
}

test_later_turn_immediate_background_wait() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr test skipped without jq"; return; }
  local mode=$1 dir state out agent old new record stopped started baseline pid shells
  dir=$(background_wait_case "background-wait-immediate-$mode"); state="$dir/state"; out="$dir/watch.out"
  claude_turn_arm "$state" native
  "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen --source claude-hook --event stop \
    || fail "could not settle the first turn"
  cp "$(command -v bash)" "$dir/claude" || fail "could not create the Claude process fixture"
  # shellcheck disable=SC2016 # The fixture shell expands its own variables.
  "$dir/claude" -c '
    set -em
    sleep 300 &
    old=$!
    echo "$old" > "$1/old.pid"
    "$2" apply "$1" native busy --current-gen --source claude-hook --event user-prompt-submit
    if [ "$3" = replacement ]; then
      kill "$old"
      wait "$old" 2>/dev/null || true
    fi
    sleep 300 &
    echo "$!" > "$1/new.pid"
    "$2" apply "$1" native idle --current-gen --source claude-hook --event stop
    touch "$1/native.turn-ended"
    echo 1 > "$1/stopped.ready"
    wait
  ' _ "$state" "$ROOT/bin/fm-busy-event.sh" "$mode" </dev/null >"$dir/agent.out" 2>&1 &
  agent=$!
  printf '%s\n' "$agent" > "$state/native-agent-pid"
  old=$(wait_numeric_file "$state/old.pid") || { kill "$agent"; fail "the older shell was not started"; }
  new=$(wait_numeric_file "$state/new.pid") || { kill "$agent" "$old"; fail "the newer shell was not started"; }
  shells='2 shells'
  [ "$mode" != replacement ] || shells='1 shell'
  claude_background_screen '' "⏵⏵ bypass permissions on · $shells · esc to interrupt" > "$state/native-screen"
  wait_numeric_file "$state/stopped.ready" >/dev/null \
    || { stop_fake_agent_tree "$agent" "$old" "$new"; fail "the turn did not stop"; }
  record=$(bash -c '. "$1"; fm_busy_record_read "$2" native' _ "$ROOT/bin/fm-busy-lib.sh" "$state")
  read -r _ _ _ _ stopped started baseline <<< "$record"
  if [ "$baseline" != 1 ] || [ "$((stopped - started))" -ge 2000000 ] || [ ! -f "$state/native.turn-ended" ]; then
    stop_fake_agent_tree "$agent" "$old" "$new"
    fail "fixture did not yield within the process margin with one older shell at start: $record"
  fi
  watch_bg "$state" "$dir/fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  if [ "$mode" = replacement ]; then
    wait_for_exit "$pid" 100 || { reap "$pid"; stop_fake_agent_tree "$agent" "$old" "$new"; fail "a same-count replacement was absorbed"; }
    stop_fake_agent_tree "$agent" "$old" "$new"
    grep -F "signal: $state/native.turn-ended" "$out" >/dev/null || fail "the same-count replacement did not wake: $(cat "$out")"
    pass "an immediate later turn with a same-count replacement remains actionable"
    return
  fi
  if ! wait_poll_cycle "$state" "$pid" || [ ! -e "$state/.bgwait-native" ]; then
    reap "$pid"; stop_fake_agent_tree "$agent" "$old" "$new"
    fail "an immediate later-turn background wait woke firstmate: $(cat "$out")"
  fi
  kill "$new" 2>/dev/null || true
  claude_background_screen '' '⏵⏵ bypass permissions on · 1 shell · esc to interrupt' > "$state/native-screen"
  wait_for_exit "$pid" 100 || { reap "$pid"; stop_fake_agent_tree "$agent" "$old" "$new"; fail "the older shell kept the wait alive"; }
  stop_fake_agent_tree "$agent" "$old" "$new"
  grep -F 'background wait ended without the worker resuming' "$out" >/dev/null \
    || fail "the later turn did not surface once only the older shell remained: $(cat "$out")"
  pass "a later turn yields immediately on a new background shell and wakes when only older work remains"
}

test_background_wait_rechecks_on_cadence_and_death() {
  command -v jq >/dev/null 2>&1 || { pass "background-wait recheck test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(background_wait_case background-wait-recheck); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf '%s\n' "$$" > "$state/native-agent-pid"
  claude_background_screen '' '⏵⏵ bypass permissions on · 1 shell' > "$state/native-screen"
  claude_turn_arm "$state" native
  claude_turn_stop "$state" native
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=3600
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a fresh background wait woke firstmate before its cadence: $(cat "$out")"
  fi
  [ ! -s "$out" ] || { reap "$pid"; fail "a fresh background wait surfaced: $(cat "$out")"; }
  set_mtime "$(( $(date +%s) - 7200 ))" "$state/.bgwait-native"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "an overdue background wait never re-surfaced"; }
  grep -F 'stale: test:w1:p1 (background wait' "$out" >/dev/null \
    || fail "the overdue background wait did not re-surface as a recheck: $(cat "$out")"
  ack_stopped_cycle "$state" || fail "could not acknowledge the background-wait recheck"
  # The recheck is throttled: the same wait does not re-surface on every poll.
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=3600
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a just-rechecked background wait re-surfaced at once: $(cat "$out")"
  fi
  # Endpoint death during the wait takes the recovery path immediately.
  printf 'missing\n' > "$state/native-presence"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "an endpoint that died during a background wait was absorbed"; }
  grep -q 'herdr: agent missing' "$out" || fail "background-wait endpoint death was not reported: $(cat "$out")"
  pass "an absorbed background wait re-surfaces once per cadence, and endpoint death still surfaces at once"
}

test_background_wait_resumed_clears_marker() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr test skipped without jq"; return; }
  local dir state out pid
  dir=$(background_wait_case background-wait-resumed); state="$dir/state"; out="$dir/watch.out"
  printf '%s\n' "$$" > "$state/native-agent-pid"
  claude_background_screen '' '⏵⏵ bypass permissions on · 1 shell' > "$state/native-screen"
  claude_turn_arm "$state" native
  claude_turn_stop "$state" native
  watch_bg "$state" "$dir/fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_PAUSE_RESURFACE_SECS=3600 FM_SIGNAL_GRACE=8
  pid=$!
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "the background wait woke before resume"; }
  [ -e "$state/.bgwait-native" ] || { reap "$pid"; fail "resume test never established the wait"; }
  : > "$state/native-screen"
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "the first missing sample woke firstmate: $(cat "$out")"; }
  [ ! -s "$out" ] || { reap "$pid"; fail "job loss surfaced before the grace window"; }
  claude_turn_start "$state" native
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "a resumed background wait woke firstmate: $(cat "$out")"; }
  [ ! -e "$state/.bgwait-native" ] || { reap "$pid"; fail "resume did not clear the background marker"; }
  reap "$pid"
  pass "Claude can resume during the grace window even with Herdr reporting idle"
}

# --- a turn-end trailing an already-surfaced done: is absorbed --------------

trailing_done_case() {  # <name> -> echoes the case dir
  local dir state
  dir=$(make_case "$1"); state="$dir/state"
  printf 'kind=ship\nharness=claude\n' > "$state/task.meta"
  claude_turn_arm "$state" task
  sleep 1.1
  printf 'working [at=1]: implementing\ndone [at=2]: PR https://github.com/example/test/pull/5 checks green\n' > "$state/task.status"
  printf '%s' "$(seen_sig "$state/task.status")" > "$state/.seen-task_status"
  mkdir -p "$state/task.inbox/handled"
  printf '%s\n' "$dir"
}

test_turn_end_trailing_done_absorbed() {
  local dir state fakebin out pid
  dir=$(trailing_done_case trailing-done-absorbed); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf 'schema=fm-task-inbox.v1\nat=x\n--\nearlier steer\n' > "$state/task.inbox/handled/001.msg"
  set_mtime "$(( $(date +%s) - 300 ))" "$state/task.inbox/handled/001.msg"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a turn-end trailing a handled done: woke firstmate: $(cat "$out")"
  fi
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "trailing turn-end was queued: $(cat "$out")"; }
  grep -F 'turn-end trailing an already-surfaced done: task' "$state/.watch-triage.log" >/dev/null \
    || { reap "$pid"; fail "trailing turn-end absorb was not logged"; }
  reap "$pid"
  pass "a turn-end trailing an already-surfaced done: is absorbed"
}

test_done_and_turn_start_in_same_second_are_ordered() {
  local dir state out pid record started
  dir=$(trailing_done_case trailing-done-same-second); state="$dir/state"; out="$dir/watch.out"
  claude_turn_arm "$state" task
  record=$(bash -c '. "$1"; fm_busy_record_read "$2" task' _ "$ROOT/bin/fm-busy-lib.sh" "$state")
  read -r _ _ _ _ _ started _ <<< "$record"
  perl -MTime::HiRes=utime -e '
    $time = ($ARGV[0] + 1) / 1000000;
    utime($time, $time, $ARGV[1]) or exit 1;
  ' "$started" "$state/task.status" || fail "could not set the same-second status timestamp"
  [ "$(file_mtime "$state/task.status")" = "$((started / 1000000))" ] || fail "the completion did not share its start second"
  printf '%s' "$(seen_sig "$state/task.status")" > "$state/.seen-task_status"
  claude_turn_stop "$state" task
  watch_bg "$state" "$dir/fakebin" "$out"
  pid=$!
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "a same-second completion was surfaced: $(cat "$out")"; }
  grep -F 'turn-end trailing an already-surfaced done: task' "$state/.watch-triage.log" >/dev/null \
    || { reap "$pid"; fail "the same-second completion was not attributed"; }
  reap "$pid"
  pass "a completion later in its turn's starting second is attributed to that turn"
}

test_codex_turn_end_after_done_surfaces() {
  local dir state out pid ended
  dir=$(trailing_done_case trailing-done-codex); state="$dir/state"; out="$dir/watch.out"
  printf 'kind=ship\nharness=codex\n' > "$state/task.meta"
  rm -f "$state/task.busy-state" "$state/task.busy-gen"
  : > "$state/task.turn-ended"
  ended=$(( $(date +%s) - 3 ))
  perl -MTime::HiRes=utime -e 'utime($ARGV[0], $ARGV[0], $ARGV[1]) or exit 1' \
    "$ended.100000" "$state/task.turn-ended" || fail "could not set the earlier Codex notification"
  printf '0:%s' "$ended" > "$state/.seen-task_turn-ended"
  mkdir "$dir/darwin-replay"
  bash -c '
    . "$1"
    _FM_UNAME=Darwin
    marker=$(fm_wake_signal_seen_path "$2" "$3")
    fm_wake_signal_sig "$3" > "$marker" && fm_wake_signal_reported_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$dir/darwin-replay" "$state/task.turn-ended" \
    || fail "the first Darwin notification was not recognized as reported"
  perl -MTime::HiRes=utime -e 'utime($ARGV[0], $ARGV[0], $ARGV[1]) or exit 1' \
    "$ended.800000" "$state/task.turn-ended" || fail "could not set the later Codex notification"
  bash -c '
    . "$1"
    _FM_UNAME=Darwin
    fm_wake_signal_sig "$3" >/dev/null && ! fm_wake_signal_reported_current "$2" "$3" || exit 1
    marker=$(fm_wake_signal_seen_path "$2" "$3")
    printf "0:%s.000000\n" "$4" > "$marker"
    ! fm_wake_signal_reported_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$dir/darwin-replay" "$state/task.turn-ended" "$ended" \
    || fail "the Darwin replay filter collapsed the second notification"
  watch_bg "$state" "$dir/fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "Codex without same-turn evidence was absorbed"; }
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "Codex turn-end did not surface: $(cat "$out")"
  [ "$(cat "$state/.seen-task_turn-ended")" = "$(seen_sig "$state/task.turn-ended")" ] \
    || fail "the watcher did not replace the ambiguous signature with the precise report"
  pass "a second Codex notification stays actionable with a legacy same-second signature"
}

test_pi_family_inner_turn_end_after_done_surfaces() {
  local harness event dir state out pid record started
  for harness in pi omp; do
    case "$harness" in pi) event='agent-settled' ;; omp) event='agent-end' ;; esac
    dir=$(trailing_done_case "trailing-done-$harness"); state="$dir/state"; out="$dir/watch.out"
    printf 'kind=ship\nharness=%s\n' "$harness" > "$state/task.meta"
    : > "$state/task.turn-ended"
    "$ROOT/bin/fm-busy-event.sh" apply "$state" task idle --current-gen --source "$harness-ext" --event "$event" \
      || fail "could not record $harness settlement"
    record=$(bash -c '. "$1"; fm_busy_record_read "$2" task' _ "$ROOT/bin/fm-busy-lib.sh" "$state") \
      || fail "could not read the $harness lifecycle record"
    read -r _ _ _ _ _ started _ <<< "$record"
    [ "$started" = 0 ] || fail "$harness settlement carried unused start provenance"
    watch_bg "$state" "$dir/fakebin" "$out"
    pid=$!
    wait_for_exit "$pid" 100 || { reap "$pid"; fail "$harness inner turn-end was suppressed as a trailing completion"; }
    grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "$harness turn-end did not surface: $(cat "$out")"
  done
  pass "Pi and Oh My Pi inner turn-ends stay actionable after done and nearby settlement"
}

test_turn_end_trailing_done_exceptions_surface() {
  local dir state fakebin out pid
  # A fresh done: and its turn-end in one batch still wake.
  dir=$(trailing_done_case trailing-done-fresh); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  rm -f "$state/.seen-task_status"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a fresh done: with its turn-end was absorbed"; }
  grep -F "$state/task.status" "$out" >/dev/null || fail "a fresh done: did not surface: $(cat "$out")"

  # A steer written after the done: means more work; its turn-end surfaces.
  dir=$(trailing_done_case trailing-done-steered); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  sleep 1.1
  printf 'schema=fm-task-inbox.v1\nat=x\n--\nrun no-mistakes\n' > "$state/task.inbox/handled/002.msg"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a turn-end after a post-done steer was absorbed"; }
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "the post-steer turn-end did not surface: $(cat "$out")"

  # A turn-end long after the done: is not its trailing turn-end.
  dir=$(trailing_done_case trailing-done-late); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  set_mtime "$(( $(date +%s) - 3600 ))" "$state/task.status"
  printf '%s' "$(seen_sig "$state/task.status")" > "$state/.seen-task_status"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a turn-end an hour after done: was absorbed"; }
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "the late turn-end did not surface: $(cat "$out")"

  # A decision opened after the done: makes the task unfinished again.
  dir=$(trailing_done_case trailing-done-open); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf 'needs-decision [key=cache]: keep the cache?\n' >> "$state/task.status"
  printf '%s' "$(seen_sig "$state/task.status")" > "$state/.seen-task_status"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a turn-end with a decision opened after done: was absorbed"; }
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "the open-decision turn-end did not surface: $(cat "$out")"
  pass "a fresh done:, a post-done steer, a late turn-end, and a decision opened after done: each still surface"
}

test_turn_end_after_explicit_typed_followup_surfaces() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(trailing_done_case trailing-done-typed); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  fm_write_meta "$state/task.meta" "window=test:w1:p1" "backend=herdr" "kind=ship" "harness=claude"
  install_fake_herdr "$fakebin" "$state"
  printf 'idle\n' > "$state/native-agent"
  claude_turn_stop "$state" task
  printf '%s' "$(seen_sig "$state/task.turn-ended")" > "$state/.seen-task_turn-ended"
  sleep 1.1
  PATH="$fakebin:$PATH" FM_HOME="$dir" FM_STATE_OVERRIDE="$state" FM_SEND_SETTLE=0 \
    FM_TEST_BUSY_EVENT="$ROOT/bin/fm-busy-event.sh" \
    "$ROOT/bin/fm-send.sh" test:w1:p1 'Please check one more thing' \
    || fail "explicit typed follow-up could not be submitted"
  [ "$(cat "$state/typed-prompt")" = 'Please check one more thing' ] || fail "the follow-up was not typed"
  [ -z "$(find "$state/task.inbox" -mindepth 1 -maxdepth 1 ! -name handled -print)" ] \
    || fail "the explicit follow-up used the inbox"
  printf 'idle\n' > "$state/native-agent"
  claude_turn_stop "$state" task
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "the explicit typed follow-up turn-end was swallowed"; }
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "typed follow-up stop did not surface: $(cat "$out")"
  pass "a typed follow-up can stop without a status append and still wake after done"
}

# --- a no-verb signal whose crew is NOT provably working SURFACES -------------
# This is the swallowed-finish fix: a crew that finished (or stopped and waits)
# reports its final turn-end with no captain-relevant status and no running
# pipeline, so the wake must surface instead of being absorbed.

test_turn_ended_not_working_surfaced() {
  local dir state fakebin out drain_out pid
  dir=$(make_case turn-ended-stopped); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  : > "$state/task.turn-ended"
  # No running pipeline, no busy pane: the crew has stopped (e.g. it finished via
  # an interactive menu and wrote no done: status). Default unknown verdict.
  export FM_FAKE_CREW_STATE='state: unknown · source: none · no current-state source available'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not surface a turn-end whose crew is not provably working"
  grep -F "signal: $state/task.turn-ended" "$out" >/dev/null || fail "watcher did not print the surfaced turn-end signal"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the surfaced turn-end failed"
  grep "$(printf '\tsignal\t')" "$drain_out" | grep -F "$state/task.turn-ended" >/dev/null || fail "surfaced turn-end was not queued"
  pass "a bare turn-end whose crew is not provably working is surfaced (the swallowed-finish fix)"
}

test_free_text_progress_surfaces() {
  command -v jq >/dev/null 2>&1 || { pass "free-text progress test skipped without jq"; return; }
  local dir state fakebin out pid scenario
  for scenario in prose mixed; do
    context_case "$scenario-progress"
    printf 'idle\n' > "$state/native-agent"
    printf 'Migration stopped on expired credentials\n' >> "$state/native.status"
    if [ "$scenario" = mixed ]; then
      printf 'working: checking the next step\n' >> "$state/native.status"
    fi
    watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 \
      'FM_FAKE_CREW_STATE=state: idle · source: pane · idle worker'
    pid=$!
    wait_for_exit "$pid" 100 || { reap "$pid"; fail "$scenario status span was absorbed"; }
    assert_grep "signal: $state/native.status" "$out" "$scenario status span did not surface"
    clear_rotation_stubs
  done
  pass 'free-text status surfaces on an idle worker even with later routine progress in the same span'
}

test_self_announced_close_does_not_rewake_but_next_note_does() {
  local dir state fakebin out status_file pid rc
  dir=$(make_case self-close-quiet); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'needs-decision [key=k1]: pick one\n' > "$status_file"
  prime_status_seen "$state" "$status_file" || fail "could not prime the announced baseline"
  # The home's own bookkeeping close, written through the guarded
  # self-announced append this home's answerers use.
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_wake_status_append_self_announced "$2" "$3" "resolved [key=k1]: answered: closed by this home"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" "$status_file" || rc=$?
  [ "$rc" -eq 0 ] || fail "the bookkeeping close was not self-announced (rc=$rc)"
  export FM_FAKE_CREW_STATE='state: unknown · source: none · idle worker'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "the home's own bookkeeping close re-woke its own watcher: $(cat "$out")"
  fi
  [ ! -s "$out" ] || { reap "$pid"; fail "self-announced close printed a wake reason: $(cat "$out")"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "self-announced close enqueued a durable wake"; }
  # A later, different note on the SAME task still wakes: dedup is keyed on the
  # exact announced bytes, never on task identity.
  printf 'needs-decision [key=k2]: a genuinely new decision\n' >> "$status_file"
  wait_for_exit "$pid" 100 || fail "a later different note after a self-announced close was swallowed"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the later note did not surface as a signal"
  pass "a self-announced close never wakes its own home, and the next real note still does"
}

test_self_announced_close_after_open_decisions_fold_does_not_rewake() {
  local dir state fakebin out status_file pid rc
  dir=$(make_case self-close-after-fold); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'needs-decision [key=k1]: pick one\n' > "$status_file"
  # Session-start drain folds OPEN DECISIONS without writing a watcher seen
  # marker. That is the issue 4767 path: the supervisor then closes the listed
  # decision and must not get a signal wake of its own resolved line.
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    status_open_decisions_incremental "$2" >/dev/null
  ' _ "$ROOT/bin/fm-classify-lib.sh" "$status_file" \
    || fail "could not fold the open decision"
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_wake_status_append_self_announced "$2" "$3" "resolved [key=k1]: answered: closed after fold"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" "$status_file" || rc=$?
  [ "$rc" -eq 0 ] || fail "the bookkeeping close after OPEN DECISIONS fold was not self-announced (rc=$rc)"
  export FM_FAKE_CREW_STATE='state: unknown · source: none · idle worker'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "a close after OPEN DECISIONS fold re-woke its own watcher: $(cat "$out")"
  fi
  [ ! -s "$out" ] || { reap "$pid"; fail "folded close printed a wake reason: $(cat "$out")"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "folded close enqueued a durable wake"; }
  printf 'blocked: worker still needs help\n' >> "$status_file"
  wait_for_exit "$pid" 100 || fail "a later worker line after a folded close was swallowed"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the later worker line did not surface as a signal"
  pass "a close after OPEN DECISIONS fold never wakes its own home, and the next real note still does"
}

# Any actor's drain folds OPEN DECISIONS, including a Pi branch drain, so a
# fold is no proof the watcher's owner saw the line. A fresh worker decision the
# fold already read must still wake when this home appended nothing.
test_folded_worker_decision_without_home_append_still_wakes() {
  local dir state fakebin out status_file pid
  dir=$(make_case folded-decision-wakes); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'working: building\n' > "$status_file"
  prime_status_seen "$state" "$status_file" || fail "could not prime the announced baseline"
  printf 'needs-decision [key=k3]: pick a region\n' >> "$status_file"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>"$dir/fold.err" \
    || fail "the OPEN DECISIONS fold drain failed"
  export FM_FAKE_CREW_STATE='state: unknown · source: none · idle worker'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "a folded worker decision with no home append was swallowed"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the folded worker decision did not surface as a signal: $(cat "$out")"
  pass "a folded worker decision with no home append still wakes"
}

# Two distinct --resolve-key answers to decisions the watcher never classified
# leave the marker alone, since a fold is no proof the watcher's owner saw them.
# That costs one wake for the worker's decisions, not one per answer, because
# both answers ride inside the same surfaced span; the watcher's own commit
# then covers them, so the next cycle is quiet and the next real note still
# wakes. The ledger's separate job - vouching for owned bytes the watcher has
# NOT classified - is pinned at library level by
# test_separate_self_announced_answers_after_fold_are_owned.
test_separate_self_announced_answers_after_fold_wake_once() {
  local dir state fakebin out status_file pid rc answer
  dir=$(make_case multi-answer-fold); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  {
    printf 'needs-decision [key=k1]: pick REST or RPC\n'
    printf 'needs-decision [key=k2]: pick us-east or eu-west\n'
  } > "$status_file"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>"$dir/fold.err" \
    || fail "the OPEN DECISIONS fold drain failed"
  for answer in 'resolved [key=k1]: answered: REST' 'resolved [key=k2]: answered: eu-west'; do
    rc=0
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; fm_wake_status_append_self_announced "$2" "$3" "$4"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" "$status_file" "$answer" || rc=$?
    [ "$rc" -eq 1 ] || fail "an answer over unclassified worker decisions did not fail toward waking (rc=$rc)"
  done
  export FM_FAKE_CREW_STATE='state: unknown · source: none · idle worker'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "the unclassified worker decisions were swallowed"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the worker decisions did not surface as a signal: $(cat "$out")"
  ack_stopped_cycle "$state" || fail "could not handle the worker decisions' wake"
  : > "$out"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "the owned answers re-woke the watcher: $(cat "$out")"
  fi
  [ ! -s "$out" ] || { reap "$pid"; fail "the owned answers printed a wake reason: $(cat "$out")"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "the owned answers enqueued another durable wake"; }
  printf 'blocked: need staging credentials\n' >> "$status_file"
  wait_for_exit "$pid" 100 || fail "a later worker line after two owned answers was swallowed"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the later worker line did not surface as a signal"
  pass "separate answers over unclassified decisions wake once, and the next real note still does"
}

test_self_announced_close_after_fold_still_surfaces_folded_worker_failure() {
  local dir state fakebin out status_file pid rc
  dir=$(make_case self-close-folded-failure); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'needs-decision [key=budget]: approve spend?\n' > "$status_file"
  prime_status_seen "$state" "$status_file" || fail "could not prime the announced baseline"
  # While no watcher runs, the worker reports a failure and moves on. The
  # session-start fold reads through both lines but lists only the open
  # decision, so the supervisor's close must not hide the failure.
  printf 'failed: crew c3 hit an unrecoverable migration error\nworking: retrying c3 in a fresh worktree\n' \
    >> "$status_file"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    status_open_decisions_incremental "$2" >/dev/null
  ' _ "$ROOT/bin/fm-classify-lib.sh" "$status_file" \
    || fail "could not fold the open decision"
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_wake_status_append_self_announced "$2" "$3" "resolved [key=budget]: answered: approved"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" "$status_file" || rc=$?
  [ "$rc" -eq 1 ] || fail "a close over a folded worker failure was self-announced (rc=$rc)"
  export FM_FAKE_CREW_STATE='state: unknown · source: none · idle worker'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "the folded worker failure was swallowed by the supervisor's close"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "the folded worker failure did not surface as a signal: $(cat "$out")"
  pass "a close after OPEN DECISIONS fold still surfaces a worker failure inside the folded span"
}

# --- actionable wakes are surfaced (queue + exit) ---------------------------

test_actionable_signal_surfaced() {
  local dir state fakebin out drain_out status_file pid
  dir=$(make_case actionable-signal); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  status_file="$state/task.status"
  printf 'working: setup\nneeds-decision: pick A or B\n' > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for an actionable needs-decision signal"
  grep -F "signal: $status_file" "$out" >/dev/null || fail "watcher did not print the actionable signal reason"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the actionable signal failed"
  grep "$(printf '\tsignal\t')" "$drain_out" | grep -F "$status_file" >/dev/null || fail "actionable signal was not queued"
  [ -s "$state/.hb-surfaced-task" ] || fail "actionable signal did not record the surfaced marker"
  pass "captain-relevant signal is surfaced (queue + exit) and marked surfaced"
}

# A needs-decision status append surfaced through this actionable signal path
# queues as an ordinary signal-kind wake carrying the needs-decision: payload
# prefix so consumers can distinguish it from routine signals.
test_needs_decision_signal_payload_marked_for_branch_exclusion() {
  local dir state fakebin out status_file pid
  dir=$(make_case needs-decision-payload); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'working: setup\nneeds-decision: pick A or B\n' > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for an actionable needs-decision signal"
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    || fail "a needs-decision signal row was not payload-marked needs-decision: $(cat "$state/.wake-queue")"
  pass "a needs-decision signal row's queued payload is marked needs-decision:"
}

# A needs-decision whose key transition was rejected by the reserved-key
# vocabulary is reported as a "reconciliation-required: " wrapped event
# (fm-classify-lib.sh's status_span_first_actionable_record), but it is still a
# needs-decision signal that this path routes directly to main - the payload
# marker must not be fooled by that wrapper.
test_needs_decision_reconciliation_required_still_marked() {
  local dir state fakebin out status_file pid
  dir=$(make_case needs-decision-reconciliation); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'needs-decision [key=pending-reply-x]: unrelated request\nworking: awaiting reconciliation\n' \
    > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for a rejected-reserved-key needs-decision"
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    || fail "a reconciliation-required needs-decision row was not payload-marked for branch exclusion: $(cat "$state/.wake-queue")"
  pass "a reconciliation-required needs-decision row's queued payload is still marked needs-decision:"
}

# A captain-held declaration is itself actionable. Positive evidence that the
# crew is still working must not absorb the signal before its main-only marker
# can be delivered.
test_captain_held_signal_payload_marked_for_branch_exclusion() {
  local dir state fakebin out status_file pid
  dir=$(make_case captain-held-signal-payload); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'captain-held [key=route]: awaiting the captain\n' > "$status_file"
  export FM_FAKE_CREW_STATE='state: working · source: run-step · still wrapping up'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher absorbed a captain-held signal while the crew was still working"
  grep -F "signal: $status_file" "$out" >/dev/null \
    || fail "a captain-held signal changed its wake reason: $(cat "$out")"
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    || fail "a captain-held signal was not payload-marked for branch exclusion: $(cat "$state/.wake-queue")"
  pass "a captain-held signal stays actionable while the crew is still working"
}

test_pending_reply_escalation_signal_payload_marked_for_branch_exclusion() {
  local dir state fakebin out status_file pid corr
  dir=$(make_case pending-reply-escalation-payload); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  corr=0123456789abcdef
  printf 'blocked [key=pending-reply-%s]: pending-reply-missed: task=task pending-reply-id=%s request=finish report\n' \
    "$corr" "$corr" > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for a pending-reply escalation"
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    || fail "a pending-reply escalation was not payload-marked for branch exclusion: $(cat "$state/.wake-queue")"
  pass "a pending-reply escalation is marked for main-only routing"
}

test_ordinary_blocked_signal_payload_remains_branch_eligible() {
  local dir state fakebin out status_file pid
  dir=$(make_case ordinary-blocked-payload); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'blocked [key=dependency]: waiting for an upstream release\n' > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for an ordinary blocked event"
  grep -F "$(printf 'signal\ttask.status\tsignal:')" "$state/.wake-queue" >/dev/null \
    || fail "an ordinary blocked event lost ordinary signal payload formatting: $(cat "$state/.wake-queue")"
  if grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null; then
    fail "an ordinary blocked event was marked as a needs-decision escalation"
  fi
  pass "an ordinary blocked event keeps ordinary signal payload formatting"
}

# A routine (non-needs-decision) captain-relevant event must keep its ordinary
# payload: only a genuine needs-decision gets the exclusion marker.
test_routine_signal_payload_not_marked_needs_decision() {
  local dir state fakebin out status_file pid
  dir=$(make_case routine-signal-payload); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'working: setup\ndone: migration complete ; needs-decision: documented in follow-up\n' > "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "watcher did not exit for an actionable done signal"
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    && fail "a routine done signal was incorrectly payload-marked needs-decision: $(cat "$state/.wake-queue")"
  grep -F "$(printf 'signal\ttask.status\tsignal:')" "$state/.wake-queue" >/dev/null \
    || fail "a routine signal lost its ordinary payload: $(cat "$state/.wake-queue")"
  pass "a routine event containing a needs-decision phrase keeps its ordinary payload, unmarked"
}

# The reported bug, end to end through a real watcher: a crew reports something
# the captain must act on and then keeps appending routine progress, which is
# ordinary while the watcher lingers its signal grace window to coalesce a status
# write with the same turn's turn-end. Classifying only the last line reads the
# batch as routine, and because the crew IS provably working the no-verb fallback
# absorbs it too - the .seen-* suppressor then advances and nothing ever re-reads
# the event, so the work stalls with the captain never told.
test_actionable_signal_survives_a_later_routine_append() {
  local dir state fakebin out drain_out status_file sig pid
  dir=$(make_case actionable-masked); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  status_file="$state/task.status"
  # Everything through "working: setup" was already classified, so this asserts
  # the newly appended span, not merely a whole-file re-read.
  printf 'working: setup\n' > "$status_file"
  sig=$(seen_sig "$status_file"); printf '%s' "$sig" > "$state/.seen-task_status"
  printf 'needs-decision: pick A or B\nworking: still tidying the branch\n' >> "$status_file"
  # Positive evidence the crew is still working, so the no-verb fallback cannot
  # rescue the wake: only reading the event itself can surface it.
  export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 \
    || { reap "$pid"; fail "watcher absorbed a needs-decision hidden behind a later working: line"; }
  grep -F "signal: $status_file" "$out" >/dev/null || fail "watcher did not print the actionable signal reason"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the masked signal failed"
  grep "$(printf '\tsignal\t')" "$drain_out" | grep -F "$status_file" >/dev/null \
    || fail "the masked actionable signal was not queued"
  unset FM_FAKE_CREW_STATE
  pass "a captain event hidden behind a later routine append is still surfaced (queue + exit)"
}

# The worker's own threshold and readiness reports go to the watcher's
# automatic handoff (bin/fm-context-rotate.sh): a routine rotation sends one
# steer and relaunches without a supervisor wake, and only a readiness report
# with no handoff in flight wakes it.
test_context_rotation_reports_are_handled_silently() {
  command -v jq >/dev/null 2>&1 || { pass "context report test skipped without jq"; return; }
  local dir state fakebin out pid now
  context_case context-rotation-reports
  now=$(date +%s)
  printf '%s\n' "working [at=$now]: context rotation at 66%" 'working: still compiling' >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'threshold self-report'
  [ "$(rotation_sends "$dir")" = 1 ] || fail "the threshold report did not send exactly one handoff steer"
  grep -F 'Context rotation handoff (66% context when first seen)' "$dir/send.log" >/dev/null \
    || fail "the handoff steer did not carry the reported reading: $(cat "$dir/send.log")"
  [ "$(rotation_state "$state")" = sent ] || fail "the threshold report did not record the handoff"
  expect_context_silent "$state" "$fakebin" "$out" 'sweeps of an unchanged handoff'
  absorbed_lines "$state" 'context rotation' 1 \
    || fail "only the sent handoff should be logged: $(cat "$state/.watch-triage.log")"
  obey_rotation_handoff "$dir" "$state"
  printf '%s\n' "working [at=$now]: context rotation ready" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'verified readiness report'
  grep -F 'native relaunch --note Context rotation ' "$dir/control.log" >/dev/null \
    || fail "the readiness report did not relaunch the worker: $(cat "$dir/control.log")"
  [ ! -e "$state/native.rotation-handoff" ] || fail "the completed handoff kept its record"
  printf '%s\n' "working [at=$now]: context rotation ready" >> "$state/native.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a readiness report with no handoff in flight did not wake"; }
  assert_grep 'stale: test:w1:p1 (context rotation for native at ?%: the worker reported ready but no automatic handoff is in flight' \
    "$out" 'unexpected readiness wake'
  [ "$(grep -c . "$dir/control.log")" = 1 ] || fail "an unexpected readiness report relaunched the worker again"
  ack_stopped_cycle "$state" || fail "could not acknowledge the readiness escalation"
  clear_rotation_stubs
  pass "a routine rotation report hands off and relaunches silently, and an unexpected readiness report wakes once"
}

test_context_rotation_in_stock_lab_home() (
  command -v jq >/dev/null 2>&1 || { pass "stock lab rotation skipped without jq"; return; }
  local dir state fakebin out now name override
  name=stock-lab-rotation
  "$ROOT/bin/fm-lab-home.sh" create "$TMP_ROOT/$name" >/dev/null || fail "could not mark the lab home"
  context_case "$name"
  for override in "${!FM_@}"; do
    case "$override" in *_OVERRIDE) unset "$override" ;; esac
  done
  unset FM_CONTEXT_ROTATE_SEND_BIN
  export FM_HOME="$dir" NO_MISTAKES_GATE=1 FM_GATE_REFUSE_BYPASS=0
  now=$(date +%s)
  printf 'working [at=%s]: context rotation at 65%%\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'stock lab threshold report' env -u FM_STATE_OVERRIDE
  [ "$(rotation_state "$state")" = sent ] || fail "stock lab did not record a sent handoff"
  local inbox="$state/native.inbox"
  local -a messages=("$inbox"/*.msg)
  [ "${#messages[@]}" = 1 ] && [ -f "${messages[0]}" ] || fail "stock lab did not enqueue exactly one steer"
  grep -F 'Context rotation handoff (65% context when first seen)' "${messages[0]}" >/dev/null || fail "wrong stock lab steer"
  mkdir -p "$dir/data/native"
  printf 'Next: continue\n' > "$dir/data/native/rotation-notes-1.md"
  touch "$inbox/handled/${messages[0]##*/}.read"
  mv "${messages[0]}" "$inbox/handled/"
  sed 's/^spawn_gen=.*/spawn_gen=s2.1.1/' "$state/native.meta" > "$state/native.replacement-meta"
  printf 'working [at=%s]: context rotation ready\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'stock lab readiness report' env -u FM_STATE_OVERRIDE
  grep -Fx 'spawn_gen=s2.1.1' "$state/native.meta" >/dev/null || fail "stock lab did not reach relaunch"
  [ ! -e "$state/native.rotation-handoff" ] || fail "stock lab kept a completed handoff"
  pass "stock lab rotation enqueues once and reaches guarded relaunch without a wake"
)

test_watcher_rotation_ready_after_span_capture() {
  command -v jq >/dev/null 2>&1 || { pass "rotation append race skipped without jq"; return; }
  local dir state fakebin out now reader pid record i=0
  context_case rotation-span-capture
  now=$(date +%s)
  printf 'working [at=%s]: context rotation at 66%%\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'handoff before the append race'
  obey_rotation_handoff "$dir" "$state"
  record=$(cat "$state/native.rotation-handoff")
  printf '%s at=%s\n' "${record% at=*}" "$((now - 2700))" > "$state/native.rotation-handoff"
  printf 'working: wrapping up\n' >> "$state/native.status"
  printf 'working [at=%s]: context rotation ready\n' "$now" > "$state/ready-to-append"
  reader="$fakebin/append-during-span"
  cat > "$reader" <<'SH'
#!/usr/bin/env bash
if [ "$1" = "$FM_STATE_OVERRIDE/native.status" ] && [ -f "$FM_STATE_OVERRIDE/ready-to-append" ]; then
  cat "$FM_STATE_OVERRIDE/ready-to-append" >> "$1"
  rm "$FM_STATE_OVERRIDE/ready-to-append"
fi
dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null
SH
  chmod +x "$reader"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_STATUS_SPAN_READER="$reader"
  pid=$!
  while [ ! -s "$dir/control.log" ] && [ "$i" -lt 100 ]; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  if [ ! -s "$dir/control.log" ] || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "readiness appended during classification woke: $(cat "$out")"
  fi
  reap "$pid"
  [ ! -e "$state/ready-to-append" ] && [ "$(grep -c . "$dir/control.log")" = 1 ] \
    || fail 'readiness appended after the captured endpoint was lost'
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || fail 'the append race queued a wake'
  clear_rotation_stubs
  pass 'readiness appended during the bounded read at the deadline is handled in the next poll'
}

test_watcher_rotation_ready_beats_timeout_and_absorbs_old_stop() {
  command -v jq >/dev/null 2>&1 || { pass "rotation deadline and Stop test skipped without jq"; return; }
  local dir state fakebin out now record
  context_case rotation-deadline-stop
  now=$(date +%s)
  printf 'working [at=%s]: context rotation at 66%%\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'handoff before the worker yields'
  obey_rotation_handoff "$dir" "$state"
  claude_turn_arm "$state" native
  claude_turn_start "$state" native
  now=$(date +%s)
  printf 'working [at=%s]: context rotation ready\n' "$now" >> "$state/native.status"
  "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen \
    --source claude-hook --event stop --notify-turn-end || fail "could not publish old Stop"
  printf 'idle\n' > "$state/native-agent"
  record=$(cat "$state/native.rotation-handoff")
  printf '%s at=%s\n' "${record% at=*}" "$((now - 2700))" > "$state/native.rotation-handoff"
  expect_context_silent "$state" "$fakebin" "$out" 'readiness at the deadline with the old Stop marker'
  [ "$(grep -c . "$dir/control.log")" = 1 ] || fail 'readiness at the deadline did not relaunch'
  [ ! -e "$state/native.rotation-handoff" ] || fail 'deadline handling retained the completed handoff'
  clear_rotation_stubs
  pass 'readiness at the deadline wins and its verified old Stop marker stays silent'
}

test_watcher_rotation_absorbs_late_old_stop_after_restart() {
  command -v jq >/dev/null 2>&1 || { pass "late rotation Stop test skipped without jq"; return; }
  local dir state fakebin out now old_busy pid
  context_case rotation-late-stop
  now=$(date +%s)
  printf 'working [at=%s]: context rotation at 66%%\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'handoff before the late Stop'
  obey_rotation_handoff "$dir" "$state"
  claude_turn_arm "$state" native
  old_busy=$(cat "$state/native.busy-gen")
  sed 's/^spawn_gen=s1\.1\.1$/spawn_gen=s2.1.1/' "$state/native.meta" > "$state/native.replacement-meta"
  printf 'working [at=%s]: context rotation ready\n' "$now" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'rotation without a Stop in the final scan'
  [ "$(grep -c . "$dir/control.log")" = 1 ] || fail 'readiness did not relaunch'
  printf 'idle\n' > "$state/native-agent"
  claude_turn_arm "$state" native
  if "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --gen "$old_busy" \
    --source claude-hook --event stop --notify-turn-end 2>/dev/null; then
    fail 'the retired hook wrote a notification for the replacement'
  fi
  [ ! -e "$state/native.turn-ended" ] || fail 'the rejected Stop wrote a marker'
  touch "$state/native.turn-ended"
  expect_context_silent "$state" "$fakebin" "$out" 'late legacy Stop from the rotation'
  claude_turn_start "$state" native
  "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen \
    --source claude-hook --event stop --notify-turn-end || fail "could not publish replacement Stop"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail 'the replacement Stop was swallowed'; }
  assert_grep "signal: $state/native.turn-ended" "$out" 'the replacement Stop did not surface'
  clear_rotation_stubs
  pass 'a retired Claude Stop stays silent after watcher restart and the replacement Stop surfaces'
}

test_non_claude_turn_end_coalescing_and_rotation() {
  command -v jq >/dev/null 2>&1 || { pass "non-Claude turn-end test skipped without jq"; return; }
  local dir state fakebin out harness old_gen new_gen now pid
  for harness in codex pi omp; do
    context_case "rotation-notify-$harness"
    sed "s/^harness=claude$/harness=$harness/" "$state/native.meta" > "$dir/native.meta"
    mv "$dir/native.meta" "$state/native.meta"
    printf 'idle\n' > "$state/native-agent"
    case "$harness" in
      codex) old_gen=s1.1.1 ;;
      *) old_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" native) || fail "could not arm $harness" ;;
    esac
    now=$(date +%s)
    printf 'working [at=%s]: context rotation at 66%%\nresolved: preflight passed\n' "$now" >> "$state/native.status"
    "$ROOT/bin/fm-busy-event.sh" notify "$state" native --gen "$old_gen" || fail "$harness could not notify"
    expect_context_silent "$state" "$fakebin" "$out" "$harness current turn end with progress"
    [ "$(cat "$state/.seen-native_turn-ended")" = "$(seen_sig "$state/native.turn-ended")" ] \
      || fail "$harness current turn end was not classified"
    obey_rotation_handoff "$dir" "$state"
    sed 's/^spawn_gen=.*/spawn_gen=s2.1.1/' "$state/native.meta" > "$state/native.replacement-meta"
    printf 'working [at=%s]: context rotation ready\n' "$now" >> "$state/native.status"
    "$ROOT/bin/fm-busy-event.sh" notify "$state" native --gen "$old_gen" || fail "$harness could not notify before rotation"
    expect_context_silent "$state" "$fakebin" "$out" "$harness readiness with old turn end"
    [ "$(grep -c . "$dir/control.log")" = 1 ] || fail "$harness readiness did not relaunch"
    case "$harness" in
      codex) new_gen=s2.1.1 ;;
      *) new_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" native) || fail "could not rearm $harness" ;;
    esac
    if "$ROOT/bin/fm-busy-event.sh" notify "$state" native --gen "$old_gen" 2>/dev/null; then
      fail "$harness old writer notified the replacement"
    fi
    "$ROOT/bin/fm-busy-event.sh" notify "$state" native --gen "$new_gen" || fail "$harness replacement could not notify"
    watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
    pid=$!
    wait_for_exit "$pid" 100 || { reap "$pid"; fail "$harness bare replacement turn end was swallowed"; }
    assert_grep "signal: $state/native.turn-ended" "$out" "$harness bare replacement turn end did not surface"
    clear_rotation_stubs
  done
  pass 'Codex, Pi, and Oh My Pi coalesce routine turn ends and preserve fresh bare notifications after rotation'
}

test_agy_background_step_defers_idle_inbox_escalation() {
  command -v jq >/dev/null 2>&1 || { pass "Antigravity inbox test skipped without jq"; return; }
  local dir state fakebin out pid
  context_case agy-inbox-background
  sed 's/^harness=claude$/harness=agy/' "$state/native.meta" > "$dir/agy.meta"
  mv "$dir/agy.meta" "$state/native.meta"
  printf 'idle\n' > "$state/native-agent"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1/bin/fm-task-inbox-lib.sh"
    rec=$(fm_task_inbox_write "$2" native "please continue") || exit 1
    for n in 1 2 3; do fm_task_inbox_record_ring "$2" native "$rec" || exit 1; done
  ' _ "$ROOT" "$state" || fail 'could not stage the exhausted Antigravity inbox ladder'
  printf '%s\n' '>' '──── ctx 4% ──' '● [13:23:15] checking the build running' \
    '────────' '? for shortcuts' > "$state/native-screen"
  FM_TASK_INBOX_GRACE_SECS=0 expect_context_silent "$state" "$fakebin" "$out" 'Antigravity background step'
  printf '%s\n' '- [13:23:15] migration still running' '────────' '>' \
    '──── ctx 4% ──' '? for shortcuts' > "$state/native-screen"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_TASK_INBOX_GRACE_SECS=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail 'an idle Antigravity worker never escalated'; }
  assert_grep 'still unhandled after 3 doorbell delivery attempts with an idle pane' "$out" 'the idle Antigravity alert was lost'
  clear_rotation_stubs
  pass 'Antigravity holds the idle inbox escalation while a background step is running'
}

context_case() {  # <name> - sets the caller's dir, state, fakebin and out
  dir=$(make_case "$1"); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  install_fake_herdr "$fakebin" "$state"
  install_rotation_stubs "$dir"
  printf 'working\n' > "$state/native-agent"
  context_status "$state" 'working: compiling'
  context_meta "$state" s1.1.1
}

# Recording send and relaunch stubs for the automatic handoff. The send stub
# writes the steer into the real inbox through the production library, so the
# handoff record can name it; both log one line per call under the case dir.
# The case's config opts its claude worker into rotation, which is off by default.
install_rotation_stubs() {  # <case-dir>
  local dir=$1
  mkdir -p "$dir/config"
  printf '65\n' > "$dir/config/context-rotation-percent"
  cat > "$dir/fakebin/fm-rotate-send" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_SEND_LOG"
# shellcheck disable=SC1091
. "$FM_TEST_ROOT/bin/fm-task-inbox-lib.sh"
record=$(fm_task_inbox_write "$FM_STATE_OVERRIDE" "$1" "$2") || exit 1
[ "${FM_SEND_PRINT_INBOX_RECORD:-0}" != 1 ] || printf 'inbox-record: %s\n' "${record##*/}"
SH
  cat > "$dir/fakebin/fm-rotate-control" <<'SH'
#!/usr/bin/env bash
# shellcheck disable=SC1091
. "$FM_TEST_ROOT/bin/fm-gate-refuse-lib.sh"
fm_refuse_if_gate_agent
state=${FM_STATE_OVERRIDE:-$FM_HOME/state}
printf '%s\n' "$*" >> "$FM_TEST_CONTROL_LOG"
if [ -f "$state/$1.replacement-meta" ]; then
  mv "$state/$1.replacement-meta" "$state/$1.meta"
fi
SH
  chmod +x "$dir/fakebin/fm-rotate-send" "$dir/fakebin/fm-rotate-control"
  : > "$dir/send.log"
  : > "$dir/control.log"
  FM_CONTEXT_ROTATE_SEND_BIN="$dir/fakebin/fm-rotate-send"
  FM_CONTEXT_ROTATE_CONTROL_BIN="$dir/fakebin/fm-rotate-control"
  FM_TEST_SEND_LOG="$dir/send.log"
  FM_TEST_CONTROL_LOG="$dir/control.log"
  FM_TEST_ROOT="$ROOT"
  FM_CONFIG_OVERRIDE="$dir/config"
  export FM_CONTEXT_ROTATE_SEND_BIN FM_CONTEXT_ROTATE_CONTROL_BIN FM_TEST_SEND_LOG FM_TEST_CONTROL_LOG FM_TEST_ROOT FM_CONFIG_OVERRIDE
}

clear_rotation_stubs() {
  unset FM_CONTEXT_ROTATE_SEND_BIN FM_CONTEXT_ROTATE_CONTROL_BIN FM_TEST_SEND_LOG FM_TEST_CONTROL_LOG FM_TEST_ROOT FM_CONFIG_OVERRIDE
}

rotation_sends() { grep -c . "$1/send.log" 2>/dev/null || true; }  # <case-dir>

rotation_state() {  # <state> [task] - the handoff record's state, or nothing
  sed -n 's/.* state=\([a-z]*\) .*/\1/p' "$1/${2:-native}.rotation-handoff" 2>/dev/null
}

# Act as a worker that obeyed the latest handoff steer: write the notes it
# names, create the read receipt, and move the instruction into handled/.
obey_rotation_handoff() {  # <case-dir> <state>
  local dir=$1 inbox="$2/native.inbox" notes msg
  notes=$(grep -o '/[^ ]*/rotation-notes-[0-9]*\.md' "$dir/send.log" | tail -1)
  [ -n "$notes" ] || fail "no handoff steer named a notes path"
  msg=$(grep -lF -- "$notes" "$inbox"/*.msg 2>/dev/null | tail -1)
  [ -n "$msg" ] || fail "the handoff steer is not in the inbox"
  mkdir -p "${notes%/*}"
  printf '%s\n' '## Summary' 'next: continue' > "$notes"
  : > "$inbox/handled/${msg##*/}.read"
  mv "$msg" "$inbox/handled/"
}

context_meta() {  # <state> <spawn-generation> [task] [pane]
  local task=${3:-native} pane=${4:-w1:p1}
  fm_write_meta "$1/$task.meta" "window=test:$pane" "backend=herdr" "endpoint_task_id=$task" \
    "herdr_session=test" "herdr_workspace_id=w1" "herdr_tab_id=w1:t1" "herdr_pane_id=$pane" \
    "worktree=$1" "harness=claude" "kind=ship" "spawn_gen=$2"
}

context_status() {  # <state> <line>
  printf '%s\n' "$2" > "$1/native.status"
  prime_status_seen "$1" "$1/native.status" || fail "could not prime the context test status"
}

context_screen() {  # <state> <cell> [screen]
  local rule='────────────────────────'
  printf '%s\n' "$rule" '❯' "$rule" "  Opus | $2 | 7d 17%" > "$1/${3:-native-screen}"
}

# A crossing hands the worker off without a wake: exactly one new steer naming
# the reading, and a sent handoff record.
expect_context_handoff() {  # <case-dir> <state> <fakebin> <out> <percent> <message>
  local dir=$1 state=$2 before pid i=0
  before=$(rotation_sends "$dir")
  watch_bg "$state" "$3" "$4" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=0
  pid=$!
  while [ "$(rotation_sends "$dir")" = "$before" ] && [ "$i" -lt 100 ]; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "$6: woke: $(cat "$4")"; }
  reap "$pid"
  [ ! -s "$4" ] && [ ! -s "$state/.wake-queue" ] || fail "$6: queued a wake"
  [ "$(rotation_sends "$dir")" = "$((before + 1))" ] || fail "$6: did not send exactly one handoff steer"
  tail -1 "$dir/send.log" | grep -F "Context rotation handoff ($5% context)" >/dev/null \
    || fail "$6: the steer did not carry the reading: $(tail -1 "$dir/send.log")"
  [ "$(rotation_state "$state")" = sent ] || fail "$6: the handoff was not recorded as sent"
}

expect_context_silent() {  # <state> <fakebin> <out> <message> [env command prefix...]
  local state=$1 fakebin=$2 out=$3 message=$4 pid
  shift 4
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=0 "$@"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "$message: woke: $(cat "$out")"
  fi
  reap "$pid"
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || fail "$message: queued a wake"
}

# The watcher reads a live worker's context itself, through the real reader
# against a fake Herdr screen: one silent handoff per spawn generation.
test_watcher_context_threshold() {
  command -v jq >/dev/null 2>&1 || { pass "watcher context test skipped without jq"; return; }
  local dir state fakebin out
  context_case watcher-context
  context_screen "$state" 'no reading'
  expect_context_silent "$state" "$fakebin" "$out" "unknown reading"
  rm -f "$state/native-screen"
  expect_context_silent "$state" "$fakebin" "$out" "failed read"
  context_screen "$state" 'ctx 64%'
  expect_context_silent "$state" "$fakebin" "$out" "below the threshold"
  context_screen "$state" 'ctx 65%'
  context_status "$state" 'paused: waiting for the suite'
  expect_context_silent "$state" "$fakebin" "$out" "paused worker"
  context_status "$state" 'done: PR https://github.com/example/test/pull/7 checks green'
  expect_context_silent "$state" "$fakebin" "$out" "finished worker"
  context_status "$state" 'working: compiling'
  printf 'idle\n' > "$state/native-agent"
  expect_context_silent "$state" "$fakebin" "$out" "idle worker with a working status"
  [ "$(rotation_sends "$dir")" = 0 ] || fail "a worker below the threshold, waiting, finished, or idle was handed off"
  printf 'working\n' > "$state/native-agent"
  expect_context_handoff "$dir" "$state" "$fakebin" "$out" 65 "first crossing"
  context_screen "$state" 'ctx 69%'
  expect_context_silent "$state" "$fakebin" "$out" "staying above the threshold"
  context_screen "$state" 'ctx 79%'
  expect_context_silent "$state" "$fakebin" "$out" "context rising further after the handoff"
  [ "$(rotation_sends "$dir")" = 1 ] || fail "a session already handed off was sent another steer"
  context_meta "$state" s2.1.1
  context_screen "$state" 'ctx 66%'
  expect_context_handoff "$dir" "$state" "$fakebin" "$out" 66 "relaunched worker first sampled above the threshold"
  clear_rotation_stubs
  pass "the watcher hands a worker off once per session at or above the context threshold, silently, and is silent without a reading"
}

# Claude compacts its own context, so without an opt-in neither its screen nor
# its own report starts a handoff, and the watcher never samples its screen.
test_watcher_context_rotation_off_by_default() {
  command -v jq >/dev/null 2>&1 || { pass "rotation default test skipped without jq"; return; }
  local dir state fakebin out
  context_case watcher-context-off
  rm "$dir/config/context-rotation-percent"
  context_screen "$state" 'ctx 90%'
  printf 'working [at=%s]: context rotation at 90%%\n' "$(date +%s)" >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'worker with rotation off'
  [ "$(rotation_sends "$dir")" = 0 ] && [ ! -e "$state/native.rotation-handoff" ] \
    || fail 'a worker with rotation off was handed off'
  [ ! -e "$state/native.context-rotation" ] || fail 'a worker with rotation off was sampled'
  clear_rotation_stubs
  pass "a claude worker is neither sampled nor handed off unless the home opts in"
}

# A read that never returns is cut off, so the poll keeps running.
test_watcher_context_hung_read_is_bounded() {
  command -v jq >/dev/null 2>&1 || { pass "hung context read test skipped without jq"; return; }
  local dir state fakebin out pid reader reader_state
  context_case watcher-context-hung
  printf 's1.1.1 0\n' > "$state/native.context-rotation"
  set_mtime "$(( $(date +%s) - 7200 ))" "$state/native.context-rotation"
  # Opening a FIFO with no writer blocks the screen read.
  mkfifo "$state/native-screen"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=3600
  pid=$!
  wait_poll_cycle "$state" "$pid" 200 || { reap "$pid"; fail "a hung context read stalled the poll"; }
  reader=$(cat "$state/native-screen.reader") || { reap "$pid"; fail "the blocking pane read was never entered"; }
  reader_state=$(ps -p "$reader" -o stat= 2>/dev/null) || reader_state=''
  reap "$pid"
  case "$reader_state" in ''|Z*) ;; *) fail "the blocking pane read was still running after the poll" ;; esac
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || fail "a hung context read woke the supervisor"
  clear_rotation_stubs
  pass "a hung context read is bounded and silent"
}

test_watcher_context_self_report() {
  command -v jq >/dev/null 2>&1 || { pass "context self-report test skipped without jq"; return; }
  local dir state fakebin out pid
  context_case watcher-context-self-report
  context_meta "$state" s1740000000.1.1
  printf '%s\n' 'working [at=1740000000]: context rotation at 66%' 'working: still compiling' >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'current-session self-report'
  [ "$(rotation_sends "$dir")" = 1 ] || fail 'the self-report did not start exactly one handoff'
  context_screen "$state" 'ctx 67%'
  expect_context_silent "$state" "$fakebin" "$out" 'screen reading after a current-session report'
  [ "$(rotation_sends "$dir")" = 1 ] || fail 'a screen reading repeated the handoff a self-report started'
  context_meta "$state" s1740000001.1.1
  context_screen "$state" 'ctx 68%'
  expect_context_handoff "$dir" "$state" "$fakebin" "$out" 68 'replacement reading with the old report retained'
  printf '%s\n' 'working [at=1740000001]: context rotation at 69%' >> "$state/native.status"
  expect_context_silent "$state" "$fakebin" "$out" 'later self-report while its handoff is in flight'
  [ "$(rotation_sends "$dir")" = 2 ] || fail 'a self-report during an in-flight handoff sent another steer'
  clear_rotation_stubs
  pass "a self-report and a screen reading share one silent handoff per worker session"
}

test_watcher_context_samples_before_wake() {
  command -v jq >/dev/null 2>&1 || { pass "context sampling order test skipped without jq"; return; }
  local dir state fakebin out pid
  context_case watcher-context-batch
  context_meta "$state" s1.1.1 second w1:p2
  printf 's1.1.1 0\n' > "$state/native.context-rotation"
  printf 's1.1.1 0\n' > "$state/second.context-rotation"
  context_screen "$state" 'ctx 66%'
  context_screen "$state" 'ctx 70%' second-screen
  printf 'needs-decision: pending sibling signal\n' > "$state/second.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "no wake for the sibling decision"; }
  assert_grep "signal: $state/second.status" "$out" 'the sibling decision did not surface'
  [ "$(rotation_state "$state")" = sent ] || fail 'the first pane crossing was not handed off before the poll ended'
  [ "$(rotation_state "$state" second)" = deferred ] \
    || fail 'the second pane crossing was not read before the poll ended, or was handed off despite its open decision'
  [ "$(rotation_sends "$dir")" = 1 ] || fail 'the batch did not send exactly the one eligible handoff'
  assert_no_grep 'context rotation for' "$state/.wake-queue" 'a routine handoff queued a wake'
  clear_rotation_stubs
  pass "every due context reading is handed off or deferred before a status wake ends the poll"
}

test_watcher_context_discards_raced_generation() {
  command -v jq >/dev/null 2>&1 || { pass "context relaunch race test skipped without jq"; return; }
  local dir state fakebin out pid
  context_case watcher-context-race
  context_meta "$state" s2.1.1 native w1:p2
  mv "$state/native.meta" "$state/native-relaunch"
  context_meta "$state" s1.1.1
  context_screen "$state" 'ctx 66%'
  context_screen "$state" 'ctx 70%' second-screen
  printf 's1.1.1 0\n' > "$state/native.context-rotation"
  set_mtime "$(( $(date +%s) - 7200 ))" "$state/native.context-rotation"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=3600
  pid=$!
  wait_poll_cycle "$state" "$pid" 100 || { reap "$pid"; fail 'the raced reading woke the supervisor'; }
  reap "$pid"
  [ ! -e "$state/native-relaunch" ] || fail 'the pane read never raced a relaunch'
  [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || fail 'the old generation reading was published'
  [ "$(rotation_sends "$dir")" = 0 ] || fail 'the old generation reading was handed off'
  expect_context_handoff "$dir" "$state" "$fakebin" "$out" 70 'replacement reading'
  clear_rotation_stubs
  pass "a relaunch during capture discards the raced reading and samples the replacement"
}

test_watcher_context_discards_finished_worker() {
  command -v jq >/dev/null 2>&1 || { pass "context lifecycle test skipped without jq"; return; }
  local dir state fakebin out pid
  context_case watcher-context-finished-in-batch
  context_meta "$state" s1.1.1 second w1:p2
  printf 's1.1.1 0\n' > "$state/native.context-rotation"
  printf 's1.1.1 0\n' > "$state/second.context-rotation"
  context_screen "$state" 'ctx 66%'
  context_screen "$state" 'ctx 49%' second-screen
  printf 'done: work finished while the sibling was sampled\n' > "$state/finish-on-second-read"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_CHECK_INTERVAL=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail 'the completion did not wake the supervisor'; }
  assert_grep "signal: $state/native.status" "$out" 'a stale context reading preempted the completion signal'
  [ "$(rotation_sends "$dir")" = 0 ] && [ ! -e "$state/native.rotation-handoff" ] \
    || fail 'a finished worker was handed off for context rotation'
  clear_rotation_stubs
  pass 'a worker finishing during the batch surfaces its completion'
}

test_context_busy_probe_is_passive() {
  command -v jq >/dev/null 2>&1 || { pass "passive context test skipped without jq"; return; }
  local dir state fakebin out
  context_case context-passive-probe
  context_screen "$state" 'ctx 55%'
  printf 'idle\n' > "$state/native-agent"
  claude_turn_arm "$state" native
  claude_turn_start "$state" native
  out=$(PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-context-use.sh" --busy native)
  [ "$out" = '55%' ] || fail "native idle overrode a semantic busy record: $out"
  claude_turn_stop "$state" native
  printf 'working\n' > "$state/native-agent"
  out=$(PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-context-use.sh" --busy native)
  [ "$out" = unknown ] || fail "native working overrode a semantic idle record: $out"
  rm -f "$state/native.busy-state"
  touch "$state/stop-after-pane-get"
  out=$(PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-context-use.sh" --busy native)
  [ -f "$state/server-stopped" ] && [ ! -e "$state/server-start-attempt" ] \
    || fail 'the busy probe did not leave the stopped server alone'
  [ "$out" = unknown ] || fail "a stopped server appeared busy: $out"
  clear_rotation_stubs
  pass 'the context busy probe honors semantic records and never starts a stopped Herdr server'
}

# A status-only routine report never needs the supervisor by itself, even from
# a worker the watcher cannot prove busy.
test_routine_progress_is_absorbed() {
  command -v jq >/dev/null 2>&1 || { pass "routine progress test skipped without jq"; return; }
  local dir state fakebin out pid line
  context_case routine-progress
  for line in 'working [at=1]: branch created, inspecting the world format' \
    'resolved [at=2]: targeted build finished; fixing a wait and re-running'; do
    printf '%s\n' "$line" >> "$state/native.status"
    watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
    pid=$!
    if ! wait_poll_cycle "$state" "$pid" || ! wait_poll_cycle "$state" "$pid"; then
      reap "$pid"; fail "routine progress '$line' woke: $(cat "$out")"
    fi
    reap "$pid"
    [ ! -s "$out" ] && [ ! -s "$state/.wake-queue" ] || fail "routine progress '$line' queued a wake"
  done
  clear_rotation_stubs
  pass 'status-only working and resolved progress from a worker without busy proof is absorbed'
}

test_routine_progress_and_claude_stop_are_absorbed_together() {
  command -v jq >/dev/null 2>&1 || { pass "coalesced progress test skipped without jq"; return; }
  local dir state fakebin out pid line
  context_case routine-progress-stop
  printf 'idle\n' > "$state/native-agent"
  claude_turn_arm "$state" native
  for line in 'working: checking the rollout' 'resolved: the preflight passed'; do
    claude_turn_start "$state" native
    printf '%s\n' "$line" >> "$state/native.status"
    "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen \
      --source claude-hook --event stop --notify-turn-end || fail 'could not publish the current Stop'
    expect_context_silent "$state" "$fakebin" "$out" "$line with a current Stop"
    [ "$(cat "$state/.seen-native_turn-ended")" = "$(seen_sig "$state/native.turn-ended")" ] \
      || fail "the Stop coalesced with '$line' was not consumed"
  done
  claude_turn_start "$state" native
  "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen \
    --source claude-hook --event stop --notify-turn-end || fail 'could not publish a bare Stop'
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail 'a bare current Stop borrowed already-classified progress'; }
  assert_grep "signal: $state/native.turn-ended" "$out" 'the bare current Stop did not surface'
  clear_rotation_stubs
  context_case routine-progress-stale-stop
  printf 'idle\n' > "$state/native-agent"
  claude_turn_arm "$state" native
  claude_turn_start "$state" native
  "$ROOT/bin/fm-busy-event.sh" apply "$state" native idle --current-gen \
    --source claude-hook --event stop --notify-turn-end || fail 'could not publish a Stop before replacement'
  claude_turn_arm "$state" native
  printf 'working: reviewing local changes\n' >> "$state/native.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail 'routine progress incorrectly vouched for a stale Stop'; }
  assert_grep "$state/native.turn-ended" "$out" 'a stale Stop without rotation attribution did not surface'
  clear_rotation_stubs
  pass 'routine progress absorbs a coalesced current Claude Stop while bare and unattributed Stops surface'
}

# A status log only grows: a long-lived task's status log can pass a megabyte
# and thousands of keyed decisions. Deciding whether a newly appended
# keyed decision is still open must cost the new span, not the log's lifetime.
# Re-folding the whole log on every such signal made one poll take minutes on a
# main home, so its liveness beacon aged past the guard's grace. Every read this
# classification makes goes through the span-reader seam, so recording those
# reads pins the bound independently of machine speed.
test_keyed_decision_signal_reads_only_the_new_span() {
  local dir state fakebin out status_file reader reads sig prior appended i pid start length
  dir=$(make_case keyed-span-bound); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; reads="$dir/span-reads"; reader="$dir/recording-span-reader"
  status_file="$state/task.status"
  i=0
  while [ "$i" -lt 60 ]; do
    i=$((i + 1))
    printf 'needs-decision [key=q%s]: choose option %s\nresolved [key=q%s]: took the first option\n' "$i" "$i" "$i"
  done > "$status_file"
  sig=$(seen_sig "$status_file"); printf '%s' "$sig" > "$state/.seen-task_status"
  prior=$(size_of "$status_file")
  printf 'needs-decision [key=fresh]: pick the rollout window\nworking: preparing both windows\n' >> "$status_file"
  appended=$(( $(size_of "$status_file") - prior ))
  cat > "$reader" <<'SH'
#!/usr/bin/env bash
printf '%s\t%s\n' "$2" "$3" >> "$FM_TEST_SPAN_READS"
exec perl -e 'open my $f, "<", $ARGV[0] or exit 1; seek $f, $ARGV[1], 0 or exit 1; defined(read $f, my $b, $ARGV[2]) or exit 1; print $b or exit 1' "$1" "$2" "$3"
SH
  chmod +x "$reader"
  export FM_STATUS_SPAN_READER="$reader" FM_TEST_SPAN_READS="$reads"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 \
    || { reap "$pid"; fail "watcher did not surface a keyed decision appended to a long decision history"; }
  unset FM_STATUS_SPAN_READER FM_TEST_SPAN_READS
  grep -F "$(printf 'signal\ttask.status\tneeds-decision:')" "$state/.wake-queue" >/dev/null \
    || fail "the still-open keyed decision was not queued as a needs-decision: $(cat "$state/.wake-queue")"
  [ -s "$reads" ] || fail "the classification made no read through the span reader, so the bound was not exercised"
  while IFS=$(printf '\t') read -r start length; do
    [ "$start" -ge "$prior" ] && [ "$length" -le "$appended" ] \
      || fail "classifying a ${appended}-byte span read ${length} bytes from offset ${start} of a ${prior}-byte history"
  done < "$reads"
  pass "a keyed decision signal reads only the newly appended span, not the whole log"
}

# The captain-reported completion shape of the same masking, end to end.
test_release_completion_survives_a_later_routine_append() {
  local dir state fakebin out drain_out status_file sig pid
  dir=$(make_case release-masked); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  status_file="$state/task.status"
  printf 'working: publishing\n' > "$status_file"
  sig=$(seen_sig "$status_file"); printf '%s' "$sig" > "$state/.seen-task_status"
  printf 'done: release 1.4.0 published and installed\nworking: cleaning the build dir\n' >> "$status_file"
  export FM_FAKE_CREW_STATE='state: working · source: pane · harness busy'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 \
    || { reap "$pid"; fail "watcher absorbed a release/install completion hidden behind later cleanup chatter"; }
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the masked completion failed"
  grep "$(printf '\tsignal\t')" "$drain_out" | grep -F "$status_file" >/dev/null \
    || fail "the masked completion was not queued"
  unset FM_FAKE_CREW_STATE
  pass "a finished release reported before routine cleanup chatter is still surfaced"
}

# The other direction: the fix must not turn ordinary progress into wakes.
test_routine_appends_after_a_classified_event_stay_absorbed() {
  local dir state fakebin out status_file sig pid
  dir=$(make_case actionable-classified); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  status_file="$state/task.status"
  # The decision is BEHIND the classified position, so only the new routine line
  # is in the span. A supervisor that re-read the whole log would wake again here.
  printf 'working: setup\nneeds-decision: pick A or B\n' > "$status_file"
  sig=$(seen_sig "$status_file"); printf '%s' "$sig" > "$state/.seen-task_status"
  printf 'working: still tidying the branch\n' >> "$status_file"
  export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher re-surfaced a decision it had already classified: $(cat "$out")"
  fi
  [ ! -s "$state/.wake-queue" ] || fail "a routine append after a classified decision enqueued a wake"
  reap "$pid"
  unset FM_FAKE_CREW_STATE
  pass "a routine append after an already-classified event is absorbed (no re-wake)"
}

test_unreadable_status_reports_once_per_file_state() {
  local dir state fakebin out status_file target marker sig pid
  dir=$(make_case unreadable-status); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; status_file="$state/task.status"; target="$dir/missing-status-target"
  ln -s "$target" "$status_file"
  marker="$state/.seen-task_status"

  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a dangling status symlink was not reported"; }
  grep -Fx "signal: $status_file" "$out" >/dev/null \
    || fail "a dangling status symlink did not use the immediate signal path: $(cat "$out")"
  sig=$(status_observed_signature "$status_file")
  status_presentation_marker_reported_matches "$marker" "$sig" \
    || fail "the unreadable status report did not advance its wake signature"
  [ "$(status_presentation_marker_offset "$marker" "$status_file")" = 0 ] \
    || fail "the unreadable status report advanced its classification position"
  ack_stopped_cycle "$state" || fail "could not acknowledge the first unreadable-status wake"
  touch "$state/.last-check" "$state/.last-heartbeat"

  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_poll_cycle "$state" "$pid" \
    || { reap "$pid"; fail "an unchanged unreadable status reported again after restart: $(cat "$out")"; }
  reap "$pid"

  printf 'blocked: changed target state with a longer path\n' > "$dir/status-target-two-longer"
  ln -snf "$dir/status-target-two-longer" "$status_file"
  target="$dir/status-target-two-longer"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a changed unreadable status did not report again"; }
  [ "$(status_presentation_marker_offset "$marker" "$status_file")" = 0 ] \
    || fail "a changed unreadable status advanced its classification position"
  ack_stopped_cycle "$state" || fail "could not acknowledge the changed unreadable-status wake"

  rm -f "$status_file"
  cp "$target" "$status_file"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a readable replacement did not surface preserved content"; }
  [ "$(status_presentation_marker_offset "$marker" "$status_file")" = "$(size_of "$status_file")" ] \
    || fail "readable recovery did not classify content written before the failure"
  pass "unreadable status reports are bounded without advancing classification"
}

test_permission_recovery_surfaces_preserved_status() {
  local dir state fakebin out status_file marker before_ident after_ident pid
  dir=$(make_case permission-recovery); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; status_file="$state/task.status"; marker="$state/.seen-task_status"
  printf 'blocked: release approval required\nworking: preserving context\n' > "$status_file"
  before_ident=$(_fm_open_decisions_file_ident "$status_file")
  chmod 000 "$status_file"
  if [ -r "$status_file" ]; then
    chmod 600 "$status_file"
    pass "permission recovery skipped because permissions cannot deny reads"
    return
  fi

  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; chmod 600 "$status_file"; fail "an unreadable regular status was not reported"; }
  [ "$(status_presentation_marker_offset "$marker" "$status_file")" = 0 ] \
    || { chmod 600 "$status_file"; fail "an unreadable regular status advanced its classification position"; }
  ack_stopped_cycle "$state" || { chmod 600 "$status_file"; fail "could not acknowledge the unreadable regular-status wake"; }
  touch "$state/.last-check" "$state/.last-heartbeat"

  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_poll_cycle "$state" "$pid" \
    || { reap "$pid"; chmod 600 "$status_file"; fail "an unchanged unreadable regular status reported again"; }

  chmod 600 "$status_file"
  after_ident=$(_fm_open_decisions_file_ident "$status_file")
  [ "$after_ident" = "$before_ident" ] || { reap "$pid"; fail "the permission-only recovery changed file identity"; }
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "readability recovery did not surface preserved content"; }
  grep -Fx "signal: $status_file" "$out" >/dev/null \
    || fail "readability recovery did not use the actionable signal path: $(cat "$out")"
  [ "$(status_presentation_marker_offset "$marker" "$status_file")" = "$(size_of "$status_file")" ] \
    || fail "readability recovery did not classify from the unadvanced position"
  pass "permission recovery surfaces content from the unadvanced position"
}

test_worker_unpause_clears_pause_tracking() {
  local dir state fakebin out statusf window key pid
  dir=$(make_case worker-unpause-clears); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; statusf="$state/worker-resumed.status"; window="test:fm-worker-resumed"
  printf 'window=%s\nkind=ship\n' "$window" > "$state/worker-resumed.meta"
  printf 'working: upstream landed\n' > "$statusf"
  printf '%s' "$(seen_sig "$statusf")" > "$state/.seen-worker-resumed_status"
  key=${window//:/_}
  key=${key//\//_}
  key=${key//./_}
  : > "$state/.paused-$key"
  : > "$state/.paused-rechecked-$key"
  : > "$state/.paused-resurfaced-$key"
  : > "$state/.stale-$key"
  : > "$state/.stale-since-$key"
  : > "$state/.wedge-escalations-$key"
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  wait_poll_cycle "$state" "$pid" || fail "watcher exited while reconciling a resumed worker: $(cat "$out")"
  [ ! -e "$state/.paused-$key" ] || { reap "$pid"; fail "resumed worker retained the pause marker"; }
  [ ! -e "$state/.stale-$key" ] || { reap "$pid"; fail "resumed worker retained stale tracking"; }
  [ ! -e "$state/.wedge-escalations-$key" ] || { reap "$pid"; fail "resumed worker retained wedge tracking"; }
  reap "$pid"
  pass "a resumed worker clears pause and stale tracking before stale exemption"
}

# --- a stop request is honored mid-poll --------------------------------------
# Every stopper (the arm's signal path, the away-mode daemon, reap above) waits
# for the watcher to exit after one TERM, so TERM must end it through its EXIT
# cleanup at any point of a poll. A TERM trap body cannot promise that: bash
# defers it until the blocked command returns, and bash 5.2 can drop it outright
# when it is pending as a command substitution is parsed, which left CI watchers
# polling after reap until the job timed out. An unhandled steering message
# reaches the retained Herdr pane-read path. Only that read blocks on a FIFO;
# status and agent probes must finish normally. The stopped read process,
# released lock, and acknowledgeable stop record prove its cleanup still ran.
test_term_stops_a_watcher_blocked_inside_a_poll() {
  local dir state fakebin out fifo sig pid holder capture_pid i rc
  dir=$(make_case term-blocked-poll); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; fifo="$dir/pane.fifo"
  mkfifo "$fifo"
  fm_test_fake_herdr "$fakebin"
  fm_test_herdr_task "$dir" "$fakebin" blocked kind=ship
  fm_test_fake_herdr_pane_set "$fakebin" wblocked:p1 agent claude
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1" && fm_task_inbox_write "$2" blocked "please continue"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" >/dev/null \
    || fail "could not enqueue the steering message for the blocked read"
  cat > "$fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
if [ "$1 $2" = 'pane read' ]; then
  printf '%s\n' "$$" > "$FM_TEST_CAPTURE_PID"
  exec cat "$FM_TEST_BLOCK_FIFO" >/dev/null
fi
SH
  chmod +x "$fakebin/.herdr-hook"
  printf 'working: implementing\n' > "$state/blocked.status"
  sig=$(seen_sig "$state/blocked.status"); printf '%s' "$sig" > "$state/.seen-blocked_status"
  # Opening the write end waits for the capture to open the read end, and the
  # holder then keeps it open without writing, so that capture blocks mid-poll.
  ( exec 3> "$fifo"; : > "$dir/capture-blocked"; exec sleep 30 ) &
  holder=$!
  fm_test_track_process "$holder"
  PATH="$fakebin:$PATH" FM_TEST_BLOCK_FIFO="$fifo" FM_TEST_CAPTURE_PID="$dir/capture.pid" \
    FM_TASK_INBOX_GRACE_SECS=0 FM_BACKEND_HERDR_EVENTS_FORCE=0 \
    FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  pid=$!
  i=0
  while [ ! -e "$dir/capture-blocked" ] && [ "$i" -lt 300 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if [ ! -e "$dir/capture-blocked" ] || ! is_live_non_zombie "$pid"; then
    kill "$holder" 2>/dev/null || true; reap "$pid"
    fail "the watcher never blocked inside its pane read: $(cat "$out")"
  fi
  kill "$pid" 2>/dev/null || true
  wait_for_exit "$pid" 100
  rc=$?
  capture_pid=$(cat "$dir/capture.pid")
  if is_live_non_zombie "$capture_pid"; then
    kill "$holder" 2>/dev/null || true
    fail "watcher cleanup left its blocked pane-read child alive"
  fi
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  [ "$rc" -ne 124 ] || fail "TERM did not stop a watcher blocked inside a poll"
  [ ! -e "$state/.watch.lock" ] || fail "a watcher stopped mid-poll kept its singleton lock, so its cleanup did not run"
  ack_stopped_cycle "$state" || fail "could not acknowledge the stop of a watcher blocked inside a poll"
  pass "TERM stops a watcher blocked inside a poll and still runs its cleanup"
}

# --- held downtime-marker lock must not wedge a TERM'd watcher -------------
# fm-watch-triage-r1 flake (serial-1 CI): the EXIT cleanup publishes the
# downtime marker under .watcher-down.lock through an unbounded acquire, so a
# single TERM could strand the watcher inside its own trap for as long as a
# live foreign holder kept that lock - the observed watcher only died when a
# second TERM short-circuited the trap. The bounded cleanup acquire preserves
# the single-TERM stop; on timeout the publish is skipped and the singleton
# stays behind as ordinary dead-pid evidence for the next arm to clear.

# Start a watcher, hold its .watcher-down.lock from a live foreign subshell,
# and send exactly one TERM. Without <release-ticks> the lock stays held until
# the watcher exits. With it, the watcher runs as a handling successor, whose
# poll loop never takes the marker lock, and the holder arms FIFOs as its pid
# record before the TERM. Only the TERM'd watcher's cleanup reads them, and a
# second read comes only from a retry after a completed failed acquire, so that
# read marks real contention in $dir/marker-lock-contended; the holder then
# frees the lock <release-ticks> tenths of a second later. The caller's environment
# reaches the watcher; its wait_for_exit code lands in HELD_MARKER_LOCK_RC.
term_watcher_with_held_marker_lock() {  # <dir> [release-ticks]
  local dir=$1 release_ticks=${2:-} successor=0 state fakebin out sig pid holder i
  state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  printf 'kind=ship\n' > "$state/heldlock.meta"
  printf 'working: implementing\n' > "$state/heldlock.status"
  sig=$(seen_sig "$state/heldlock.status"); printf '%s' "$sig" > "$state/.seen-heldlock_status"
  [ -z "$release_ticks" ] || successor=1
  FM_WATCH_HANDLING_SUCCESSOR=$successor \
    PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "the marker-lock watcher never completed a poll: $(cat "$out")"
  fi
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1" || exit 1
    lock=$2 held=$3 release=$4 contended=$5 release_ticks=$6
    fm_lock_acquire_wait_max "$lock" 5 || exit 1
    if [ -n "$release_ticks" ]; then
      record="$(fm_lock_link_owner "$lock")/pid"
      mkfifo "$record.fifo" "$record.retry" && mv -f "$record.fifo" "$record" || exit 1
      (
        exec 3> "$record"
        mv -f "$record.retry" "$record"
        printf "%s\n" "$$" >&3
        exec 3>&-
        exec 3> "$record"
        printf "%s\n" "$$" > "$record.next" && mv -f "$record.next" "$record"
        printf "%s\n" "$$" >&3
        exec 3>&-
        : > "$contended"
      ) &
      writer=$!
      : > "$held"
      i=0
      while [ ! -e "$contended" ] && [ ! -e "$release" ] && [ "$i" -lt 600 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      if [ -e "$contended" ]; then
        wait "$writer"
      else
        while kill -0 "$writer" 2>/dev/null; do
          cat "$record" > /dev/null
        done
        wait "$writer"
        rm -f "$contended"
      fi
      i=0
      while [ "$i" -lt "$release_ticks" ]; do
        sleep 0.1
        i=$((i + 1))
      done
    else
      : > "$held"
      i=0
      while [ ! -e "$release" ] && [ "$i" -lt 600 ]; do
        sleep 0.1
        i=$((i + 1))
      done
    fi
    fm_lock_release "$lock"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.watcher-down.lock" "$dir/marker-lock-held" \
    "$dir/release-marker-lock" "$dir/marker-lock-contended" \
    "$release_ticks" &
  holder=$!
  i=0
  while [ ! -e "$dir/marker-lock-held" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if [ ! -e "$dir/marker-lock-held" ]; then
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    reap "$pid"; fail "the fixture could not take the downtime-marker lock"
  fi
  kill "$pid" 2>/dev/null || true
  wait_for_exit "$pid" 100
  HELD_MARKER_LOCK_RC=$?
  : > "$dir/release-marker-lock"
  wait "$holder" 2>/dev/null || true
  HELD_MARKER_LOCK_PID=$pid
}

test_term_stops_a_watcher_whose_cleanup_marker_lock_is_held() {
  local dir state
  dir=$(make_case term-held-marker-lock); state="$dir/state"
  # A live foreign holder keeps .watcher-down.lock across the TERM, so the
  # watcher's EXIT cleanup can only finish by out-waiting its bounded acquire
  # rather than spinning on the marker lock forever.
  term_watcher_with_held_marker_lock "$dir"
  [ "$HELD_MARKER_LOCK_RC" -ne 124 ] \
    || fail "TERM did not stop a watcher whose downtime-marker lock was held"
  [ "$(cat "$state/.watch.lock/pid" 2>/dev/null || true)" = "$HELD_MARKER_LOCK_PID" ] \
    || fail "a watcher whose marker publish timed out lost its stale singleton evidence"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1" && fm_recovery_transition "$2" clear-stale-lock "$3" downtime
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.watcher-down" "$state/.watch.lock" \
    || fail "the retained singleton did not clear once the marker lock freed"
  [ ! -e "$state/.watch.lock" ] \
    || fail "the stale singleton survived its clear-stale-lock"
  ack_stopped_cycle "$state" \
    || fail "could not acknowledge the stop after the marker lock freed"
  pass "TERM stops a watcher whose downtime-marker lock is held, retaining stale evidence"
}

# The cleanup bound is decimal seconds: a zero spelled with leading zeros falls
# back to the 2s default instead of giving up at its first contended attempt,
# so it retries after that failed attempt, and a leading-zero value such as 08
# is an 8s bound rather than an invalid octal literal or the 2s default, so it
# still outwaits a marker lock freed 3s after the cleanup's contended retry.
test_cleanup_marker_lock_bound_is_decimal_with_zero_default() {
  local bound ticks dir state
  for bound in 00:0 08:30; do
    ticks=${bound#*:}; bound=${bound%%:*}
    dir=$(make_case "term-marker-lock-bound-$bound"); state="$dir/state"
    FM_WATCHER_CLEANUP_LOCK_BOUND=$bound term_watcher_with_held_marker_lock "$dir" "$ticks"
    [ "$HELD_MARKER_LOCK_RC" -ne 124 ] \
      || fail "TERM did not stop a watcher with cleanup lock bound $bound"
    [ -e "$dir/marker-lock-contended" ] \
      || fail "cleanup lock bound $bound never contended on the held marker lock"
    [ ! -e "$state/.watch.lock" ] \
      || fail "cleanup lock bound $bound gave up before the marker lock freed"
    ack_stopped_cycle "$state" \
      || fail "could not acknowledge the stop under cleanup lock bound $bound"
  done
  pass "the cleanup marker-lock bound is decimal and zero falls back to the default"
}

test_herdr_native_watch_and_notifications() {
  command -v jq >/dev/null 2>&1 || { pass "Herdr watcher test skipped without jq"; return; }
  local dir state fakebin out pid
  dir=$(make_case herdr-native-watch)
  state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/out"
  fm_write_meta "$state/native.meta" "window=test:w1:p1" "backend=herdr" "kind=ship"
  fm_write_meta "$state/fallback.meta" "window=test:fm-fallback" "backend=tmux" "kind=ship"
  fm_write_meta "$state/archived.meta" "window=test:w1:p3" "backend=herdr" "kind=legacy"
  cat > "$fakebin/herdr" <<'SH'
#!/usr/bin/env bash
set -u
args=("$@")
n=${#args[@]}
[ "$n" -ge 2 ] && [ "${args[$((n-2))]}" = --session ] && [ "${args[$((n-1))]}" = test ] || exit 1
case "$1 $2" in
  'pane get')
    case "$(cat "$FM_STATE_OVERRIDE/native-presence")" in
      missing) printf '{"error":{"code":"pane_not_found"}}\n' ;;
      unknown) exit 1 ;;
      *) printf '{"result":{"pane":{"pane_id":"%s"}}}\n' "$3" ;;
    esac
    ;;
  'pane process-info')
    case "$(cat "$FM_STATE_OVERRIDE/native-process")" in
      unknown) exit 1 ;;
      shell) processes='[]' ;;
      *) processes='[{"pid":12345,"name":"claude","argv0":"claude"}]' ;;
    esac
    printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":%s,"foreground_processes":%s}}}\n' "$4" "$(cat "$FM_STATE_OVERRIDE/native-shell-pid")" "$processes"
    ;;
  'status --json') printf '{"server":{"running":true}}\n' ;;
  'agent get')
    printf 'agent get\n' >> "$FM_STATE_OVERRIDE/herdr-calls"
    printf '{"result":{"agent":{"agent_status":"%s"}}}\n' "$(cat "$FM_STATE_OVERRIDE/native-agent")"
    ;;
  'notification show')
    [ -s "$FM_STATE_OVERRIDE/.wake-queue" ] || exit 1
    printf '%s|%s\n' "$3" "$5" >> "$FM_STATE_OVERRIDE/notices"
    ;;
  'pane read')
    printf 'pane read\n' >> "$FM_STATE_OVERRIDE/herdr-calls"
    exit 1
    ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/herdr"
  printf 'present\n' > "$state/native-presence"
  printf 'agent\n' > "$state/native-process"
  printf '%s\n' "$$" > "$state/native-shell-pid"
  printf 'unknown\n' > "$state/native-agent"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_BUSY_TURN_MAX_SECS=1
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "unknown Herdr activity incorrectly woke the watcher"
  fi
  grep -q '^agent get$' "$state/herdr-calls" || fail "watcher never sampled the Herdr agent"
  ! grep -q '^pane read$' "$state/herdr-calls" || fail "Herdr watcher inferred liveness from scrollback"
  [ ! -s "$out" ] && [ ! -e "$state/notices" ] || fail "unknown activity produced a wake or notice"
  printf 'blocked\n' > "$state/native-agent"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "native blocked level did not wake without the event stream"; }
  wait "$pid" || fail "native blocked watcher failed"
  grep -q 'herdr: agent blocked' "$out" || fail "watcher did not report a native blocked agent"
  [ "$(cat "$state/notices")" = 'Firstmate: decision needed|native' ] || fail "native blocked notice missing"
  ack_stopped_cycle "$state" || fail "could not acknowledge native blocked wake"

  printf 'done: PR https://github.com/example/test/pull/1 checks green\nworking: routine update\n' > "$state/native.status"
  printf 'needs-decision: choose a release\n' > "$state/fallback.status"
  printf 'needs-decision: archived release decision\n' > "$state/archived.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "reported delivery did not wake"; }
  wait "$pid" || fail "delivery watcher failed"
  grep -q '^signal:' "$out" || fail "delivery did not surface as a status signal"
  [ "$(cat "$state/notices")" = "$(printf '%s\n' 'Firstmate: decision needed|native' 'Firstmate: review ready|native')" ] \
    || fail "delivery notice was lost, duplicated, or sent for an ineligible event"
  ack_stopped_cycle "$state" || fail "could not acknowledge delivery wake"
  rm "$state/fallback.meta" "$state/fallback.status"

  printf 'blocked [key=login]: login needed\nneeds-decision [key=release]: choose release\n' >> "$state/native.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "reported login need did not wake"; }
  wait "$pid" || fail "blocker watcher failed"
  [ "$(wc -l < "$state/notices" | tr -d ' ')" = 3 ] \
    && [ "$(tail -n 1 "$state/notices")" = 'Firstmate: decision needed|native' ] \
    || fail "a blocker and decision batch must send one decision notice"
  ack_stopped_cycle "$state" || fail "could not acknowledge decision wake"

  printf 'blocked: waiting for dependency\nfailed: build failed\n' >> "$state/native.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "ordinary failure did not wake"; }
  wait "$pid" || fail "failure watcher failed"
  [ "$(wc -l < "$state/notices" | tr -d ' ')" = 3 ] || fail "ordinary blockers or failures sent a notice"
  ack_stopped_cycle "$state" || fail "could not acknowledge failure wake"

  fm_write_meta "$state/other.meta" "window=test:w1:p2" "backend=herdr" "kind=ship"
  printf 'done: PR https://github.com/example/test/pull/2\n' >> "$state/native.status"
  printf 'done: PR https://github.com/example/test/pull/3\nneeds-decision: approve release\n' > "$state/other.status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "mixed task batch did not wake"; }
  wait "$pid" || fail "mixed task watcher failed"
  [ "$(wc -l < "$state/notices" | tr -d ' ')" = 4 ] \
    && [ "$(tail -n 1 "$state/notices")" = 'Firstmate: decision needed|other' ] \
    || fail "a multi-task batch must send one notice with decision priority"
  ack_stopped_cycle "$state" || fail "could not acknowledge mixed task wake"
  rm "$state/other.meta"

  printf 'done: PR https://github.com/example/test/pull/4\nneeds-decision: approve deployment\n' > "$state/native.status"
  seen_sig "$state/native.status" > "$state/.seen-native_status"
  printf 'needs-decision: archived deployment decision\n' >> "$state/archived.status"
  seen_sig "$state/archived.status" > "$state/.seen-archived_status"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0 FM_HEARTBEAT=1
  pid=$!
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "heartbeat missed eligible notices"; }
  wait "$pid" || fail "heartbeat watcher failed"
  grep -qx heartbeat "$out" || fail "heartbeat fixture produced another wake: $(cat "$out")"
  [ "$(wc -l < "$state/notices" | tr -d ' ')" = 5 ] \
    && [ "$(tail -n 1 "$state/notices")" = 'Firstmate: decision needed|native' ] \
    || fail "heartbeat batch must send one decision notice"
  ack_stopped_cycle "$state" || fail "could not acknowledge heartbeat wake"

  printf 'working\n' > "$state/native-agent"
  printf 'unknown\n' > "$state/native-process"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "an unknown process read was treated as dead"; }
  printf 'incarnation-one\n' > "$state/native.busy-gen"
  printf 'shell\n' > "$state/native-process"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a killed working agent was never reported"; }
  wait "$pid" || fail "recovery watcher failed"
  grep -q 'herdr: agent dead' "$out" || fail "a stale working registration hid agent death: $(cat "$out")"
  ack_stopped_cycle "$state" || fail "could not acknowledge dead agent wake"

  printf 'unknown\n' > "$state/native-presence"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "an unknown read produced a wake: $(cat "$out")"; }
  printf 'missing\n' > "$state/native-presence"
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "one incarnation repeated its recovery wake: $(cat "$out")"; }

  printf 'incarnation-two\n' > "$state/native.busy-gen"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a replacement incarnation's death was swallowed"; }
  wait "$pid" || fail "replacement recovery watcher failed"
  grep -q 'herdr: agent missing' "$out" || fail "missing endpoint recovery was lost"
  [ "$(wc -l < "$state/notices" | tr -d ' ')" = 5 ] || fail "recovery sent an unapproved notice"
  ack_stopped_cycle "$state" || fail "could not acknowledge replacement recovery"

  printf 'present\n' > "$state/native-presence"
  printf 'agent\n' > "$state/native-process"
  watch_bg "$state" "$fakebin" "$out" env FM_BACKEND_HERDR_EVENTS_FORCE=0
  pid=$!
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "a live working agent produced a recovery wake"; }
  printf 'paused: waiting for external dependency\n' > "$state/native.status"
  seen_sig "$state/native.status" > "$state/.seen-native_status"
  printf 'missing\n' > "$state/native-presence"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "a declared pause hid confirmed endpoint absence"; }
  wait "$pid" || fail "paused recovery watcher failed"
  grep -q 'herdr: agent missing' "$out" || fail "paused endpoint recovery was lost"
  pass "Herdr detects confirmed agent absence once per incarnation and coalesces eligible notifications"
}

# --- triage debug log stays size capped -------------------------------------

test_triage_log_size_cap_accepts_spaced_wc_counts() {
  local dir state fakebin out status_file pid lines i
  dir=$(make_case triage-log-spaced-wc); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  i=1
  while [ "$i" -le 3000 ]; do
    printf 'old line %04d\n' "$i" >> "$state/.watch-triage.log"
    i=$((i + 1))
  done
  cat > "$fakebin/wc" <<'SH'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = "-c" ]; then
  printf '   999999\n'
  exit 0
fi
exit 127
SH
  chmod +x "$fakebin/wc"
  status_file="$state/task.status"
  printf 'working: compiling step 2\n' > "$status_file"
  # Provably working so the no-verb signal is absorbed (which is what writes the
  # triage log line under test).
  export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 FM_WATCH_TRIAGE_LOG_MAX_BYTES=1 "$WATCH" > "$out" &
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a benign signal while testing log capping: $(cat "$out")"
  fi
  i=0
  while [ "$i" -lt 30 ]; do
    lines=$(awk 'END { print NR + 0 }' "$state/.watch-triage.log")
    [ "$lines" -le 2000 ] && break
    sleep 0.1
    i=$((i + 1))
  done
  [ "$lines" -le 2000 ] || { reap "$pid"; fail "triage log was not capped when wc emitted a spaced byte count (lines=$lines)"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "benign signal enqueued a wake while testing log capping"; }
  reap "$pid"
  pass "triage log capping handles wc byte counts with leading spaces"
}

# --- process-event delivery -------------------------------------------------
# A durably captured process-event result publishes an ordinary `check` wake on
# the durable queue. The watcher must deliver that queued wake proactively -
# print an actionable reason and exit into the same rewake path every other
# actionable wake uses - rather than leaving it to be found by a manual drain.

# Run the runner against a case home. FM_ROOT_OVERRIDE (exported by the shared
# wake harness to keep the drain's tangle check inert) would otherwise point the
# runner at a root with no installed adapters, and the claim root must stay
# inside the case so nothing here can observe a real home's source ownership.
pe_case() {  # <dir> <command>...
  local dir=$1
  dir=$(cd "$dir" && pwd -P) || return 1
  shift
  (unset FM_ROOT_OVERRIDE
   FM_PROCEVENT_CLAIM_ROOT="$dir/claims" FM_HOME="$dir" "$ROOT/bin/fm-procevent.sh" "$@")
}

# Capture one real process-event result into <dir>'s home, then retire the
# source so the fixture holds exactly the reported end state: one durably
# captured, unhandled, queued result and no remaining poll work.
seed_captured_procevent_result() {  # <dir>
  local dir=$1 i=0
  pe_case "$dir" register when delivery-src -- \
    /bin/sh -c 'printf "session:\n  file: /a.html\n  status: waiting\n"' >/dev/null || return 1
  pe_case "$dir" reconcile >/dev/null || return 1
  while [ "$i" -lt 100 ]; do
    [ -s "$dir/state/.wake-queue" ] && break
    sleep 0.1
    i=$((i + 1))
  done
  # The runner publishes that wake BEFORE it releases its claim and exits, so a
  # retire that lands in that gap reads the exiting runner's ownership as
  # uncertain and refuses with "cannot confirm runner identity" - the pipeline
  # saw exactly that under load. Wait, bounded, for the release the publish
  # promises, so retire meets a source nothing owns instead of racing the
  # runner's last milliseconds. The bound keeps a runner that never releases a
  # real failure at retire rather than a hang here.
  i=0
  while [ "$i" -lt 100 ]; do
    [ -e "$dir/claims/delivery-src.claim" ] || break
    sleep 0.1
    i=$((i + 1))
  done
  pe_case "$dir" retire delivery-src >/dev/null || return 1
  [ -s "$dir/state/.wake-queue" ]
}

# The watcher, scoped by FM_HOME rather than FM_STATE_OVERRIDE, so the
# per-cycle reconcile it launches resolves the same home's state.
procevent_watch_bg() {  # <dir> <out>
  local dir=$1 out=$2
  dir=$(cd "$dir" && pwd -P) || return 1
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir" FM_PROCEVENT_CLAIM_ROOT="$dir/claims" \
    FM_CREW_STATE_BIN="$dir/fakebin/fm-crew-state.sh" \
    FM_POLL=0.2 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
}

test_procevent_captured_result_surfaces_proactively() {
  local dir state out drain_out pid beacon_age
  dir=$(make_case procevent-delivery); state="$dir/state"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  seed_captured_procevent_result "$dir" || fail "the fixture captured no process-event result"
  grep -F "procevent when delivery-src 1" "$state/.wake-queue" >/dev/null \
    || fail "the captured result was never published to the durable queue"

  procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" 100 \
    || fail "a healthy watcher never surfaced a durably captured process-event result: $(cat "$out")"
  grep -F "check:" "$out" >/dev/null \
    || fail "the process-event wake was not reported as an actionable check: $(cat "$out")"
  grep -F "procevent:delivery-src:1" "$out" >/dev/null \
    || fail "the actionable reason did not name the queued result: $(cat "$out")"
  beacon_age=$(FM_STATE_OVERRIDE="$state" bash -c \
    '. "$1/bin/fm-wake-lib.sh"; fm_path_age "$2"' _ "$ROOT" "$state/.last-watcher-beat")
  [ "$beacon_age" -lt 60 ] || fail "the surfacing watcher was not a healthy one (beacon age ${beacon_age}s)"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the process-event wake failed"
  grep "$(printf '\tcheck\t')" "$drain_out" | grep -F "procevent when delivery-src 1" >/dev/null \
    || fail "the process-event result was not queued for the drain that follows the wake"
  pass "a captured process-event result wakes a healthy watcher proactively, with no manual drain"
}

test_procevent_unacknowledged_result_redrains_until_handled() {
  local dir state out replay_out replay_err pid before after sequence generation
  dir=$(make_case procevent-redrain); state="$dir/state"
  out="$dir/watch.out"; replay_out="$dir/replay.out"; replay_err="$dir/replay.err"
  seed_captured_procevent_result "$dir" || fail "the fixture captured no process-event result"

  procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "the first proactive wake never happened: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "drain after the first process-event wake failed"

  # An interrupted handler leaves the captured result durable. The successor
  # must re-surface it through recovery, then its drain must print the same row.
  : > "$out"
  procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" 100 \
    || fail "an unacknowledged process-event result was not re-surfaced on re-arm: $(cat "$out")"
  grep -F 'check: rearm-resurface' "$out" >/dev/null \
    || fail "the successor did not report recovery for the unacknowledged result: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$replay_out" 2> "$replay_err" \
    || fail "the successor could not re-drain the unacknowledged process-event result"
  grep "$(printf '\tcheck\t')" "$replay_out" | grep -F 'procevent when delivery-src 1' >/dev/null \
    || fail "the successor drain did not re-print the durable process-event row"
  grep -F 'PROCEVENT_HANDLED_REQUIRED: after fully handling this result, and before the acknowledgement below, run bin/fm-procevent.sh handled delivery-src 1' "$replay_err" >/dev/null \
    || fail "the drain did not print the exact handled command: $(cat "$replay_err")"

  pe_case "$dir" handled delivery-src 1 >/dev/null || fail "could not acknowledge the captured result"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$replay_err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$replay_err")
  [ -n "$sequence" ] && [ -n "$generation" ] \
    || fail "the replay drain omitted its post-handling acknowledgement boundary"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "completed process-event handling could not acknowledge the replay"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledged process-event replay remained durable"

  before=$(awk 'END { print NR + 0 }' "$state/.wake-queue" 2>/dev/null || echo 0)
  : > "$out"
  procevent_watch_bg "$dir" "$out"
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    fail "a handled process-event result woke the watcher: $(cat "$out")"
  fi
  reap "$pid"
  after=$(awk 'END { print NR + 0 }' "$state/.wake-queue" 2>/dev/null || echo 0)
  [ "$after" = "$before" ] || fail "a handled result was announced again ($before -> $after queued records)"
  pass "an unacknowledged process-event result re-drains until handling is acknowledged"
}

test_procevent_marker_keys_are_injective() {
  local dir state out pid marker_count
  dir=$(make_case procevent-marker-identity); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:a.b:1" "check: procevent fixture a.b 1"
  append_wake "$state" check "procevent:a_b:1" "check: procevent fixture a_b 1"
  procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "colliding-looking process-event keys were not surfaced"
  grep -F "procevent:a.b:1" "$out" >/dev/null || fail "the dotted queue key was suppressed"
  grep -F "procevent:a_b:1" "$out" >/dev/null || fail "the underscored queue key was suppressed"
  marker_count=$(find "$state" -maxdepth 1 -name '.seen-procevent-*' -type f | awk 'END { print NR + 0 }')
  [ "$marker_count" = 2 ] || fail "distinct queue keys produced $marker_count seen markers"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "marker identity fixture drain failed"
  pass "complete process-event queue keys map to distinct seen markers"
}

# The reason line is the headline firstmate reads before the payload. Every
# procevent:* key used to surface as "process-event result captured", which
# presents a source that is collecting NOTHING as a healthy capture - the exact
# shape of the incident these wakes exist to expose. These assertions read the
# reason the watcher actually printed, so a typo in either classifying glob
# fails here instead of silently falling back to the healthy-looking headline.
surface_once() {  # <dir> <out> [limit-ticks]: run one watcher to its wake, return its status
  local dir=$1 out=$2 limit=${3:-100} pid
  procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" "$limit"
}

test_procevent_headlines_classify_queue_keys() {
  local dir state out
  dir=$(make_case procevent-headline-captured); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:cap-src:1" "check: procevent when cap-src 1"
  surface_once "$dir" "$out" || fail "a captured-result key was not surfaced: $(cat "$out")"
  grep -F "check: process-event result captured: procevent:cap-src:1" "$out" >/dev/null \
    || fail "a captured result did not surface under its own headline: $(cat "$out")"
  ! grep -F "source stranded" "$out" >/dev/null \
    || fail "a captured result was headlined as a strand: $(cat "$out")"
  ! grep -F "failed to start" "$out" >/dev/null \
    || fail "a captured result was headlined as a failed start: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "captured headline fixture drain failed"

  dir=$(make_case procevent-headline-stranded); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:str-src:stranded:tok-1" "check: process-event source str-src is registered but nothing can arm it"
  surface_once "$dir" "$out" || fail "a stranded key was not surfaced: $(cat "$out")"
  grep -F "check: process-event source stranded: procevent:str-src:stranded:tok-1" "$out" >/dev/null \
    || fail "a stranded source did not surface under its own headline: $(cat "$out")"
  ! grep -F "result captured" "$out" >/dev/null \
    || fail "a stranded source was headlined as a captured result: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2> "$dir/drain.err" || fail "stranded headline fixture drain failed"
  ! grep -F PROCEVENT_HANDLED_REQUIRED "$dir/drain.err" >/dev/null \
    || fail "a stranded source with no captured result was given a handled command"

  dir=$(make_case procevent-headline-joined); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:cap2-src:1" "check: procevent when cap2-src 1"
  append_wake "$state" check "procevent:str2-src:stranded:tok-2" "check: process-event source str2-src is registered but nothing can arm it"
  surface_once "$dir" "$out" || fail "a mixed cycle was not surfaced: $(cat "$out")"
  grep -F "check: process-event result captured: procevent:cap2-src:1; process-event source stranded: procevent:str2-src:stranded:tok-2" "$out" >/dev/null \
    || fail "a cycle with a capture and a strand did not carry both headlines joined: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "joined headline fixture drain failed"
  pass "process-event queue keys surface under their own headlines"
}

# Delivery, not queue rows, is what proves a launch-failure episode reaches
# firstmate. The watcher remembers every procevent key it has surfaced for
# good, so reconcile keys each episode with a fresh suffix beyond the
# registration identity: this test would fail if a second episode reused the
# first one's key, because the watcher would keep polling and never wake.
test_procevent_launch_failed_episodes_are_each_delivered() {
  local dir state out status
  dir=$(make_case procevent-launch-failed-episodes); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:lf-src:launch-failed:1-2-100-7" \
    "check: process-event source lf-src is registered but its launch did not prove it took the claim"
  surface_once "$dir" "$out" || fail "a launch-failed key was not surfaced: $(cat "$out")"
  grep -F "check: process-event source failed to start: procevent:lf-src:launch-failed:1-2-100-7" "$out" >/dev/null \
    || fail "a failed launch did not surface under its own headline: $(cat "$out")"
  ! grep -F "result captured" "$out" >/dev/null \
    || fail "a failed launch was headlined as a captured result: $(cat "$out")"
  ack_stopped_cycle "$state" >/dev/null || fail "launch-failed fixture could not be handled and acknowledged"

  # The same key again is what a registration-identity-only key would produce
  # for the next episode: already surfaced, so the process-event surface never
  # delivers it under its headline again. A fresh watcher still recovers the
  # unacknowledged queue row through the generic `check: rearm-resurface`
  # path (the contract test_procevent_unacknowledged_result_redrains_until_handled
  # proves), so what this asserts is the headline, not silence.
  append_wake "$state" check "procevent:lf-src:launch-failed:1-2-100-7" \
    "check: process-event source lf-src is registered but its launch did not prove it took the claim"
  : > "$out"
  status=0
  surface_once "$dir" "$out" 30 || status=$?
  case "$status" in
    124) ;;
    0)
      # The one wake this tolerates is the recovery path named above, by its
      # exact reason line. A wake for any other reason would mean either that
      # the ordinary surface delivered the repeated key after all, or that
      # something unrelated fired inside the window - and both are failures of
      # exactly what this test guards, so neither may pass as "recovery".
      grep -F 'check: rearm-resurface' "$out" >/dev/null \
        || fail "an already-surfaced launch-failed key woke the watcher, and the reason was not the one tolerated recovery path (expected the exact line 'check: rearm-resurface'; if that path was reworded, update this expectation, do not restore the strict silence check): $(cat "$out")"
      ;;
    *) fail "the watcher failed on an already-surfaced launch-failed key (status $status): $(cat "$out")" ;;
  esac
  ! grep -F "failed to start: procevent:lf-src:launch-failed:1-2-100-7" "$out" >/dev/null \
    || fail "an already-surfaced launch-failed key was delivered again under its headline: $(cat "$out")"
  ack_stopped_cycle "$state" >/dev/null || fail "repeated-key fixture could not be handled and acknowledged"

  # A later episode of the same registration carries the same identity under a
  # fresh suffix, and that one must be delivered.
  append_wake "$state" check "procevent:lf-src:launch-failed:1-2-160-9" \
    "check: process-event source lf-src is registered but its launch did not prove it took the claim"
  : > "$out"
  surface_once "$dir" "$out" || fail "a second launch-failure episode was not surfaced: $(cat "$out")"
  grep -F "check: process-event source failed to start: procevent:lf-src:launch-failed:1-2-160-9" "$out" >/dev/null \
    || fail "a second launch-failure episode did not surface under its own headline: $(cat "$out")"
  ack_stopped_cycle "$state" >/dev/null || fail "second episode fixture could not be handled and acknowledged"
  pass "every launch-failure episode is delivered under the failed-to-start headline"
}

install_marker_mv_fault() {  # <dir>
  local dir=$1
  REAL_MV=$(command -v mv)
  export REAL_MV
  cat > "$dir/fakebin/mv" <<'SH'
#!/usr/bin/env bash
dest=${!#}
case "$dest" in
  */.seen-procevent-*)
    case "${FM_MARKER_MV_MODE:-}" in
      pause)
        printf '1\n' > "$FM_MARKER_MV_READY"
        while [ ! -e "$FM_MARKER_MV_RELEASE" ]; do sleep 0.02; done
        ;;
      kill-before) kill -KILL "$PPID"; exit 1 ;;
      kill-after) "$REAL_MV" "$@" || exit; kill -KILL "$PPID"; exit 1 ;;
      fail) exit 1 ;;
    esac
    ;;
esac
exec "$REAL_MV" "$@"
SH
  chmod +x "$dir/fakebin/mv"
}

test_procevent_surface_serializes_with_drain() {
  local dir state out drain_out ready release pid drain_pid
  dir=$(make_case procevent-drain-race); state="$dir/state"; out="$dir/watch.out"
  drain_out="$dir/drain.out"; ready="$dir/marker-ready"; release="$dir/marker-release"
  append_wake "$state" check "procevent:drain-race:1" "check: procevent fixture drain-race 1"
  install_marker_mv_fault "$dir"
  FM_MARKER_MV_MODE=pause FM_MARKER_MV_READY="$ready" FM_MARKER_MV_RELEASE="$release" \
    procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_numeric_file "$ready" 100 || fail "the watcher never reached its marker commit boundary"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" &
  drain_pid=$!
  wait_live "$drain_pid" 10 || fail "a concurrent drain split the surfacing transition"
  [ -s "$state/.wake-queue" ] || fail "the concurrent drain consumed the record before marker commit"
  touch "$release"
  wait "$pid" || fail "the paused watcher did not finish surfacing"
  wait "$drain_pid" || fail "the concurrent drain failed after surfacing committed"
  grep -F "procevent:drain-race:1" "$drain_out" >/dev/null \
    || fail "the serialized drain lost the process-event record"
  pass "queue revalidation, proactive output, and marker commit serialize with drain"
}

test_procevent_surface_crash_boundaries() {
  local dir state out fifo pid reader marker exit_status replay_err sequence generation
  dir=$(make_case procevent-output-fail); state="$dir/state"; out="$dir/watch.out"; fifo="$dir/output.fifo"
  append_wake "$state" check "procevent:output-fail:1" "check: procevent fixture output-fail 1"
  mkfifo "$fifo"
  sh -c ': < "$1"' _ "$fifo" & reader=$!
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir" FM_PROCEVENT_CLAIM_ROOT="$dir/claims" \
    FM_CREW_STATE_BIN="$dir/fakebin/fm-crew-state.sh" FM_POLL=0.2 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$fifo" &
  pid=$!
  wait "$reader" || true
  wait_for_exit "$pid" 100
  exit_status=$?
  [ "$exit_status" -ne 124 ] || fail "the watcher survived a failed actionable output write"
  marker=$(find "$state" -maxdepth 1 -name '.seen-procevent-*' -type f | head -1)
  [ -z "$marker" ] || fail "failed output committed a suppression marker"
  [ -s "$state/.wake-queue" ] || fail "failed output consumed the durable queue record"
  procevent_watch_bg "$dir" "$out"; pid=$!
  wait_for_exit "$pid" 100 || fail "the record was not replayable after output failure"
  grep -F "procevent:output-fail:1" "$out" >/dev/null || fail "output failure lost proactive replay"

  dir=$(make_case procevent-before-marker); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:before-marker:1" "check: procevent fixture before-marker 1"
  install_marker_mv_fault "$dir"
  FM_MARKER_MV_MODE=kill-before procevent_watch_bg "$dir" "$out"; pid=$!
  wait_for_exit "$pid" 100
  exit_status=$?
  [ "$exit_status" -ne 124 ] || fail "the watcher survived the injected pre-marker crash"
  grep -F "procevent:before-marker:1" "$out" >/dev/null || fail "the pre-marker crash happened before output"
  marker=$(find "$state" -maxdepth 1 -name '.seen-procevent-*' -type f | head -1)
  [ -z "$marker" ] || fail "a pre-marker crash committed suppression"
  procevent_watch_bg "$dir" "$out.replay"; pid=$!
  wait_for_exit "$pid" 100 || fail "a pre-marker crash was not replayable"

  dir=$(make_case procevent-after-marker); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:after-marker:1" "check: procevent fixture after-marker 1"
  install_marker_mv_fault "$dir"
  FM_MARKER_MV_MODE=kill-after procevent_watch_bg "$dir" "$out"; pid=$!
  wait_for_exit "$pid" 100
  exit_status=$?
  [ "$exit_status" -ne 124 ] || fail "the watcher survived the injected post-marker crash"
  grep -F "procevent:after-marker:1" "$out" >/dev/null || fail "the post-marker crash lost actionable output"
  marker=$(find "$state" -maxdepth 1 -name '.seen-procevent-*' -type f | head -1)
  [ -n "$marker" ] || fail "the post-marker crash did not reach marker commit"
  : > "$out.replay"
  procevent_watch_bg "$dir" "$out.replay"; pid=$!
  wait_for_exit "$pid" 100 \
    || fail "an unacknowledged delivered record was not re-surfaced on re-arm: $(cat "$out.replay")"
  grep -F 'check: rearm-resurface' "$out.replay" >/dev/null \
    || fail "the successor did not recover the delivered-but-unacknowledged record: $(cat "$out.replay")"
  replay_err="$out.replay.err"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out.replay.drain" 2> "$replay_err" \
    || fail "post-marker successor drain failed"
  grep "$(printf '\tcheck\t')" "$out.replay.drain" | grep -F 'procevent fixture after-marker 1' >/dev/null \
    || fail "post-marker successor did not re-drain the durable record"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$replay_err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$replay_err")
  [ -n "$sequence" ] && [ -n "$generation" ] \
    || fail "post-marker replay omitted its post-handling acknowledgement boundary"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "post-marker replay acknowledgement failed"
  [ ! -s "$state/.wake-queue" ] || fail "post-marker acknowledgement left the durable record queued"
  pass "surfacing failures replay until post-handling acknowledgement"
}

test_procevent_marker_failure_exits_and_replays() {
  local dir state out pid marker output_count
  dir=$(make_case procevent-marker-failure); state="$dir/state"; out="$dir/watch.out"
  append_wake "$state" check "procevent:marker-failure:1" "check: procevent fixture marker-failure 1"
  install_marker_mv_fault "$dir"
  FM_MARKER_MV_MODE=fail procevent_watch_bg "$dir" "$out"
  pid=$!
  wait_for_exit "$pid" 100 || fail "marker failure did not end the actionable watcher cycle successfully"
  output_count=$(grep -Fc "procevent:marker-failure:1" "$out" || true)
  [ "$output_count" = 1 ] || fail "marker failure printed the actionable reason $output_count times"
  marker=$(find "$state" -maxdepth 1 -name '.seen-procevent-*' -type f | head -1)
  [ -z "$marker" ] || fail "marker failure committed suppression"
  [ ! -e "$state/.wake-queue.lock" ] && [ ! -L "$state/.wake-queue.lock" ] \
    || fail "marker failure left the queue lock held"
  procevent_watch_bg "$dir" "$out.replay"
  pid=$!
  wait_for_exit "$pid" 100 || fail "marker failure did not leave the durable record replayable"
  grep -F "procevent:marker-failure:1" "$out.replay" >/dev/null \
    || fail "marker failure lost the later proactive replay"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "marker-failure fixture drain failed"
  pass "marker failure exits through the shared wake owner, releases its lock, and replays later"
}

# --- heartbeat: no-change absorbed, backstop surfaces a missed status --------

test_heartbeat_no_change_absorbed() {
  local dir state fakebin out pid i sig
  dir=$(make_case heartbeat-absorb); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  printf 'working: routine heartbeat history\n' > "$state/routine.status"
  sig=$(seen_sig "$state/routine.status"); printf '%s' "$sig" > "$state/.seen-routine_status"
  # A quiet fleet with a fast heartbeat cadence.
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 "$WATCH" > "$out" &
  pid=$!
  if ! wait_poll_cycle "$state" "$pid"; then
    reap "$pid"; fail "watcher exited for a no-change heartbeat (should absorb): $(cat "$out")"
  fi
  # The heartbeat fires on the first poll whose .last-heartbeat has aged past
  # FM_HEARTBEAT, which need not be the first completed cycle, so wait for the
  # absorbed heartbeat itself rather than assuming one cycle produced it.
  i=0
  while [ "$i" -lt 200 ]; do
    [ "$(cat "$state/.heartbeat-streak" 2>/dev/null || echo 0)" -ge 1 ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  [ ! -s "$out" ] || fail "no-change heartbeat printed a wake reason: $(cat "$out")"
  [ ! -s "$state/.wake-queue" ] || fail "no-change heartbeat enqueued a durable wake record"
  [ "$(cat "$state/.heartbeat-streak" 2>/dev/null || echo 0)" -ge 1 ] || fail "heartbeat backoff streak did not advance while absorbing"
  [ "$(status_presentation_marker_offset "$state/.hb-surfaced-routine" "$state/routine.status")" = \
    "$(size_of "$state/routine.status")" ] \
    || fail "routine heartbeat classification did not commit its captured endpoint"
  reap "$pid"
  pass "a heartbeat with no captain-relevant change is absorbed and backs off the cadence"
}

test_unsupported_record_stays_quiet() {
  local path dir state out pid
  for path in status turn-ended heartbeat; do
    dir=$(make_case "unsupported-$path"); state="$dir/state"; out="$dir/watch.out"
    fm_write_meta "$state/archived.meta" kind=legacy
    printf 'needs-decision [key=old]: approve release\n' > "$state/archived.status"
    touch -t 202001010000 "$state/.last-heartbeat"
    if [ "$path" != status ]; then
      seen_sig "$state/archived.status" > "$state/.seen-archived_status"
    fi
    if [ "$path" = turn-ended ]; then
      touch "$state/archived.turn-ended"
    fi
    watch_bg "$state" "$dir/fakebin" "$out" env FM_WATCH_EXIT_WHEN_IDLE=1 FM_HEARTBEAT=1
    pid=$!
    wait_for_exit "$pid" 100 || fail "watcher did not exit cleanly on unsupported $path"
    grep -qx 'watcher: idle - no work needs supervision' "$out" \
      || fail "unsupported $path woke the watcher: $(cat "$out")"
    [ ! -s "$state/.wake-queue" ] || fail "unsupported $path queued a wake"
    FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/drain.out" 2>/dev/null \
      || fail "could not fold the historical decision"
    grep -qF '[key=old]' "$dir/drain.out" || fail "the historical decision became invisible"
  done
  pass "unsupported status and turn-end signals stay quiet, and historical decisions remain visible"
}

test_heartbeat_backstop_surfaces_a_masked_status() {
  local dir state fakebin out sig pid
  dir=$(make_case heartbeat-masked); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"
  # Same miss as below, but the captain-relevant event is followed by a routine
  # append, so its last line reads benign. The backstop must still catch it.
  printf 'working: setup\nneeds-decision: pick A or B\nworking: tidying the branch\n' \
    > "$state/miss.status"
  sig=$(seen_sig "$state/miss.status"); printf '%s' "$sig" > "$state/.seen-miss_status"
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 "$WATCH" > "$out" &
  pid=$!
  wait_for_exit "$pid" 100 \
    || fail "heartbeat backstop missed a decision hidden behind a later working: line"
  grep -Fx "heartbeat" "$out" >/dev/null || fail "backstop did not exit with a heartbeat wake"
  [ "$(status_presentation_marker_offset "$state/.hb-surfaced-miss" "$state/miss.status")" = \
    "$(size_of "$state/miss.status")" ] \
    || fail "backstop did not record the masked status as surfaced through its end"
  pass "the heartbeat backstop surfaces a captain event hidden behind a later routine append"
}

test_heartbeat_backstop_surfaces_unsurfaced_status() {
  local dir state fakebin out drain_out sig pid
  dir=$(make_case heartbeat-backstop); state="$dir/state"; fakebin="$dir/fakebin"
  out="$dir/watch.out"; drain_out="$dir/drain.out"
  # A captain-relevant status whose .seen-* signature ALREADY matches (so the
  # per-poll signal scan stays quiet) but which was never surfaced (no
  # .hb-surfaced-* marker). This stands in for a per-wake-path miss; the heartbeat
  # fleet-scan backstop must catch it and wake firstmate.
  printf 'done: PR https://example.test/pr/5\n' > "$state/miss.status"
  sig=$(seen_sig "$state/miss.status"); printf '%s' "$sig" > "$state/.seen-miss_status"
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 "$WATCH" > "$out" &
  pid=$!
  wait_for_exit "$pid" 100 || fail "heartbeat backstop did not surface an unsurfaced captain-relevant status"
  grep -Fx "heartbeat" "$out" >/dev/null || fail "backstop did not exit with a heartbeat wake"
  [ "$(status_presentation_marker_offset "$state/.hb-surfaced-miss" "$state/miss.status")" = \
    "$(size_of "$state/miss.status")" ] \
    || fail "backstop did not record the status as surfaced through its end (would re-fire next heartbeat)"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2>/dev/null || fail "drain after the backstop heartbeat failed"
  grep "$(printf '\theartbeat\t')" "$drain_out" >/dev/null || fail "backstop heartbeat was not queued"
  pass "heartbeat backstop fail-safe surfaces a captain-relevant status the per-wake path missed"
}

# --- beacon stays fresh while absorbing -------------------------------------

test_beacon_stays_fresh_while_absorbing() {
  local dir state fakebin out status_file pid m1 m2 now
  dir=$(make_case beacon-fresh); state="$dir/state"; fakebin="$dir/fakebin"; out="$dir/watch.out"
  status_file="$state/task.status"
  printf 'working: a\n' > "$status_file"
  # Provably working so the working: notes are absorbed (the path that must keep the
  # beacon fresh).
  export FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)'
  watch_bg "$state" "$fakebin" "$out"
  pid=$!
  # Wait on the beacon itself rather than a fixed liveness budget: the watcher's
  # bounded startup can outlast a short wait, and reading an absent beacon would
  # report a missing beacon that simply had not been written yet.
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "watcher exited while absorbing the first benign signal"; }
  m1=$(file_mtime "$state/.last-watcher-beat")
  # A second benign signal keeps it absorbing; the beacon must keep advancing.
  printf 'working: b\n' >> "$status_file"
  wait_poll_cycle "$state" "$pid" || { reap "$pid"; fail "watcher exited while absorbing a second benign signal"; }
  m2=$(file_mtime "$state/.last-watcher-beat")
  now=$(date +%s)
  if [ -z "$m1" ] || [ -z "$m2" ]; then
    reap "$pid"
    fail "watcher beacon missing while absorbing"
  fi
  [ "$m2" -ge "$m1" ] || { reap "$pid"; fail "beacon mtime regressed while absorbing"; }
  [ "$(( now - m2 ))" -lt 10 ] || { reap "$pid"; fail "beacon went stale while absorbing (age $(( now - m2 ))s)"; }
  [ ! -s "$state/.wake-queue" ] || { reap "$pid"; fail "absorbing benign signals enqueued a wake"; }
  reap "$pid"
  pass "the liveness beacon stays fresh while the watcher absorbs benign wakes (fm-guard never false-alarms)"
}

test_herdr_native_watch_and_notifications
test_status_span_actionable_classifier
test_status_span_survives_a_later_routine_append
test_status_span_respects_decision_closure
test_status_span_closure_from_an_offset
test_malformed_seen_signature_reads_the_whole_log
test_classifier_primitives
test_unrecognized_status_prefix_is_visible
test_crew_is_provably_working_classifier
test_status_is_paused_classifier
test_crew_absorb_class_classifier
test_signal_crew_absorbable_classifier
test_provably_working_signal_absorbed
test_turn_ended_provably_working_absorbed
test_paused_signal_and_turn_end_absorbed
test_paused_signal_with_captain_relevant_event_surfaced
test_paused_signal_with_unproven_sibling_surfaced
test_herdr_unreadable_pause_signals_surface
test_herdr_paused_wait_still_resurfaces_on_cadence
test_herdr_stopped_finished_endpoint_absorbed
test_background_wait_turn_end_absorbed
test_background_wait_footer_absorbed
test_later_turn_with_old_background_work_surfaces
test_later_turn_immediate_background_wait addition
test_later_turn_immediate_background_wait replacement
test_background_wait_rechecks_on_cadence_and_death
test_background_wait_resumed_clears_marker
test_turn_end_trailing_done_absorbed
test_done_and_turn_start_in_same_second_are_ordered
test_codex_turn_end_after_done_surfaces
test_pi_family_inner_turn_end_after_done_surfaces
test_turn_end_trailing_done_exceptions_surface
test_turn_end_after_explicit_typed_followup_surfaces
test_turn_ended_not_working_surfaced
test_free_text_progress_surfaces
test_self_announced_close_does_not_rewake_but_next_note_does
test_self_announced_close_after_open_decisions_fold_does_not_rewake
test_folded_worker_decision_without_home_append_still_wakes
test_separate_self_announced_answers_after_fold_wake_once
test_self_announced_close_after_fold_still_surfaces_folded_worker_failure
test_actionable_signal_surfaced
test_needs_decision_signal_payload_marked_for_branch_exclusion
test_needs_decision_reconciliation_required_still_marked
test_captain_held_signal_payload_marked_for_branch_exclusion
test_pending_reply_escalation_signal_payload_marked_for_branch_exclusion
test_ordinary_blocked_signal_payload_remains_branch_eligible
test_routine_signal_payload_not_marked_needs_decision
test_actionable_signal_survives_a_later_routine_append
test_context_rotation_reports_are_handled_silently
test_context_rotation_in_stock_lab_home || exit $?
test_watcher_rotation_ready_after_span_capture
test_watcher_rotation_ready_beats_timeout_and_absorbs_old_stop
test_watcher_rotation_absorbs_late_old_stop_after_restart
test_non_claude_turn_end_coalescing_and_rotation
test_agy_background_step_defers_idle_inbox_escalation
test_watcher_context_threshold
test_watcher_context_rotation_off_by_default
test_watcher_context_hung_read_is_bounded
test_watcher_context_self_report
test_watcher_context_samples_before_wake
test_watcher_context_discards_raced_generation
test_watcher_context_discards_finished_worker
test_context_busy_probe_is_passive
test_routine_progress_is_absorbed
test_routine_progress_and_claude_stop_are_absorbed_together
clear_rotation_stubs
test_keyed_decision_signal_reads_only_the_new_span
test_release_completion_survives_a_later_routine_append
test_routine_appends_after_a_classified_event_stay_absorbed
test_unreadable_status_reports_once_per_file_state
test_permission_recovery_surfaces_preserved_status
test_term_stops_a_watcher_blocked_inside_a_poll
test_term_stops_a_watcher_whose_cleanup_marker_lock_is_held
test_cleanup_marker_lock_bound_is_decimal_with_zero_default
test_worker_unpause_clears_pause_tracking
test_triage_log_size_cap_accepts_spaced_wc_counts
test_procevent_captured_result_surfaces_proactively
test_procevent_unacknowledged_result_redrains_until_handled
test_procevent_marker_keys_are_injective
test_procevent_headlines_classify_queue_keys
test_procevent_launch_failed_episodes_are_each_delivered
test_procevent_surface_serializes_with_drain
test_procevent_surface_crash_boundaries
test_procevent_marker_failure_exits_and_replays
test_heartbeat_no_change_absorbed
test_unsupported_record_stays_quiet
test_heartbeat_backstop_surfaces_unsurfaced_status
test_heartbeat_backstop_surfaces_a_masked_status
test_beacon_stays_fresh_while_absorbing
