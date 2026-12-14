#!/usr/bin/env bash
# tests/fm-wake-queue.test.sh - wake-queue losslessness (the queue safety matrix):
# concurrent append/drain, bounded structural enrichment and presentation-lock
# waits, interruption safety, signal catch-up while no watcher runs, stale/check enqueue-before-suppressor
# ordering, atomic double-drain, duplicate collapse, and liveness assertion.
# Nothing is lost and nothing is double-consumed. General watcher/lock liveness
# lives in fm-watcher-lock.test.sh.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

WATCH="$ROOT/bin/fm-watch.sh"
DRAIN="$ROOT/bin/fm-wake-drain.sh"
GUARD="$ROOT/bin/fm-guard.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-tests)


test_concurrent_append_and_drain() {
  local dir state out1 out2 pids i pid count unique malformed sequence generation
  dir=$(make_case concurrent)
  state="$dir/state"
  out1="$dir/drain-one.out"
  out2="$dir/drain-two.out"
  pids=
  i=1
  while [ "$i" -le 40 ]; do
    append_wake "$state" signal "status-$i" "signal: $state/status-$i.status" &
    pids="$pids $!"
    i=$((i + 1))
  done
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out1" &
  pids="$pids $!"
  for pid in $pids; do
    wait "$pid" || fail "concurrent append/drain subprocess failed"
  done
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out2" 2> "$dir/drain-two.err" || fail "final drain failed"
  count=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$out2")
  [ "$count" -eq 40 ] || fail "expected final replay of 40 durable records, got $count"
  malformed=$(awk -F '\t' 'NF && NF != 5 { bad++ } END { print bad + 0 }' "$out2")
  [ "$malformed" -eq 0 ] || fail "drained records had malformed fields"
  unique=$(awk -F '\t' 'NF == 5 { keys[$4] = 1 } END { for (k in keys) count++; print count + 0 }' "$out2")
  [ "$unique" -eq 40 ] || fail "expected 40 unique keys, got $unique"
  [ -s "$state/.wake-queue" ] || fail "concurrent drain consumed records before handling acknowledgement"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/drain-two.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/drain-two.err")
  [ -n "$sequence" ] && [ -n "$generation" ] || fail "final replay omitted its acknowledgement boundary"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "concurrent records could not be acknowledged"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledged concurrent records remained queued"
  pass "concurrent append plus drain preserves durable records through acknowledgement"
}

test_signal_catchup_without_running_watcher() {
  local dir state fakebin out drain_out drain_err status_file sequence generation
  dir=$(make_case signal)
  state="$dir/state"
  fakebin="$dir/fakebin"
  out="$dir/watch.out"
  drain_out="$dir/drain.out"
  drain_err="$dir/drain.err"
  status_file="$state/task.status"
  # The durable-queue catch-up contract applies to ACTIONABLE wakes (the always-on
  # watcher can absorb no-verb working: notes when the crew is provably working).
  # Use a captain-relevant verb so the wake is surfaced and the catch-up path is
  # tested.
  printf 'blocked: first\n' > "$status_file"
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  wait_for_exit "$!" 40 || fail "watcher did not exit for first signal"
  grep -F "signal: $status_file" "$out" >/dev/null || fail "watcher did not print first signal"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" 2> "$drain_err" || fail "drain after first signal failed"
  grep "$(printf '\tsignal\t')" "$drain_out" | grep -F "$status_file" >/dev/null || fail "first signal was not queued"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$drain_err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$drain_err")
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "first signal handling acknowledgement failed"

  printf 'done: second\n' >> "$status_file"
  : > "$out"
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  wait_for_exit "$!" 40 || fail "watcher did not exit for second signal"
  grep -F "signal: $status_file" "$out" >/dev/null || fail "signal written with no watcher was not caught"
  pass "signal written while no watcher runs is caught on next run"
}

test_stale_enqueue_before_suppressor() {
  local dir state fakebin out drain_out capture_file window key pane_hash
  dir=$(make_case stale)
  state="$dir/state"
  fakebin="$dir/fakebin"
  out="$dir/watch.out"
  drain_out="$dir/drain.out"
  capture_file="$dir/pane.txt"
  window="test:fm-stale"
  printf 'idle prompt' > "$capture_file"
  printf 'window=%s\nkind=ship\n' "$window" > "$state/stale.meta"
  # A stale pane sitting on a captain-relevant status is actionable when the crew
  # is not provably working, so give the window one and prime the .seen-* marker
  # to its current signature so the per-poll signal scan does not pre-empt the
  # stale wake with a signal wake.
  printf 'done: ready in branch fm/stale\n' > "$state/stale.status"
  prime_status_seen "$state" "$state/stale.status"
  key=$(printf '%s' "$window" | tr ':/.' '___')
  pane_hash=$(hash_text "idle prompt")
  printf '%s' "$pane_hash" > "$state/.hash-$key"
  printf '1\n' > "$state/.count-$key"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_WINDOW="$window" FM_FAKE_TMUX_CAPTURE="$capture_file" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  wait_for_exit "$!" 40 || fail "watcher did not exit for stale pane"
  grep -Fx "stale: $window" "$out" >/dev/null || fail "watcher did not print stale wake"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" || fail "drain after stale wake failed"
  grep "$(printf '\tstale\t')" "$drain_out" | grep -F "$window" >/dev/null || fail "stale wake was not queued"
  [ "$(cat "$state/.stale-$key" 2>/dev/null || true)" = "$pane_hash" ] || fail "stale suppressor was not written"
  pass "stale wake is queued before suppressor state is advanced"
}

# Absorb-only-when-provably-working adds a new actionable wake: a non-terminal stale
# whose crew is NOT provably working is surfaced immediately. That new path must keep
# the queue-safety invariant - enqueue the stale wake BEFORE advancing the .stale-*
# suppressor - so a watcher killed between the two never swallows the surfaced finish.
test_not_working_stale_enqueue_before_suppressor() {
  local dir state fakebin out drain_out capture_file window key pane_hash
  dir=$(make_case stale-stopped)
  state="$dir/state"
  fakebin="$dir/fakebin"
  out="$dir/watch.out"
  drain_out="$dir/drain.out"
  capture_file="$dir/pane.txt"
  window="test:fm-stopped"
  printf 'idle prompt, finished' > "$capture_file"
  printf 'window=%s\nkind=ship\n' "$window" > "$state/stopped.meta"
  # Non-terminal status (no captain-relevant verb); prime .seen-* so the per-poll
  # signal scan does not pre-empt the stale path.
  printf 'working: implementing\n' > "$state/stopped.status"
  prime_status_seen "$state" "$state/stopped.status"
  key=$(printf '%s' "$window" | tr ':/.' '___')
  pane_hash=$(hash_text "idle prompt, finished")
  printf '%s' "$pane_hash" > "$state/.hash-$key"
  printf '1\n' > "$state/.count-$key"
  # NOT provably working: no running pipeline, idle pane. (make_case installed the
  # fake fm-crew-state.sh the watcher reads via FM_CREW_STATE_BIN.)
  export FM_FAKE_CREW_STATE='state: unknown · source: none · no current-state source available'
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_WINDOW="$window" FM_FAKE_TMUX_CAPTURE="$capture_file" \
    FM_STATE_OVERRIDE="$state" FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" \
    FM_STALE_ESCALATE_SECS=999 FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  wait_for_exit "$!" 40 || fail "watcher did not surface a not-provably-working stale"
  grep -Fx "stale: $window" "$out" >/dev/null || fail "watcher did not print the immediate stale wake"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" || fail "drain after the immediate stale wake failed"
  grep "$(printf '\tstale\t')" "$drain_out" | grep -F "$window" >/dev/null || fail "immediate stale wake was not queued"
  [ "$(cat "$state/.stale-$key" 2>/dev/null || true)" = "$pane_hash" ] || fail "stale suppressor was not advanced after the enqueue"
  unset FM_FAKE_CREW_STATE
  pass "a not-provably-working stale wake is queued before its suppressor is advanced"
}

test_check_output_is_queued() {
  local dir state fakebin out drain_out check_file
  dir=$(make_case check)
  state="$dir/state"
  fakebin="$dir/fakebin"
  out="$dir/watch.out"
  drain_out="$dir/drain.out"
  check_file="$state/task.check.sh"
  cat > "$check_file" <<'SH'
#!/usr/bin/env bash
printf 'merged: https://example.test/pr/1\n'
SH
  chmod 0700 "$check_file"
  FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-check-register.sh" task >/dev/null \
    || fail "could not register queue custom check"
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=0 FM_HEARTBEAT=999999 "$WATCH" > "$out" &
  wait_for_exit "$!" 40 || fail "watcher did not exit for check output"
  grep -F "check: $check_file: merged: https://example.test/pr/1" "$out" >/dev/null || fail "watcher did not print check wake"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$drain_out" || fail "drain after check wake failed"
  grep "$(printf '\tcheck\t')" "$drain_out" | grep -F "$check_file" | grep -F 'merged: https://example.test/pr/1' >/dev/null || fail "check wake was not queued"
  [ -e "$state/.last-check" ] || fail "check cadence marker was not written after queue append"
  pass "registered custom check output is queued before cadence suppression"
}

test_atomic_double_drain() {
  local dir state out1 out2 count1 count2 sequence generation leftover
  dir=$(make_case double-drain)
  state="$dir/state"
  out1="$dir/drain-one.out"
  out2="$dir/drain-two.out"
  append_wake "$state" heartbeat heartbeat heartbeat || fail "heartbeat append failed"
  append_wake "$state" signal task "signal: $state/task.status" || fail "signal append failed"
  append_wake "$state" stale 's:fm-task' 'stale: s:fm-task' || fail "stale append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out1" 2> "$dir/drain-one.err" &
  pid1=$!
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out2" 2> "$dir/drain-two.err" &
  pid2=$!
  wait "$pid1" || fail "first drain failed"
  wait "$pid2" || fail "second drain failed"
  count1=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$out1")
  count2=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$out2")
  [ "$count1" -eq 3 ] && [ "$count2" -eq 3 ] \
    || fail "unacknowledged concurrent drains did not replay all three records"
  cmp -s "$out1" "$out2" || fail "concurrent pre-ack replays were not deterministic"
  [ -s "$state/.wake-queue" ] || fail "concurrent drains consumed records before acknowledgement"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/drain-two.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/drain-two.err")
  [ -n "$sequence" ] && [ -n "$generation" ] || fail "concurrent replay omitted its acknowledgement boundary"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "concurrent replay acknowledgement failed"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledgement did not consume replayed records"
  leftover=$(FM_STATE_OVERRIDE="$state" "$DRAIN" | awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }')
  [ "$leftover" -eq 0 ] || fail "acknowledged records replayed again"
  pass "concurrent drains replay until one post-handling acknowledgement consumes records"
}

test_drain_dedupes_obvious_duplicates() {
  local dir state out count
  dir=$(make_case dedupe)
  state="$dir/state"
  out="$dir/drain.out"
  append_wake "$state" heartbeat heartbeat heartbeat || fail "first heartbeat append failed"
  append_wake "$state" signal task.status "signal: $state/task.status" || fail "first signal append failed"
  append_wake "$state" heartbeat heartbeat heartbeat || fail "second heartbeat append failed"
  append_wake "$state" signal task.status "signal: $state/task.status $state/task.turn-ended" || fail "second signal append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "dedupe drain failed"
  count=$(awk 'NF { count++ } END { print count + 0 }' "$out")
  [ "$count" -eq 2 ] || fail "expected 2 deduped records, got $count"
  grep "$(printf '\theartbeat\theartbeat\theartbeat')" "$out" >/dev/null || fail "heartbeat was not preserved"
  grep "$(printf '\tsignal\ttask.status\t')" "$out" | grep -F "$state/task.turn-ended" >/dev/null || fail "latest signal payload was not preserved"
  pass "drain collapses obvious duplicate heartbeat and signal records"
}

# Retired supervisor records are inert. Queue age, declared waits, pane state,
# old progress receipts, and malformed marker paths confer no cross-home
# supervision or delivery authority.
test_retired_foreign_queues_are_preserved_without_supervision() {
  local scenario dir state sub fakebin before after out marker
  for scenario in old advancing paused busy idle unknown symlink-progress symlink-stall acknowledged empty; do
    dir=$(make_case "retired-foreign-$scenario")
    state="$dir/state"; sub="$dir/retired-home"; fakebin="$dir/fakebin"
    mkdir -p "$sub/state" "$sub/data"
    printf 'mate\n' > "$sub/.fm-secondmate-home"
    printf 'private charter\n' > "$sub/data/charter.md"
    printf 'window=firstmate:fm-mate\nkind=secondmate\nharness=claude\nbackend=tmux\nhome=%s\n' "$sub" > "$state/mate.meta"
    printf '100\t7\tcheck\tretained\tcheck: retained row\n' > "$sub/state/.wake-queue"
    printf '100\t100-7\n' > "$state/.secondmate-wake-progress-mate"
    printf '100-7\n' > "$state/.secondmate-wake-stall-mate"
    case "$scenario" in
      advancing) printf '100\t8\tcheck\tnew\tcheck: next row\n' >> "$sub/state/.wake-queue" ;;
      paused) printf 'paused: await release\n' > "$state/mate.status" ;;
      busy) printf 'working: ongoing task\n' > "$state/mate.status" ;;
      acknowledged) printf '7\n' > "$sub/state/.wake-acked" ;;
      empty) : > "$sub/state/.wake-queue" ;;
      symlink-*)
        marker=${scenario#symlink-}
        printf 'private marker target\n' > "$dir/target"
        rm "$state/.secondmate-wake-$marker-mate"
        ln -s "$dir/target" "$state/.secondmate-wake-$marker-mate"
        ;;
    esac
    [ ! -f "$state/mate.status" ] || prime_status_seen "$state" "$state/mate.status"
    before=$(find "$sub" -type f -exec shasum -a 256 {} + | sort)
    # Any endpoint control is forbidden; ordinary read probes remain available.
    cp "$fakebin/tmux" "$fakebin/tmux-read"
    cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *send-keys*|*kill-window*|*new-window*) printf '%s\n' "$*" >> "${FM_RETIRED_CONTROL_LOG:?}"; exit 99 ;;
esac
exec "$(dirname "$0")/tmux-read" "$@"
SH
    chmod +x "$fakebin/tmux"
    : > "$dir/watch.out"
    PATH="$fakebin:$PATH" FM_HOME="$dir" FM_STATE_OVERRIDE="$state" FM_ROOT_OVERRIDE="$ROOT" \
      FM_RETIRED_CONTROL_LOG="$dir/control.log" FM_FAKE_TMUX_WINDOW='firstmate:fm-mate' \
      FM_SECONDMATE_WAKE_STALL_SECS=1 FM_SECONDMATE_LIVENESS_SECS=0 \
      FM_POLL=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 \
      "$WATCH" > "$dir/watch.out" 2>&1 &
    local watch_pid=$! i=0
    while [ "$i" -lt 100 ] && [ ! -f "$state/.last-watcher-beat" ] && kill -0 "$watch_pid" 2>/dev/null; do
      sleep 0.05
      i=$((i + 1))
    done
    kill "$watch_pid" 2>/dev/null || true
    wait "$watch_pid" 2>/dev/null || true
    out=$(cat "$dir/watch.out")
    [ -f "$state/.last-watcher-beat" ] || fail "retired $scenario fixture never completed a watcher poll: $out"
    after=$(find "$sub" -type f -exec shasum -a 256 {} + | sort)
    assert_equals "$before" "$after" "retired $scenario watcher changed foreign records"
    [ ! -s "$dir/control.log" ] || fail "retired $scenario watcher controlled an endpoint"
    assert_no_grep 'secondmate-wake-loop' "$state/.wake-queue" "retired $scenario watcher created a supervisor alert"
    case "$scenario" in
      symlink-*) assert_equals 'private marker target' "$(cat "$dir/target")" "retired watcher changed a symlink target" ;;
      *) assert_equals $'100\t100-7' "$(cat "$state/.secondmate-wake-progress-mate")" "retired watcher advanced a historical progress receipt" ;;
    esac
  done
  pass "retired foreign queues preserve private bytes and confer no endpoint-control authority across ten states"
}

test_drain_asserts_watcher_liveness() {
  local dir state err identity
  dir=$(make_case drain-liveness)
  state="$dir/state"
  err="$dir/drain.err"
  printf 'window=test:fm-x\nkind=ship\n' > "$state/x.meta"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2> "$err" || fail "drain failed while asserting liveness"
  grep -F 'WATCHER DOWN' "$err" >/dev/null || fail "drain did not surface the watcher-down banner with work in flight and no live watcher"
  : > "$err"
  identity=$(FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_pid_identity "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$$") \
    || fail "could not identify the live watcher fixture"
  mkdir "$state/.watch.lock"
  printf '%s\n' "$$" > "$state/.watch.lock/pid"
  printf '%s\n' "$dir" > "$state/.watch.lock/fm-home"
  printf '%s\n' "$WATCH" > "$state/.watch.lock/watcher-path"
  printf '%s\n' "$identity" > "$state/.watch.lock/pid-identity"
  touch "$state/.last-watcher-beat"
  FM_HOME="$dir" FM_STATE_OVERRIDE="$state" FM_GUARD_GRACE=300 "$DRAIN" >/dev/null 2> "$err" \
    || fail "drain failed with a live watcher and fresh beacon"
  if grep -F 'WATCHER DOWN' "$err" >/dev/null; then
    fail "drain false-alarmed with a live watcher and fresh beacon"
  fi
  pass "drain asserts watcher liveness: warns on a lapse, stays silent for a live watcher with a fresh beacon"
}

test_structural_signal_enrichment_preserves_raw_rows() {
  local dir state out expected actual annotation_count outside perl_bin
  dir=$(make_case enrichment)
  state="$dir/state"
  out="$dir/drain.out"
  expected="$dir/expected.out"
  actual="$dir/actual.out"
  outside="$dir/outside-secret"
  printf 'working: first\n\ndone: latest event\n' > "$state/task.status"
  printf 'working: old turn-end context\n' > "$state/turn-only.status"
  printf 'must-not-be-read\n' > "$outside"
  ln -s "$outside" "$state/escape.status"
  perl_bin=$(command -v perl) || fail "perl is required for safe status reads"
  cat > "$dir/fakebin/perl" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = -MFcntl=:DEFAULT ]; then
  for arg in "$@"; do
    if [ "$arg" = "${FM_WAKE_ENRICH_SWAP_PATH:-}" ]; then
      rm -f "$arg"
      ln -s "$FM_WAKE_ENRICH_SWAP_TARGET" "$arg"
      break
    fi
  done
fi
exec "$FM_WAKE_ENRICH_REAL_PERL" "$@"
SH
  chmod +x "$dir/fakebin/perl"

  append_wake "$state" signal task.status "signal: $outside" || fail "direct status wake append failed"
  append_wake "$state" signal task.turn-ended "signal: $outside" || fail "coalesced turn-end wake append failed"
  append_wake "$state" signal turn-only.turn-ended "signal: $outside" || fail "bare turn-end wake append failed"
  append_wake "$state" signal escape.status "signal: $outside" || fail "symlink status wake append failed"
  append_wake "$state" signal arbitrary-key "signal: $outside" || fail "non-status signal wake append failed"
  append_wake "$state" check task.check.sh "check: complete payload" || fail "check wake append failed"
  append_wake "$state" stale test:fm-task "stale: test:fm-task" || fail "stale wake append failed"
  append_wake "$state" heartbeat heartbeat heartbeat || fail "heartbeat wake append failed"

  FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_wake_print_deduped "$2"' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$state/.wake-queue" > "$expected"
  PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$state" FM_WAKE_ENRICH_SWAP_PATH="$state/task.status" \
    FM_WAKE_ENRICH_SWAP_TARGET="$outside" FM_WAKE_ENRICH_REAL_PERL="$perl_bin" "$DRAIN" > "$out" \
    || fail "structural enrichment drain failed"
  awk -F '\t' 'NF == 5 { print }' "$out" > "$actual"
  cmp -s "$expected" "$actual" || fail "enrichment changed or reordered an authoritative raw row"

  annotation_count=$(grep -c '^wake annotation:' "$out" || true)
  [ "$annotation_count" -eq 1 ] || fail "expected only the unreadable-race-safe status annotation, got $annotation_count"
  if grep -E '^wake annotation:.*: task\.status:' "$out" >/dev/null; then
    fail "replaced status file produced an annotation"
  fi
  grep -F 'latest wake-EVENT observed at drain, not current state; historical / not necessarily the triggering event: turn-only.status:' "$out" >/dev/null \
    || fail "bare turn-end mapping did not carry the historical warning"
  if grep -F 'must-not-be-read' "$out" >/dev/null; then
    fail "drain trusted a payload path or followed an out-of-state status symlink"
  fi
  pass "structural signal enrichment is separate, deduped, home-local, and tier-zero for other wakes"
}

test_enrichment_preserves_all_unread_lines_and_status_file_failures() {
  local dir state out i raw_count expected
  dir=$(make_case complete-enrichment)
  state="$dir/state"
  out="$dir/drain.out"
  awk 'BEGIN { printf "done: "; for (i = 0; i < 20000; i++) printf "x"; printf "\n" }' > "$state/huge.status"
  append_wake "$state" signal huge.status "signal: huge" || fail "huge status wake append failed"
  i=1
  while [ "$i" -le 8 ]; do
    awk -v n="$i" 'BEGIN { printf "working-%d: ", n; for (j = 0; j < 3000; j++) printf "y"; printf "\n" }' > "$state/many-$i.status"
    append_wake "$state" signal "many-$i.status" "signal: many-$i" || fail "many-status wake append failed"
    i=$((i + 1))
  done
  : > "$state/empty.status"
  append_wake "$state" signal empty.status "signal: empty" || fail "empty status wake append failed"
  append_wake "$state" signal missing.status "signal: missing" || fail "missing status wake append failed"
  mkdir "$state/malformed.status"
  append_wake "$state" signal malformed.status "signal: malformed" || fail "malformed status wake append failed"
  printf 'done: unreadable\n' > "$state/unreadable.status"
  chmod 000 "$state/unreadable.status"
  append_wake "$state" signal unreadable.status "signal: unreadable" || fail "unreadable status wake append failed"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "complete enrichment drain failed"
  raw_count=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$out")
  [ "$raw_count" -eq 13 ] || fail "missing, unreadable, malformed, empty, or oversized status input hid a raw row"

  expected="wake annotation: latest wake-EVENT observed at drain, not current state: huge.status: $(cat "$state/huge.status")"
  grep -Fx "$expected" "$out" >/dev/null \
    || fail "the oversized unread status line was truncated or omitted"
  i=1
  while [ "$i" -le 8 ]; do
    expected="wake annotation: latest wake-EVENT observed at drain, not current state: many-$i.status: $(cat "$state/many-$i.status")"
    grep -Fx "$expected" "$out" >/dev/null \
      || fail "readable status many-$i was truncated or omitted"
    i=$((i + 1))
  done
  if grep -E '^wake annotation:.*(truncated|omitted)' "$out" >/dev/null; then
    fail "complete unread annotation output still reported dropped content"
  fi
  if grep -E ': (empty|missing|malformed|unreadable)\.status:' "$out" >/dev/null; then
    fail "missing, unreadable, malformed, or empty status file produced an annotation"
  fi
  pass "every readable unread status line is annotated in full while invalid status files preserve their raw wakes"
}

wait_for_file_text() {  # <file> <fixed-text>
  local file=$1 expected=$2 i=0
  while [ "$i" -lt 100 ]; do
    grep -F "$expected" "$file" >/dev/null 2>&1 && return 0
    sleep 0.05
    i=$((i + 1))
  done
  return 1
}

test_slow_annotation_does_not_block_append_and_deleted_file_fails_open() {
  local dir state out1 out2 pid
  dir=$(make_case slow-annotation)
  state="$dir/state"
  out1="$dir/drain-one.out"
  out2="$dir/drain-two.out"
  printf 'done: disappears before bounded read\n' > "$state/slow.status"
  append_wake "$state" signal slow.status "signal: slow" || fail "slow status wake append failed"

  FM_STATE_OVERRIDE="$state" FM_WAKE_ENRICH_TEST_DELAY=3 "$DRAIN" > "$out1" &
  pid=$!
  wait_for_file_text "$out1" "$(printf '\tsignal\tslow.status\t')" \
    || { kill "$pid" 2>/dev/null || true; fail "slow drain did not commit its raw row"; }
  printf 'done: appended while first drain annotates\n' > "$state/next.status"
  append_wake "$state" signal next.status "signal: next" || fail "append blocked or failed during annotation"
  kill -0 "$pid" 2>/dev/null || fail "slow annotation finished before the concurrent append proved lock independence"
  rm -f "$state/slow.status"
  wait "$pid" || fail "deleted status file made the committed drain fail"
  grep -F "$(printf '\tsignal\tslow.status\t')" "$out1" >/dev/null || fail "deleted status file hid the committed raw row"
  if grep -F ': slow.status:' "$out1" >/dev/null; then
    fail "status deleted during annotation still produced an annotation"
  fi
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out2" || fail "follow-up drain after concurrent append failed"
  grep -F "$(printf '\tsignal\tnext.status\t')" "$out2" >/dev/null || fail "concurrent append was not left for the next drain"
  pass "slow annotation releases the append lock and a deleted status file fails open"
}

# Per-actor consume (docs/watcher-continuity.md "Per-actor acknowledgement").
# Drives a MIXED queue snapshot - an unacked main-only check row alongside two
# task-local rows the Pi supervision branch was granted - directly against
# the real bin/fm-wake-drain.sh, independent of the Pi SDK. This is the core
# safety property: a scoped actor's ack must never remove a row outside its
# own eligible snapshot, no matter that row's sequence number relative to
# The pending-warning condition must also survive a queue nobody could read: a
# queue that exists but cannot be counted is not evidence that it was drained.
# The pending count runs awk over the queue, and awk implementations differ on
# whether a failed input open aborts before the END rule; one that reaches END
# reports a 0 count for a queue that was never proved empty.
test_uncountable_queue_still_raises_the_pending_alarm() {
  local dir state awkbin real_awk
  dir=$(make_case uncountable-queue)
  state="$dir/state"
  awkbin="$dir/awkbin"
  mkdir -p "$awkbin"
  printf 'window=test:fm-x\nkind=ship\n' > "$state/x.meta"

  # An awk that still runs its END rule after failing to open its input: it
  # prints a 0 count and exits non-zero. Every other invocation is the real awk.
  real_awk=$(command -v awk) || fail "no awk on PATH"
  cat > "$awkbin/awk" <<SH
#!/usr/bin/env bash
set -u
for _arg in "\$@"; do _last=\$_arg; done
if [ -n "\${_last:-}" ] && [ -e "\$_last" ] && [ ! -r "\$_last" ]; then
  printf '0\\n'
  exit 2
fi
exec "$real_awk" "\$@"
SH
  chmod +x "$awkbin/awk"

  append_wake "$state" stale "fleet:w2:p3" "stale: fleet:w2:p3 (paused, awaiting external)" \
    || fail "stale append failed"
  chmod 000 "$state/.wake-queue" || fail "could not make the queue unreadable"
  PATH="$awkbin:$PATH" FM_STATE_OVERRIDE="$state" "$GUARD" 2> "$dir/unreadable.err" \
    || fail "guard failed on an unreadable queue"
  grep -Fq 'queued wakes pending' "$dir/unreadable.err" \
    || fail "a queue that could not be counted silenced the queued-wake alarm"
  chmod 600 "$state/.wake-queue" || fail "could not restore the queue"

  # Disconfirming half: the same fake awk over a queue that is readable and
  # provably empty stays silent, so the warning above came from the failed count
  # and not from the fake awk itself.
  : > "$state/.wake-queue"
  PATH="$awkbin:$PATH" FM_STATE_OVERRIDE="$state" "$GUARD" 2> "$dir/empty.err" \
    || fail "guard failed on an empty queue"
  ! grep -Fq 'queued wakes pending' "$dir/empty.err" \
    || fail "a provably empty queue raised the queued-wake alarm"

  pass "a queue that cannot be counted keeps the queued-wake alarm up"
}

# A row that lost its structure can never be claimed, presented, or named by an
# --ack-through cutoff, while it still counts as queued: without retirement it
# wedges the queue permanently and keeps waking supervision.
test_unconsumable_rows_are_retired_instead_of_wedging_the_queue() {
  local dir state out err sequence generation
  dir=$(make_case unconsumable-row-retirement)
  state="$dir/state"
  printf 'window=test:fm-x\nkind=ship\n' > "$state/x.meta"

  append_wake "$state" signal "task-a.status" "signal: task-a" || fail "signal append failed"
  printf '1788792074\t574\tstale\tfleet:w2:p3\n' >> "$state/.wake-queue"
  printf '1788792075\tnot-a-sequence\tstale\tfleet:w2:p4\tstale: fleet:w2:p4\n' >> "$state/.wake-queue"

  FM_STATE_OVERRIDE="$state" "$GUARD" 2> "$dir/guard-before.err" || fail "guard failed with unusable rows queued"
  grep -Fq 'queued wakes pending' "$dir/guard-before.err" \
    || fail "guard stayed silent about rows main still has to clear"

  out="$dir/main.out"
  err="$dir/main.err"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" || fail "main drain failed: $(cat "$err")"
  grep -Fq 'retired 2 unusable queue row(s)' "$err" || fail "main drain did not report the rows it retired"
  grep -Fq "$(printf '1788792074\t574\tstale\tfleet:w2:p3')" "$err" \
    || fail "the retired row's content was discarded instead of reported"
  grep -Fq "$(printf '1788792075\tnot-a-sequence\tstale\tfleet:w2:p4\tstale: fleet:w2:p4')" "$err" \
    || fail "the second retired row's content was discarded instead of reported"
  grep -Fq "$(printf '\tsignal\ttask-a.status\t')" "$out" || fail "retirement dropped a usable row"
  [ "$(awk 'END { print NR }' "$state/.wake-queue")" -eq 1 ] || fail "unusable rows survived the drain"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$err")
  [ -n "$sequence" ] && [ -n "$generation" ] || fail "the usable row was presented without an acknowledgement command"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "acknowledgement failed"
  [ ! -s "$state/.wake-queue" ] || fail "the queue stayed wedged after acknowledgement"
  FM_STATE_OVERRIDE="$state" "$GUARD" 2> "$dir/guard-after.err" || fail "guard failed after the queue drained"
  ! grep -Fq 'queued wakes pending' "$dir/guard-after.err" || fail "guard kept warning about an empty queue"

  pass "structurally unusable rows are retired, leaving every remaining row presentable and acknowledgeable"
}

# A wake that lands between a drain and its acknowledgement was never presented
# and sits above the printed cutoff, so the acknowledgement must leave it queued
# for the next drain to present.
test_main_ack_leaves_a_row_that_arrived_after_its_drain_unclaimed() {
  local dir state sequence generation
  dir=$(make_case main-ack-leaves-late-row)
  state="$dir/state"

  append_wake "$state" signal "task-a.status" "signal: task-a" || fail "first signal append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/main.out" 2> "$dir/main.err" \
    || fail "main presentation failed"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/main.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/main.err")
  [ "$sequence" = 1 ] || fail "main was not asked to acknowledge exactly its presented row: $(cat "$dir/main.err")"

  append_wake "$state" signal "task-b.status" "signal: task-b" || fail "late signal append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    > "$dir/ack.out" 2> "$dir/ack.err" || fail "main acknowledgement failed: $(cat "$dir/ack.err")"
  grep -Fq "$(printf '\tsignal\ttask-b.status\t')" "$state/.wake-queue" \
    || fail "main's acknowledgement consumed a row it was never shown"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/main2.out" 2> "$dir/main2.err" \
    || fail "main's next drain failed"
  grep -Fq "$(printf '\tsignal\ttask-b.status\t')" "$dir/main2.out" \
    || fail "main's next drain did not present the late row: $(cat "$dir/main2.out" "$dir/main2.err")"

  pass "acknowledgement leaves a row that arrived after drain queued for the next drain"
}

test_wake_publish_requires_atomic_recovery_evidence() {
  local dir state fakebin real_mv rc out
  dir=$(make_case wake-publish-recovery-evidence)
  state="$dir/state"
  fakebin="$dir/fakebin"
  real_mv=$(command -v mv) || fail "could not locate mv for recovery publication fixture"
  printf 'pending:handling:existing\n' > "$state/.watcher-down"
  cat > "$fakebin/mv" <<'SH'
#!/usr/bin/env bash
last=${!#}
if [ "$last" = "${FM_TEST_PUBLISH_MARKER:-}" ]; then
  exit 1
fi
exec "$FM_TEST_REAL_MV" "$@"
SH
  chmod +x "$fakebin/mv"

  set +e
  PATH="$fakebin:$PATH" FM_TEST_REAL_MV="$real_mv" FM_TEST_PUBLISH_MARKER="$state/.watcher-down" \
    append_wake "$state" signal task.status "signal: publish failure"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "recovery publication failure allowed wake append to succeed"
  [ "$(cat "$state/.watcher-down")" = 'pending:handling:existing' ] \
    || fail "failed atomic publication erased existing recovery evidence"
  [ ! -s "$state/.wake-queue" ] \
    || fail "wake became durable before its recovery evidence"

  PATH="$fakebin:$PATH" FM_TEST_REAL_MV="$real_mv" \
    append_wake "$state" signal task.status "signal: recovered retry" \
    || fail "wake retry did not publish durable recovery evidence"
  out="$dir/drain.out"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "wake retry did not drain"
  grep -F "signal: recovered retry" "$out" >/dev/null \
    || fail "retried wake was not recovered by the durable drain"
  pass "wake append publishes atomic recovery evidence before durable rows"
}

# Recovery mint and wake-delivery logging must not use sibling $() on one
# command (bash 5.2 CHLD-trap parse landmine). Mint failure semantics stay as
# before: a pid/date miss still yields a grammar-valid token and a durable row.
test_recovery_mint_and_delivery_log_avoid_sibling_subst() {
  local dir state marker generation line
  dir=$(make_case recovery-mint-sibling-subst)
  state="$dir/state"

  append_wake "$state" check task 'check: recovery mint' \
    || fail "recovery mint wake append failed"
  marker=$(cat "$state/.watcher-down")
  case "$marker" in
    pending:handling:*|pending:downtime:*) ;;
    *) fail "recovery mint did not write a pending marker: $marker" ;;
  esac
  generation=${marker##*:}
  case "$generation" in
    ''|*[!A-Za-z0-9._-]*) fail "recovery mint produced an empty or invalid generation: [$generation]" ;;
  esac
  case "$generation" in
    [0-9]*.[0-9]*.*) ;;
    *) fail "recovery mint generation lost pid.epoch.suffix shape: $generation" ;;
  esac

  # Delivery log: sequential cleaners, then one printf (no sibling $() args).
  FM_STATE_OVERRIDE="$state" bash -c '
    # shellcheck disable=SC1090,SC1091
    . "$1/bin/fm-push-transition-lib.sh"
    FM_WATCH_DELIVERY_PID=4242
    FM_WATCH_DELIVERY_IDENTITY="pane'$'\t''id"
    watch_delivery_publish "signal: delivery log"
  ' _ "$ROOT" || fail "watch_delivery_publish failed"
  [ -s "$state/.watch-deliveries.log" ] \
    || fail "watch_delivery_publish wrote no delivery log"
  line=$(tail -n 1 "$state/.watch-deliveries.log")
  case "$line" in
    4242*$'\t'*signal:\ delivery\ log) ;;
    *) fail "delivery log line lost pid/identity/reason shape: $line" ;;
  esac

  # Historical bash 5.2 repro used CHLD + sibling $(); when bash >= 5 is the
  # runner, confirm the public mint still yields a nonempty generation with no
  # trap parse error. Bash 5.2 is not installed on this host — skip otherwise.
  if [ "${BASH_VERSINFO[0]}" -ge 5 ]; then
    rm -f -- "$state/.watcher-down"
    FM_STATE_OVERRIDE="$state" bash -c '
      trap : CHLD
      # shellcheck disable=SC1090,SC1091
      . "$1/bin/fm-wake-lib.sh"
      fm_recovery_marker_publish "$2/.watcher-down" downtime
    ' _ "$ROOT" "$state" >"$dir/chld.out" 2>"$dir/chld.err" \
      || fail "bash>=5 CHLD recovery publish failed: $(cat "$dir/chld.err")"
    ! grep -F 'unexpected EOF while looking for matching' "$dir/chld.err" >/dev/null \
      || fail "bash>=5 CHLD still hit sibling-\$() parse error: $(cat "$dir/chld.err")"
    generation=$(cut -d: -f3- "$state/.watcher-down")
    case "$generation" in
      ''|*[!A-Za-z0-9._-]*) fail "bash>=5 CHLD mint left empty/invalid generation" ;;
    esac
  fi

  pass "recovery mint and delivery log avoid sibling \$()"
}

test_legacy_generationless_wake_is_adopted() {
  local dir state row sequence generation
  dir=$(make_case legacy-generationless-wake)
  state="$dir/state"
  row=$(printf '1700000000\t7\tcheck\tlegacy-process-event\tcheck: legacy process-event')
  printf '%s\n' "$row" > "$state/.wake-queue"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/first.out" 2> "$dir/first.err" \
    || fail "generation-less legacy wake could not be adopted"
  grep -F "$row" "$dir/first.out" >/dev/null \
    || fail "adopted legacy wake was not presented"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/first.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/first.err")
  [ "$sequence" = 7 ] && [ -n "$generation" ] \
    || fail "legacy wake adoption omitted its generation-bound acknowledgement"
  [ "$(cat "$state/.watcher-down" 2>/dev/null || true)" = "pending:handling:$generation" ] \
    || fail "legacy wake was not adopted into durable handling recovery"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/replay.out" 2> "$dir/replay.err" \
    || fail "unacknowledged adopted wake could not be re-drained"
  grep -F "$row" "$dir/replay.out" >/dev/null \
    || fail "unacknowledged adopted wake was lost"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" \
    --recovery-generation "$generation" \
    || fail "adopted legacy wake could not be acknowledged"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledged legacy wake remained queued"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/after-ack.out" 2> "$dir/after-ack.err" \
    || fail "post-acknowledgement legacy drain failed"
  ! grep -F "$row" "$dir/after-ack.out" >/dev/null \
    || fail "acknowledged legacy wake was consumed more than once"
  pass "wake drain: generation-less legacy wakes are adopted and acknowledged"
}

# Pin the recovery acknowledgement contract from docs/watcher-continuity.md at
# the queue-library boundary.
# A handover (bin/fm-watch-arm.sh --take-over) undoes only the downtime its own
# watcher stop published over an acknowledged episode or an announced handling
# one. A wake appended between the snapshot and the stop, or a handling episode
# that was never announced, is left for the next watcher's arm check to surface.
handover_case() {  # <state> <acked|handling|announced-handling> <append-between 0|1>
  FM_STATE_OVERRIDE="$1" bash -c '
    # shellcheck disable=SC1090,SC1091
    . "$1/bin/fm-wake-lib.sh"
    marker="$STATE/.watcher-down"
    fm_recovery_marker_publish "$marker" downtime || exit 1
    fm_recovery_marker_read "$marker" || exit 1
    case "$2" in
      acked) fm_recovery_marker_ack "$marker" "${FM_RECOVERY_MARKER_TOKEN##*:}" || exit 1 ;;
      handling) fm_recovery_marker_begin_handling "$marker" || exit 1 ;;
      announced-handling)
        fm_wake_append signal announced "signal: announced before the handover" || exit 1
        fm_recovery_marker_arm_check "$marker" || exit 1
        fm_recovery_marker_begin_handling "$marker" || exit 1
        ;;
    esac
    fm_recovery_marker_read "$marker" || exit 1
    printf "before=%s\n" "$FM_RECOVERY_MARKER_TOKEN"
    fm_recovery_marker_handover_snapshot "$marker" || exit 1
    [ "$3" = 0 ] || fm_wake_append signal handover "signal: appended during the handover" || exit 1
    # The stopped watcher closes and publishes downtime, as its EXIT cleanup does.
    fm_recovery_marker_publish "$marker" downtime || exit 1
    fm_recovery_marker_handover_restore "$marker" "$FM_RECOVERY_HANDOVER_TOKEN" "$FM_RECOVERY_HANDOVER_SEQ" || exit 1
    fm_recovery_marker_read "$marker" || exit 1
    printf "after=%s\n" "$FM_RECOVERY_MARKER_TOKEN"
  ' _ "$ROOT" "$2" "$3"
}

test_handover_restore_undoes_only_its_own_stop() {
  local out before after
  out=$(handover_case "$(make_case handover-acked)/state" acked 0) || fail "acked handover case failed: $out"
  before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
  after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
  case "$before" in acked:downtime:*) ;; *) fail "fixture: the episode was not acknowledged: $out" ;; esac
  [ "$after" = "$before" ] || fail "a handover with nothing queued left a downtime episode: $out"

  out=$(handover_case "$(make_case handover-appended)/state" acked 1) || fail "appended handover case failed: $out"
  before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
  after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
  case "$after" in
    pending:downtime:*) [ "${after##*:}" != "${before##*:}" ] || fail "fixture: no fresh episode opened: $out" ;;
    *) fail "a handover hid a wake appended during it: $out" ;;
  esac

  out=$(handover_case "$(make_case handover-handling)/state" handling 0) || fail "handling handover case failed: $out"
  before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
  after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
  case "$before" in pending:handling:*) ;; *) fail "fixture: the episode was not being handled: $out" ;; esac
  [ "$after" = "pending:downtime:${before##*:}" ] || fail "a handover rewrote an episode main had not acknowledged: $out"

  out=$(handover_case "$(make_case handover-announced-handling)/state" announced-handling 0) \
    || fail "announced handling handover case failed: $out"
  before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
  after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
  case "$before" in announced:handling:*) ;; *) fail "fixture: the handled episode was not announced: $out" ;; esac
  [ "$after" = "$before" ] || fail "a handover left an announced handling episode to be presented again: $out"

  out=$(handover_case "$(make_case handover-announced-handling-appended)/state" announced-handling 1) \
    || fail "appended announced handling handover case failed: $out"
  before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
  after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
  [ "$after" = "pending:downtime:${before##*:}" ] || fail "a handover hid a wake appended during open handling: $out"
  pass "a handover undoes only the downtime its own stop published over an acknowledged or announced handling episode"
}

test_stale_recovery_generation_cannot_touch_a_newer_episode() {
  local dir state first_err replay_err sequence generation handling_marker
  local newer_marker newer_sequence newer_generation rc
  dir=$(make_case stale-recovery-generation)
  state="$dir/state"

  append_wake "$state" check first 'check: first generation' \
    || fail "first generation wake append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/first.out" 2> "$dir/first.err" \
    || fail "first generation drain failed"
  first_err="$dir/first.err"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$first_err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$first_err")
  [ -n "$sequence" ] && [ -n "$generation" ] \
    || fail "first drain did not emit a generation-bound acknowledgement"

  append_wake "$state" check second 'check: same episode' \
    || fail "first same-episode wake append failed"
  append_wake "$state" check third 'check: same episode again' \
    || fail "second same-episode wake append failed"
  handling_marker=$(cat "$state/.watcher-down")
  [ "${handling_marker##*:}" = "$generation" ] \
    || fail "repeated publications replaced the outstanding recovery generation"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" \
    --recovery-generation "$generation" > "$dir/handled-ack.out" 2> "$dir/handled-ack.err" \
    || fail "a publication during handling invalidated the printed acknowledgement"
  ! grep "$(printf '\tcheck\tfirst\t')" "$state/.wake-queue" >/dev/null \
    || fail "the handled row was not consumed"
  grep "$(printf '\tcheck\tsecond\t')" "$state/.wake-queue" >/dev/null \
    || fail "a row above the acknowledged sequence was consumed"
  grep "$(printf '\tcheck\tthird\t')" "$state/.wake-queue" >/dev/null \
    || fail "the second row above the acknowledged sequence was consumed"
  case "$(cat "$state/.watcher-down")" in
    pending:*) ;;
    *) fail "an episode with rows still queued was retired" ;;
  esac

  # Retire that episode, then let a genuinely newer one open.
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/replay.out" 2> "$dir/replay.err" \
    || fail "remaining wake could not be re-drained"
  replay_err="$dir/replay.err"
  grep "$(printf '\tcheck\tsecond\t')" "$dir/replay.out" >/dev/null \
    || fail "remaining wake did not re-surface"
  grep "$(printf '\tcheck\tthird\t')" "$dir/replay.out" >/dev/null \
    || fail "second remaining wake did not re-surface"
  newer_sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$replay_err")
  newer_generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$replay_err")
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$newer_sequence" \
    --recovery-generation "$newer_generation" \
    || fail "the handled episode could not be acknowledged"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledgement left durable wakes queued"

  append_wake "$state" check fourth 'check: newer recovery generation' \
    || fail "newer generation wake append failed"
  newer_marker=$(cat "$state/.watcher-down")
  [ "${newer_marker##*:}" != "$generation" ] \
    || fail "a retired episode did not open a new recovery generation"

  rc=0
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" \
    --recovery-generation "$generation" > "$dir/stale-ack.out" 2> "$dir/stale-ack.err" || rc=$?
  [ "$rc" -eq 0 ] \
    || fail "a stale acknowledgement failed instead of degrading safely: $(cat "$dir/stale-ack.err")"
  if ! grep -F 'WAKE_ACK_REQUIRED' "$dir/stale-ack.err" >/dev/null \
    || ! grep -F 're-run' "$dir/stale-ack.err" >/dev/null; then
    fail "a stale acknowledgement did not name its own remedy: $(cat "$dir/stale-ack.err")"
  fi
  [ "$(cat "$state/.watcher-down")" = "$newer_marker" ] \
    || fail "a stale acknowledgement retired the newer recovery episode"
  grep "$(printf '\tcheck\tfourth\t')" "$state/.wake-queue" >/dev/null \
    || fail "a stale acknowledgement consumed the newer durable wake"
  pass "wake drain: a stale acknowledgement cannot retire or consume a newer recovery episode"
}

# An acknowledgement for an EARLIER wake while the current one is still
# presented consumes nothing. That must be said plainly, with the exact command
# for the current wake, because "re-run the drain" re-presents the same row and
# invites the same stale acknowledgement again (the refused-ack loop).
stale_ack_remedy() {  # <stderr-file> -> "<seq>\t<generation>"
  local seq generation
  seq=$(sed -n 's/^wake drain: nothing was acknowledged through [0-9][0-9]*.*run bin\/fm-wake-drain.sh --ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]* after handling it$/\1/p' "$1")
  generation=$(sed -n 's/^wake drain: nothing was acknowledged through [0-9][0-9]*.*run bin\/fm-wake-drain.sh --ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\) after handling it$/\1/p' "$1")
  [ -n "$seq" ] && [ -n "$generation" ] || return 1
  printf '%s\t%s\n' "$seq" "$generation"
}

test_stale_ack_that_consumes_nothing_names_the_current_wake() {
  local dir state first_seq first_gen second_seq second_gen remedy rc
  dir=$(make_case stale-ack-current-wake)
  state="$dir/state"

  append_wake "$state" check first 'check: first wake' || fail "first append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/first.out" 2> "$dir/first.err" || fail "first drain failed"
  first_seq=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation .*/\1/p' "$dir/first.err")
  first_gen=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/first.err")
  [ -n "$first_seq" ] && [ -n "$first_gen" ] || fail "first drain printed no acknowledgement command"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$first_seq" --recovery-generation "$first_gen" \
    || fail "first acknowledgement failed"

  append_wake "$state" check second 'check: second wake' || fail "second append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/second.out" 2> "$dir/second.err" || fail "second drain failed"
  second_seq=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation .*/\1/p' "$dir/second.err")
  second_gen=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/second.err")
  [ "$second_seq" -gt "$first_seq" ] || fail "second drain did not present a newer row"

  # The stale acknowledgement: the previous wake's command, re-run from memory.
  rc=0
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$first_seq" --recovery-generation "$first_gen" \
    > "$dir/stale.out" 2> "$dir/stale.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "a stale acknowledgement failed instead of degrading safely: $(cat "$dir/stale.err")"
  grep -F "nothing was acknowledged through $first_seq" "$dir/stale.err" >/dev/null \
    || fail "a no-op acknowledgement was not reported as acknowledging nothing: $(cat "$dir/stale.err")"
  grep -F "the current wake is row $second_seq" "$dir/stale.err" >/dev/null \
    || fail "a no-op acknowledgement did not name the current wake: $(cat "$dir/stale.err")"
  ! grep -F 're-run' "$dir/stale.err" >/dev/null \
    || fail "a no-op acknowledgement told the caller to drain again instead of naming the exact command: $(cat "$dir/stale.err")"
  remedy=$(stale_ack_remedy "$dir/stale.err") \
    || fail "a no-op acknowledgement did not print the exact current command: $(cat "$dir/stale.err")"
  [ "${remedy%%$'\t'*}" = "$second_seq" ] && [ "${remedy##*$'\t'}" = "$second_gen" ] \
    || fail "the printed remedy differs from the drain's own WAKE_ACK_REQUIRED command: $remedy vs $second_seq/$second_gen"
  grep "$(printf '\tcheck\tsecond\t')" "$state/.wake-queue" >/dev/null \
    || fail "a stale acknowledgement consumed the current wake"

  # Following the printed command, verbatim, closes the wake and the episode.
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "${remedy%%$'\t'*}" --recovery-generation "${remedy##*$'\t'}" \
    2> "$dir/remedy.err" || fail "the printed remedy failed: $(cat "$dir/remedy.err")"
  [ ! -s "$state/.wake-queue" ] || fail "the printed remedy left the current wake queued"
  ! grep -F 'nothing was acknowledged' "$dir/remedy.err" >/dev/null \
    || fail "a real acknowledgement was reported as acknowledging nothing: $(cat "$dir/remedy.err")"
  case "$(cat "$state/.watcher-down")" in
    acked:*) ;;
    *) fail "the printed remedy did not retire the recovery episode" ;;
  esac
  pass "wake drain: an acknowledgement that consumes nothing says so and names the exact command for the current wake"
}

test_recovery_ack_failure_is_reported() {
  local dir state fakebin real_mv rc generation
  dir=$(make_case recovery-ack-failure)
  state="$dir/state"
  fakebin="$dir/fakebin"
  real_mv=$(command -v mv) || fail "could not locate mv for recovery acknowledgement fixture"
  printf 'pending:handling:fixture\n' > "$state/.watcher-down"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/initial.out" 2> "$dir/initial.err" \
    || fail "initial recovery drain failed"
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through 0 --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/initial.err")
  [ -n "$generation" ] || fail "initial recovery drain omitted its generation"
  cat > "$fakebin/mv" <<'SH'
#!/usr/bin/env bash
last=${!#}
if [ "$last" = "${FM_TEST_ACK_MARKER:-}" ]; then
  exit 1
fi
exec "$FM_TEST_REAL_MV" "$@"
SH
  chmod +x "$fakebin/mv"

  set +e
  PATH="$fakebin:$PATH" FM_TEST_REAL_MV="$real_mv" FM_TEST_ACK_MARKER="$state/.watcher-down" \
    FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 0 --recovery-generation "$generation" \
      > "$dir/drain.out" 2> "$dir/drain.err"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "recovery acknowledgement failure was reported as success"
  grep -F 'recovery episode could not be retired safely' "$dir/drain.err" >/dev/null \
    || fail "recovery acknowledgement failure had no explicit diagnostic"
  grep -F 'WAKE_ACK_REQUIRED' "$dir/drain.err" >/dev/null \
    || fail "recovery acknowledgement failure did not name its own remedy"
  [ "$(cat "$state/.watcher-down")" = "pending:handling:$generation" ] \
    || fail "failed acknowledgement corrupted the pending recovery marker"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 0 --recovery-generation "$generation" \
    > "$dir/retry.out" 2> "$dir/retry.err" \
    || fail "recovery acknowledgement did not succeed on retry"
  [ "$(cat "$state/.watcher-down")" = "acked:handling:$generation" ] \
    || fail "successful retry did not acknowledge pending recovery state"
  pass "wake drain: recovery acknowledgement failures are explicit and retryable"
}

test_interruption_before_and_after_raw_commit() {
  local dir state before_out after_out replay_out empty_out pid rc count i sequence generation
  dir=$(make_case interruption)
  state="$dir/state"
  before_out="$dir/before.out"
  after_out="$dir/after.out"
  replay_out="$dir/replay.out"
  empty_out="$dir/empty.out"
  printf 'done: interruption fixture\n' > "$state/task.status"
  append_wake "$state" signal task.status "signal: task" || fail "pre-commit interruption wake append failed"

  FM_STATE_OVERRIDE="$state" FM_WAKE_DRAIN_TEST_DELAY_BEFORE_COMMIT=5 "$DRAIN" > "$before_out" &
  pid=$!
  i=0
  while [ "$i" -lt 100 ]; do
    if [ "$(cat "$state/.wake-queue.lock/pid" 2>/dev/null || true)" = "$pid" ] \
      && grep -Eq '^(pending|announced):handling:' "$state/.watcher-down" 2>/dev/null; then
      break
    fi
    sleep 0.05
    i=$((i + 1))
  done
  [ "$i" -lt 100 ] || { kill "$pid" 2>/dev/null || true; fail "pre-commit drain never entered its serialized read boundary"; }
  kill -TERM "$pid" 2>/dev/null || fail "could not interrupt drain before raw commitment"
  set +e
  wait "$pid"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "pre-commit interruption unexpectedly succeeded"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$replay_out" 2> "$dir/replay.err" || fail "restored pre-commit wake did not drain"
  count=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$replay_out")
  [ "$count" -eq 1 ] || fail "pre-commit interruption lost or duplicated the durable row"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/replay.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/replay.err")
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "pre-commit replay acknowledgement failed"

  append_wake "$state" signal task.status "signal: task after commit" || fail "post-commit interruption wake append failed"
  FM_STATE_OVERRIDE="$state" FM_WAKE_ENRICH_TEST_DELAY=5 "$DRAIN" > "$after_out" &
  pid=$!
  wait_for_file_text "$after_out" "$(printf '\tsignal\ttask.status\t')" \
    || { kill "$pid" 2>/dev/null || true; fail "post-commit drain did not print its raw row"; }
  [ -s "$state/.wake-queue" ] \
    || { kill "$pid" 2>/dev/null || true; fail "post-commit drain consumed its raw row before handling acknowledgement"; }
  kill -TERM "$pid" 2>/dev/null || fail "could not interrupt drain after raw presentation"
  set +e
  wait "$pid"
  set -e
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$empty_out" 2> "$dir/after-replay.err" \
    || fail "drain after post-presentation interruption failed"
  count=$(awk -F '\t' 'NF == 5 { count++ } END { print count + 0 }' "$empty_out")
  [ "$count" -eq 1 ] || fail "interrupted handling did not replay its durable row exactly once"
  sequence=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$dir/after-replay.err")
  generation=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$dir/after-replay.err")
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through "$sequence" --recovery-generation "$generation" \
    || fail "post-interruption replay acknowledgement failed"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledged interrupted wake remained durable"
  pass "interruptions preserve durable rows until post-handling acknowledgement"
}

# The guarded self-announced status append (fm_wake_status_append_self_announced)
# and the seen-signature gate it shares with the watcher's signal scan. Both
# directions of the dedup contract are pinned through the real library
# functions: a file this home already knows (seen marker or OPEN DECISIONS
# fold) plus the home's own bookkeeping close stays
# announced (no wake), while ANY unannounced byte - a pending foreign line, a
# missing cursor, a later different note - reads as wake-worthy.
test_self_announced_append_guards() {
  local dir state status folded rc=0
  dir=$(make_case self-announced-append)
  state="$dir/state"
  status="$state/t.status"
  folded="$state/folded.status"

  run_wake_lib() {
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; shift; "$@"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  # FIRST status change: a fresh file with no marker is unannounced (wakes).
  printf 'working: first line\n' > "$status"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a never-announced status file read as already announced"

  # A close over those never-announced bytes must not swallow them.
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k0]: answered: too early' || rc=$?
  [ "$rc" -eq 1 ] || fail "a close over never-announced bytes did not fail toward waking (rc=$rc)"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a close over never-announced bytes swallowed the pending wake"

  # Prime the marker to current (the watcher just surfaced/absorbed everything).
  prime_status_seen "$state" "$status" || fail "could not prime the seen marker"

  # A self-announced bookkeeping close on a fully announced file is suppressed.
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k1]: answered: closed by this home' \
    || fail "self-announced append on an announced file was not suppressed (rc=$?)"
  sed -E 's/ \[at=[0-9]+\]//' "$status" | grep -Fq 'resolved [key=k1]: answered: closed by this home' \
    || fail "the suppressed close was not appended"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    || fail "the self-announced close left unannounced bytes behind"

  # A later DIFFERENT note from any other writer still wakes.
  printf 'needs-decision [key=k2]: a new decision\n' >> "$status"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a later different note on the same task read as already announced"

  # With that foreign line pending, a bookkeeping close must NOT advance the
  # marker over it: the close appends but the file stays wake-worthy.
  rc=0
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k1]: answered: second close' || rc=$?
  [ "$rc" -eq 1 ] || fail "a close over pending foreign bytes did not fail toward waking (rc=$rc)"
  sed -E 's/ \[at=[0-9]+\]//' "$status" | grep -Fq 'resolved [key=k1]: answered: second close' \
    || fail "the fail-toward-waking close was not appended"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a close over pending foreign bytes swallowed the pending wake"

  # UTF-8 close on an announced file: byte accounting must hold for multibyte.
  prime_status_seen "$state" "$status" || fail "could not re-prime the seen marker"
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    "$(printf 'resolved [key=k2]: answered: caf\xc3\xa9 rentr\xc3\xa9e')" \
    || fail "a multibyte self-announced close was not suppressed (rc=$?)"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    || fail "multibyte byte accounting broke the self-announce guard"

  # Issue 4767: a drain that folded OPEN DECISIONS has already presented those
  # bytes to this home even when the watcher has not written a matching seen
  # marker. The bookkeeping close must stay quiet; a later worker line must not.
  printf 'needs-decision [key=k3]: pick one\n' > "$folded"
  run_wake_lib fm_wake_signal_seen_current "$state" "$folded" \
    && fail "an unfolded file without a seen marker read as announced"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    status_open_decisions_incremental "$2" >/dev/null
  ' _ "$ROOT/bin/fm-classify-lib.sh" "$folded" \
    || fail "could not fold the open decision"
  run_wake_lib fm_wake_status_append_self_announced "$state" "$folded" \
    'resolved [key=k3]: answered: folded close' \
    || fail "a close after an OPEN DECISIONS fold was not self-announced (rc=$?)"
  run_wake_lib fm_wake_signal_seen_current "$state" "$folded" \
    || fail "the folded close left unannounced bytes behind"
  printf 'blocked: worker still needs help\n' >> "$folded"
  run_wake_lib fm_wake_signal_seen_current "$state" "$folded" \
    && fail "a later worker line after a folded close was swallowed"

  pass "self-announced appends suppress only their own bytes and fail toward waking"
}

# Two distinct --resolve-key closes after an OPEN DECISIONS fold record their
# own byte ranges, so the watcher's span classification never reports the
# answers. The fold alone does not mark the worker's decisions seen, because
# any actor's drain folds: a folded decision this home has not answered still
# classifies as a new signal. Once the watcher has classified the worker's
# decisions and nothing beyond them, only the owned-append ledger can vouch
# for the two answers sitting past that offset, and a later worker line past
# the recorded ranges still wakes.
test_separate_self_announced_answers_after_fold_are_owned() {
  local dir state status rc events pre_answer ident
  dir=$(make_case multi-answer-owned)
  state="$dir/state"
  status="$state/t.status"

  run_wake_lib() {
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; shift; "$@"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  {
    printf 'needs-decision [key=k1]: pick REST or RPC\n'
    printf 'needs-decision [key=k2]: pick us-east or eu-west\n'
    printf 'needs-decision [key=k3]: pick a database\n'
  } > "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>"$dir/fold.err" \
    || fail "the OPEN DECISIONS fold drain failed"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a fold alone marked unclassified worker decisions as seen"

  pre_answer=$(wc -c < "$status" | tr -d '[:space:]')
  rc=0
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k1]: answered: REST' || rc=$?
  [ "$rc" -eq 1 ] || fail "the first answer over unclassified decisions did not fail toward waking (rc=$rc)"
  rc=0
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k2]: answered: eu-west' || rc=$?
  [ "$rc" -eq 1 ] || fail "the second answer over unclassified decisions did not fail toward waking (rc=$rc)"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "unclassified worker decisions were hidden behind this home's answers"

  events=$(FM_STATE_OVERRIDE="$state" bash -c '. "$1"; status_span_first_actionable "$2" 0' _ "$ROOT/bin/fm-classify-lib.sh" "$status") \
    || fail "the unanswered folded decision was not classified as actionable"
  [ "$events" = 'needs-decision [key=k3]: pick a database' ] \
    || fail "the span classification reported more than the unanswered decision: $events"

  ident=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"; _fm_open_decisions_file_ident "$2"
  ' _ "$ROOT/bin/fm-classify-lib.sh" "$status") \
    || fail "could not read the status identity"
  run_wake_lib fm_wake_status_seen_commit "$state" "$status" "$pre_answer" "$ident" \
    || fail "could not record the watcher classifying the worker's decisions"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    || fail "the owned answers past the classified offset were left to re-wake this home"

  printf 'blocked [key=creds]: need staging credentials\n' >> "$status"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a later worker line after two owned answers was swallowed"

  pass "separate self-announced answers after a fold stay owned; worker decisions and later lines still wake"
}

# The owned ledger only vouches for growth it recorded. A signature change
# with no growth past the classified offset, such as the log turning
# unreadable, must still read as unreported, before and after owned growth.
test_unreadable_status_is_not_owned() {
  local dir state status
  dir=$(make_case owned-unreadable)
  state="$dir/state"
  status="$state/t.status"

  run_wake_lib() {
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; shift; "$@"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  if [ "$(id -u)" -eq 0 ]; then
    pass "unreadable status check skipped: root reads mode-000 files"
    return 0
  fi
  printf 'needs-decision [key=k1]: pick one\n' > "$status"
  run_wake_lib fm_wake_status_mark_current "$state" "$status" \
    || fail "could not prime the announced baseline"
  chmod 000 "$status"
  if run_wake_lib fm_wake_signal_seen_current "$state" "$status"; then
    chmod 600 "$status"
    fail "an unreadable fully classified status read as already seen"
  fi
  chmod 600 "$status"

  run_wake_lib fm_wake_status_mark_current "$state" "$status" \
    || fail "could not re-prime the announced baseline"
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k1]: answered: one' \
    || fail "the owned close was not self-announced"
  printf 'needs-decision [key=k2]: pick two\n' >> "$status"
  run_wake_lib fm_wake_status_mark_current "$state" "$status" \
    || fail "could not record the watcher classifying the worker line"
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=k2]: answered: two' \
    || fail "the second owned close was not self-announced"
  chmod 000 "$status"
  if run_wake_lib fm_wake_signal_seen_current "$state" "$status"; then
    chmod 600 "$status"
    fail "an unreadable status after owned growth read as already seen"
  fi
  chmod 600 "$status"
  pass "an unreadable status still reads as unreported, with or without owned growth"
}

test_folded_worker_resolved_is_not_owned_lag() {
  local dir state status rc
  dir=$(make_case folded-worker-resolved)
  state="$dir/state"
  status="$state/t.status"

  run_wake_lib() {
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; shift; "$@"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  {
    printf 'needs-decision [key=budget]: approve spend?\n'
    printf 'needs-decision [key=vendor]: vendor A or B?\n'
    printf 'resolved [key=vendor]: picked vendor B myself, cheaper\n'
  } > "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>"$dir/fold.err" \
    || fail "the OPEN DECISIONS fold drain failed"

  rc=0
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=budget]: answered: approved' || rc=$?
  [ "$rc" -eq 1 ] || fail "a close over a folded worker resolved did not fail toward waking (rc=$rc)"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    && fail "a worker resolved in the folded span was treated as already owned"

  pass "a worker resolved in fold lag still wakes after this home's close"
}

# A trap that fires inside a lock's critical section abandons the holding
# frame, and the exit path then re-acquires the same lock (a TERM inside a
# recovery-marker section is the reproduced case: the watcher's reap wedged
# forever spinning against its own pid). The same-process re-acquire must
# reclaim the abandoned hold, while a SUBSHELL still waits on its parent's
# live hold exactly as before.
test_self_held_lock_reclaims_instead_of_deadlocking() {
  local dir state rc
  dir=$(make_case self-held-lock)
  state="$dir/state"
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    lock="$2/.fixture.lock"
    fm_lock_acquire_wait "$lock" || exit 10
    fm_lock_try_acquire "$lock" || exit 11
    fm_lock_release "$lock"
    [ ! -e "$lock" ] && [ ! -L "$lock" ] || exit 12
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" || rc=$?
  [ "$rc" -eq 0 ] || fail "self-held lock was not reclaimed cleanly (rc=$rc)"
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    lock="$2/.fixture2.lock"
    fm_lock_acquire_wait "$lock" || exit 10
    ( fm_lock_try_acquire "$lock" && exit 13; exit 0 ) || exit 13
    fm_lock_release "$lock"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" || rc=$?
  [ "$rc" -eq 0 ] || fail "a subshell reclaimed its parent's live hold (rc=$rc)"
  pass "an abandoned same-process lock hold is reclaimed; a parent's live hold is not"
}

test_subshell_lock_ownership_without_bashpid() {
  local dir state rc
  dir=$(make_case subshell-lock-ownership)
  state="$dir/state"
  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    unset BASHPID
    . "$1"
    lock="$2/.fixture.lock"
    fm_lock_acquire_wait "$lock" || exit 10
    ( fm_lock_release "$lock" )
    [ "$(cat "$lock/pid")" = "$$" ] || exit 11
    ( fm_lock_try_acquire "$lock" && exit 12; exit 0 ) || exit 12
    fm_lock_release "$lock"
    (
      fm_lock_acquire_wait "$lock" || exit 13
      [ "$(cat "$lock/pid")" != "$$" ] || exit 14
      fm_lock_try_acquire "$lock" || exit 15
      fm_lock_set_role "$lock" terminal-check || exit 16
      fm_lock_release "$lock"
      [ ! -e "$lock" ] && [ ! -L "$lock" ] || exit 17
    ) || exit $?
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state" || rc=$?
  [ "$rc" -eq 0 ] || fail "subshell lock ownership without BASHPID failed (rc=$rc)"
  pass "without BASHPID a subshell cannot release or reclaim its parent lock and owns its own hold"
}

# A bounded waiter acquires in a helper process, but the caller must own the
# lock once contention clears so it can safely hold and release the critical
# section itself.
test_bounded_lock_handoff_after_contention() {
  local dir state lock holder_pid waiter_pid i recorded_pid real_sleep sleep_log
  dir=$(make_case bounded-lock-handoff)
  state="$dir/state"
  lock="$state/.fixture.lock"
  sleep_log="$dir/waiter-sleeps"
  real_sleep=$(command -v sleep) || fail "sleep is unavailable for the handoff fixture"
  cat > "$dir/fakebin/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$FM_HANDOFF_SLEEP_LOG"
exec "$FM_HANDOFF_REAL_SLEEP" "$@"
SH
  chmod +x "$dir/fakebin/sleep"

  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2" || exit 10
    printf "ready\n" > "$3"
    while [ ! -e "$4" ]; do sleep 0.05; done
    fm_lock_release "$2"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$lock" "$dir/holder.ready" "$dir/release-holder" &
  holder_pid=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$dir/holder.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$dir/holder.ready" ] \
    || { kill "$holder_pid" 2>/dev/null || true; fail "handoff fixture holder never acquired its lock"; }

  PATH="$dir/fakebin:$PATH" FM_HANDOFF_SLEEP_LOG="$sleep_log" FM_HANDOFF_REAL_SLEEP="$real_sleep" \
    FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait_bounded "$2" 5 || exit 11
    current=${BASHPID:-$$}
    printf "%s\n" "$current" > "$3"
    while [ ! -e "$4" ]; do sleep 0.05; done
    [ "$(cat "$2/pid" 2>/dev/null || true)" = "$current" ] || exit 12
    fm_lock_release "$2"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$lock" "$dir/waiter.ready" "$dir/release-waiter" &
  waiter_pid=$!
  i=0
  while [ "$i" -lt 100 ] && ! grep -Fx '0.1' "$sleep_log" >/dev/null 2>&1; do
    sleep 0.05
    i=$((i + 1))
  done
  grep -Fx '0.1' "$sleep_log" >/dev/null 2>&1 \
    || { kill "$holder_pid" "$waiter_pid" 2>/dev/null || true; fail "bounded helper never entered its contended wait"; }
  [ ! -e "$dir/waiter.ready" ] \
    || { kill "$holder_pid" "$waiter_pid" 2>/dev/null || true; fail "bounded waiter bypassed a live holder"; }

  : > "$dir/release-holder"
  wait "$holder_pid" || { kill "$waiter_pid" 2>/dev/null || true; fail "fixture holder did not release cleanly"; }
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$dir/waiter.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$dir/waiter.ready" ] \
    || { kill "$waiter_pid" 2>/dev/null || true; fail "bounded waiter did not acquire after contention cleared"; }
  recorded_pid=$(cat "$dir/waiter.ready")
  [ "$recorded_pid" = "$waiter_pid" ] && [ "$(cat "$lock/pid" 2>/dev/null || true)" = "$waiter_pid" ] \
    || { kill "$waiter_pid" 2>/dev/null || true; fail "bounded acquire did not hand lock ownership to its caller"; }

  : > "$dir/release-waiter"
  wait "$waiter_pid" || fail "caller could not release its handed-off lock"
  [ ! -e "$lock" ] && [ ! -L "$lock" ] || fail "handed-off lock remained after caller release"
  pass "bounded acquire hands ownership to the waiting caller after contention"
}

# A live-but-stuck presentation lock must not strand the executable drain. The
# presentation remains retriable on the next pass, while the separate queue
# mutation lock keeps its blocking all-or-nothing acknowledgement contract.
test_live_presentation_holder_is_deadlined_without_weakening_ack() {
  local dir state status queue_out queue_err first_out first_err second_out second_err replay_out replay_err
  local queue_holder presentation_holder ack_holder i start elapsed rc advisory_count
  dir=$(make_case presentation-lock-deadline)
  state="$dir/state"
  status="$state/task.status"
  queue_out="$dir/queue.out"
  queue_err="$dir/queue.err"
  first_out="$dir/first.out"
  first_err="$dir/first.err"
  second_out="$dir/second.out"
  second_err="$dir/second.err"
  replay_out="$dir/replay.out"
  replay_err="$dir/replay.err"

  printf 'needs-decision [key=fixture]: presentation remains retriable\n' > "$status"
  append_wake "$state" signal task.status "signal: $status" \
    || fail "could not seed the presentation-deadline wake"

  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2"
    printf "ready\n" > "$3"
    exec sleep 30
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.wake-queue.lock" "$dir/queue.ready" &
  queue_holder=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$dir/queue.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$dir/queue.ready" ] \
    || { kill "$queue_holder" 2>/dev/null || true; fail "queue holder never acquired its lock"; }

  start=$(date +%s)
  FM_STATE_OVERRIDE="$state" FM_STATUS_PRESENTATION_LOCK_TIMEOUT=1 \
    "$DRAIN" > "$queue_out" 2> "$queue_err" \
    || { kill "$queue_holder" 2>/dev/null || true; fail "bounded queue presentation drain failed"; }
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -le 4 ] \
    || { kill "$queue_holder" 2>/dev/null || true; fail "queue lock delayed the drain for ${elapsed}s"; }
  advisory_count=$(grep -Fc \
    "WAKE DRAIN SKIPPED: queue lock remains held by live pid $queue_holder" \
    "$queue_out" || true)
  [ "$advisory_count" -eq 1 ] \
    || { kill "$queue_holder" 2>/dev/null || true; fail "queue deadline did not emit exactly one holder advisory"; }
  [ ! -s "$queue_err" ] \
    || { kill "$queue_holder" 2>/dev/null || true; fail "queue deadline leaked helper-process diagnostics"; }
  if grep "$(printf '\tsignal\t')" "$queue_out" >/dev/null \
    || grep -F 'WAKE_ACK_REQUIRED:' "$queue_err" >/dev/null; then
    kill "$queue_holder" 2>/dev/null || true
    fail "contended queue lock allowed a partial drain"
  fi
  grep "$(printf '\tsignal\t')" "$state/.wake-queue" >/dev/null \
    || { kill "$queue_holder" 2>/dev/null || true; fail "contended queue lock changed the durable wake"; }

  kill "$queue_holder" 2>/dev/null || true
  wait "$queue_holder" 2>/dev/null || true

  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2"
    printf "ready\n" > "$3"
    exec sleep 30
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.status-presentation-lock" "$dir/presentation.ready" &
  presentation_holder=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$dir/presentation.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$dir/presentation.ready" ] \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "presentation holder never acquired its lock"; }

  start=$(date +%s)
  FM_STATE_OVERRIDE="$state" FM_STATUS_PRESENTATION_LOCK_TIMEOUT=1 \
    "$DRAIN" > "$first_out" 2> "$first_err" \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "bounded presentation drain failed"; }
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -le 4 ] \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "presentation lock delayed the drain for ${elapsed}s"; }
  advisory_count=$(grep -Fc \
    "STATUS PRESENTATION SKIPPED: lock remains held by live pid $presentation_holder" \
    "$first_out" || true)
  [ "$advisory_count" -eq 1 ] \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "presentation deadline did not emit exactly one holder advisory"; }
  # The queued wake needs supervision even while status presentation is blocked.
  grep -F 'WATCHER DOWN' "$first_err" >/dev/null \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "presentation deadline hid the watcher-down alarm"; }
  grep -F 'WARNING: queued wakes pending' "$first_err" >/dev/null \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "presentation deadline hid the pending-wake warning"; }
  grep "$(printf '\tsignal\t')" "$first_out" >/dev/null \
    || { kill "$presentation_holder" 2>/dev/null || true; fail "bounded presentation dropped the durable wake row"; }
  if grep -F 'task.status: needs-decision [key=fixture]' "$first_out" >/dev/null; then
    kill "$presentation_holder" 2>/dev/null || true
    fail "contended presentation emitted status content without its cursor lock"
  fi

  kill "$presentation_holder" 2>/dev/null || true
  wait "$presentation_holder" 2>/dev/null || true
  FM_STATE_OVERRIDE="$state" FM_STATUS_PRESENTATION_LOCK_TIMEOUT=1 \
    "$DRAIN" > "$second_out" 2> "$second_err" || fail "presentation retry failed"
  grep -F 'task.status: needs-decision [key=fixture]: presentation remains retriable' "$second_out" >/dev/null \
    || fail "the next presentation pass did not surface the skipped status"

  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2"
    printf "ready\n" > "$3"
    exec sleep 30
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.wake-queue.lock" "$dir/ack.ready" &
  ack_holder=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$dir/ack.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$dir/ack.ready" ] \
    || { kill "$ack_holder" 2>/dev/null || true; fail "acknowledgement holder never acquired the queue lock"; }

  rc=0
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    shift
    fm_run_timed 1 "$@"
  ' _ "$ROOT/bin/fm-timeout-lib.sh" "$DRAIN" \
    --ack-through "$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation [A-Za-z0-9._-][A-Za-z0-9._-]*$/\1/p' "$second_err")" \
    --recovery-generation "$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through [0-9][0-9]* --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1/p' "$second_err")" \
    > "$dir/ack-held.out" 2> "$dir/ack-held.err" || rc=$?
  [ "$rc" -eq 124 ] \
    || { kill "$ack_holder" 2>/dev/null || true; fail "held acknowledgement lock did not retain blocking semantics (rc=$rc)"; }

  kill "$ack_holder" 2>/dev/null || true
  wait "$ack_holder" 2>/dev/null || true
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$replay_out" 2> "$replay_err" \
    || fail "drain after the interrupted acknowledgement failed"
  grep "$(printf '\tsignal\t')" "$replay_out" >/dev/null \
    || fail "the held acknowledgement lock allowed a partial consume"
  ack_drain_err "$state" "$replay_err" \
    || fail "the intact wake could not be acknowledged after contention cleared"
  [ ! -s "$state/.wake-queue" ] || fail "acknowledged presentation fixture remained queued"
  pass "presentation lock waits are bounded and retriable without weakening acknowledgement atomicity"
}

test_malformed_presentation_lock_reports_acquire_failure() {
  local dir state status out err
  dir=$(make_case malformed-presentation-lock)
  state="$dir/state"
  status="$state/task.status"
  out="$dir/drain.out"
  err="$dir/drain.err"

  printf 'needs-decision [key=fixture]: malformed lock remains retriable\n' > "$status"
  append_wake "$state" signal task.status "signal: $status" \
    || fail "could not seed the malformed-lock wake"
  : > "$state/.status-presentation-lock"

  FM_STATE_OVERRIDE="$state" FM_STATUS_PRESENTATION_LOCK_TIMEOUT=1 \
    "$DRAIN" > "$out" 2> "$err" || fail "malformed-lock drain failed"
  grep -F 'wake drain: status presentation lock could not be acquired safely' "$err" >/dev/null \
    || fail "malformed presentation lock did not report an acquire failure"
  if grep -F 'STATUS PRESENTATION SKIPPED: lock remains held by live pid' "$out" >/dev/null; then
    fail "malformed presentation lock was reported as live-holder contention"
  fi
  grep "$(printf '\tsignal\t')" "$out" >/dev/null \
    || fail "malformed presentation lock dropped the durable wake row"
  pass "malformed presentation locks report acquire failure instead of contention"
}

# The owned-append ledger is wake-only: it must never withhold a captain-facing
# turn-ended annotation. An in-flight watcher classification that commits after
# this home's own close regresses the classified offset behind the owned bytes -
# exactly the state the wake scan treats as already owned - so the wake stays
# suppressed while the historical annotation must still present the line.
test_owned_growth_still_annotates_turn_ended() {
  local dir state out err status pre_close ident
  dir=$(make_case owned-historical)
  state="$dir/state"
  out="$dir/drain.out"
  err="$dir/drain.err"
  status="$state/scout.status"

  run_wake_lib() {
    FM_STATE_OVERRIDE="$state" bash -c '
      . "$1"; shift; "$@"
    ' _ "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  printf 'needs-decision [key=budget]: approve spend?\n' > "$status"
  prime_status_seen "$state" "$status" || fail "could not prime the scout seen marker"
  pre_close=$(wc -c < "$status" | tr -d '[:space:]')
  run_wake_lib fm_wake_status_append_self_announced "$state" "$status" \
    'resolved [key=budget]: answered: approved' \
    || fail "the answerer close was not self-announced"
  ident=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"; _fm_open_decisions_file_ident "$2"
  ' _ "$ROOT/bin/fm-classify-lib.sh" "$status") \
    || fail "could not read the status identity"
  run_wake_lib fm_wake_status_seen_commit "$state" "$status" "$pre_close" "$ident" \
    || fail "could not replay the stale watcher classification"
  run_wake_lib fm_wake_signal_seen_current "$state" "$status" \
    || fail "owned-only growth did not suppress the wake"

  : > "$state/scout.turn-ended"
  append_wake "$state" signal scout.turn-ended "signal: $state/scout.turn-ended" \
    || fail "turn-ended wake append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" || fail "drain failed"
  sed -E 's/ \[at=[0-9]+\]//' "$out" | grep -F 'scout.status: resolved [key=budget]: answered: approved' >/dev/null \
    || fail "owned growth hid this home's own close from the turn-ended annotation: $(cat "$out")"
  pass "owned growth suppresses the wake without hiding the turn-ended annotation"
}

# Drain-time historical annotation staleness: a turn-ended-only wake row must
# not present an already-announced status line as a new update, while a status
# file with unannounced bytes keeps its annotation and a direct status row is
# always annotated. Driven through the real drain executable.
test_historical_annotation_skips_announced_status() {
  local dir state out err
  dir=$(make_case historical-annotation)
  state="$dir/state"
  out="$dir/drain.out"
  err="$dir/drain.err"

  printf 'working: long scout still going\n' > "$state/scout.status"
  prime_status_seen "$state" "$state/scout.status" \
    || fail "could not prime the scout seen marker"
  : > "$state/scout.turn-ended"
  append_wake "$state" signal scout.turn-ended "signal: $state/scout.turn-ended" \
    || fail "turn-ended wake append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" || fail "drain failed"
  if grep -F 'scout.status: working: long scout still going' "$out" >/dev/null; then
    fail "a fully announced status line was replayed as a historical annotation"
  fi
  grep -F 'scout.turn-ended' "$out" >/dev/null \
    || fail "suppressing the stale annotation dropped the turn-ended wake row itself"
  ack_drain_err "$state" "$err" || fail "could not acknowledge the first drain"

  # Unannounced status bytes: the historical annotation is genuinely new
  # information and must stay.
  printf 'working: fresh unannounced progress\n' >> "$state/scout.status"
  : > "$state/scout.turn-ended"
  append_wake "$state" signal scout.turn-ended "signal: $state/scout.turn-ended" \
    || fail "second turn-ended wake append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" || fail "second drain failed"
  grep -F 'historical / not necessarily the triggering event: scout.status: working: fresh unannounced progress' "$out" >/dev/null \
    || fail "an unannounced status line lost its historical annotation"
  ack_drain_err "$state" "$err" || fail "could not acknowledge the second drain"

  # A direct status row is the announcement itself and is always annotated,
  # even when the seen marker already covers the file.
  printf 'done: scout finished\n' >> "$state/scout.status"
  prime_status_seen "$state" "$state/scout.status" \
    || fail "could not prime the marker for the direct-row leg"
  append_wake "$state" signal scout.status "signal: $state/scout.status" \
    || fail "direct status wake append failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" || fail "third drain failed"
  grep -F 'scout.status: done: scout finished' "$out" >/dev/null \
    || fail "a direct status row lost its annotation"
  pass "historical annotations replay nothing already announced and keep everything new"
}

test_wake_queue_prune_task() {
  local dir state queue
  dir=$(make_case prune)
  state="$dir/state"
  queue="$state/.wake-queue"

  append_wake "$state" stale "test:window-a" "stale: test:window-a"
  append_wake "$state" signal "task-a.status" "signal: $state/task-a.status"
  append_wake "$state" signal "task-a.turn-ended" "signal: $state/task-a.turn-ended"
  append_wake "$state" check "$state/task-a.check.sh" "check: $state/task-a.check.sh: merged: https://example.test/pr/1"
  append_wake "$state" stale "test:window-b" "stale: test:window-b"
  append_wake "$state" signal "task-b.status" "signal: $state/task-b.status"
  append_wake "$state" check "$state/task-b.check.sh" "check: $state/task-b.check.sh: merged: https://example.test/pr/2"

  append_wake "$state" check "merged-task-a-https://github.com/example/repo/pull/1" \
    "check: merge landed: task-a https://github.com/example/repo/pull/1"
  append_wake "$state" check "inactive-outcome:aaaa" \
    "inactive terminal outcome awaiting captain presentation: child=task-a state=done"
  append_wake "$state" check "merged-task-a-extra-https://github.com/example/repo/pull/2" \
    "check: merge landed: task-a-extra https://github.com/example/repo/pull/2"
  append_wake "$state" check "inactive-outcome:bbbb" \
    "inactive terminal outcome awaiting captain presentation: child=task-a-extra state=done"
  append_wake "$state" check "new-event" "new evidence for task-a"

  FM_STATE_OVERRIDE="$state" bash -c '. "$0/bin/fm-wake-lib.sh"; fm_wake_queue_prune_task "$1" "$2" "$3"' "$ROOT" "$state" "task-a" "test:window-a" \
    || fail "fm_wake_queue_prune_task returned non-zero"

  grep -F 'test:window-a' "$queue" >/dev/null && fail "prune left stale wake for task-a"
  grep -F 'task-a.status' "$queue" >/dev/null && fail "prune left status wake for task-a"
  grep -F 'task-a.turn-ended' "$queue" >/dev/null && fail "prune left turn-ended wake for task-a"
  grep -F 'task-a.check.sh' "$queue" >/dev/null && fail "prune left check wake for task-a"
  grep -F 'test:window-b' "$queue" >/dev/null || fail "prune removed stale wake for task-b"
  grep -F 'task-b.status' "$queue" >/dev/null || fail "prune removed status wake for task-b"
  grep -F 'task-b.check.sh' "$queue" >/dev/null || fail "prune removed check wake for task-b"

  assert_no_grep 'merged-task-a-https://' "$queue" "cleanup left a handled merge for rearm-resurface"
  assert_no_grep 'inactive-outcome:aaaa' "$queue" "cleanup left a presentation fallback for rearm-resurface"
  assert_grep 'merged-task-a-extra-https://' "$queue" "cleanup removed another task with a shared prefix"
  assert_grep 'inactive-outcome:bbbb' "$queue" "cleanup removed another task presentation"
  assert_grep 'new-event' "$queue" "cleanup removed unrelated new evidence"
  # With only an already-handled merge remaining, cleanup also leaves no
  # recovery obligation to produce a later rearm-resurface turn.
  state="$dir/rearm-state"
  mkdir -p "$state"
  append_wake "$state" check "merged-task-a-https://github.com/example/repo/pull/1" \
    "check: merge landed: task-a https://github.com/example/repo/pull/1"
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$0/bin/fm-wake-lib.sh"
    fm_wake_queue_prune_task "$1" task-a || exit 1
    fm_recovery_marker_arm_check "$1/.watcher-down" || exit 1
    [ "$FM_RECOVERY_MARKER_ACTION" = none ]
  ' "$ROOT" "$state" || fail "cleanup left a redundant rearm-resurface obligation"
  pass "fm_wake_queue_prune_task: prunes wakes for target task without touching other tasks"
}

# Scratch a drain minted under the queue lock and never removed was left by a
# drain that died mid-write; the next locked drain rotates it away.
test_drain_rotates_orphaned_scratch() {
  local dir state name
  dir=$(make_case scratch-rotation)
  state="$dir/state"
  for name in .wake-presented-rows.tmp.dead01 .wake-rows.consume.dead02 .wake-queue.retire.dead03 \
    .wake-queue.ack.dead04; do
    : > "$state/$name"
  done
  append_wake "$state" check live 'check: keep presented rows live' || fail "append_wake failed"
  : > "$state/.wake-presented-rows"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1 || fail "drain failed with orphaned scratch present"
  for name in .wake-presented-rows.tmp.dead01 .wake-rows.consume.dead02 .wake-queue.retire.dead03 \
    .wake-queue.ack.dead04; do
    [ ! -e "$state/$name" ] || fail "drain left orphaned scratch $name behind"
  done
  [ -e "$state/.wake-presented-rows" ] || fail "scratch rotation removed the live presented rows record"
  pass "drain rotates scratch files an interrupted drain left under the queue lock"
}

# --- secondmate endpoint liveness tick ---------------------------------------
# bin/fm-watch.sh's secondmate_liveness_tick drives the shared
# bin/fm-secondmate-liveness-lib.sh probe+relaunch machinery during ordinary
# supervision: only a positively dead or missing recorded endpoint relaunches
# (through the same guarded fm-spawn.sh --secondmate path the session-start
# sweep uses), every relaunch emits exactly one `check` wake plus a durable
# ledger line, inconclusive verdicts are triage-only, an unreachable remote
# route is preserved, and the attempt bound parks a mate that keeps dying.

# make_secondmate_liveness_case <name>: a watcher case dir carrying one local
# secondmate whose tmux fixture answers the backend's agent-state probe AND the
# guarded spawn's window lifecycle (kill-window, a window id from new-window).
# FM_FAKE_TMUX_CURRENT_COMMAND selects the pane's foreground command per leg;
# FM_FAKE_WINDOW_GONE=1 makes the session inventory omit fm-sm1 (missing);
# after a logged new-window the probe reads alive, matching a real respawn.
# Retired liveness receipts never authorize endpoint control or a relaunch.
# These are custody checks over historical inputs, including malformed and
# unwritable receipts, rather than a restoration of the removed controller.
test_retired_liveness_records_do_not_authorize_runtime_control() {
  local scenario dir state sub out before after current
  for scenario in dead missing busy held-lock ledger malformed-ledger readonly-ledger; do
    dir=$(make_case "retired-liveness-$scenario"); state="$dir/state"; sub="$dir/legacy-home"
    mkdir -p "$sub/state" "$sub/data"
    printf 'mate\n' > "$sub/.fm-secondmate-home"
    printf 'private charter\n' > "$sub/data/charter.md"
    printf 'window=firstmate:fm-mate\nkind=secondmate\nharness=claude\nbackend=tmux\nhome=%s\n' "$sub" > "$state/mate.meta"
    printf 'historical cadence receipt\n' > "$state/.secondmate-liveness-tick"
    printf '{"count":2,"last_attempt":1}\n' > "$state/.secondmate-relaunch-mate"
    current=codex
    case "$scenario" in
      dead) current=zsh ;;
      missing) printf 'window=missing:fm-mate\nkind=secondmate\nhome=%s\n' "$sub" > "$state/mate.meta" ;;
      busy) printf 'working: historical progress\n' > "$state/mate.status"; prime_status_seen "$state" "$state/mate.status" ;;
      held-lock) mkdir "$state/.secondmate-liveness-mate.lock"; printf '%s\n' $$ > "$state/.secondmate-liveness-mate.lock/pid" ;;
      malformed-ledger) printf 'historical invalid receipt\n' > "$state/.secondmate-relaunch-mate" ;;
      readonly-ledger) chmod 444 "$state/.secondmate-relaunch-mate" ;;
    esac
    before=$(cat "$state/mate.meta" "$state/.secondmate-liveness-tick" "$state/.secondmate-relaunch-mate" "$sub/data/charter.md")
    cp "$dir/fakebin/tmux" "$dir/fakebin/tmux-read"
    cat > "$dir/fakebin/tmux" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *send-keys*|*kill-window*|*new-window*) printf '%s\n' "$*" >> "${FM_RETIRED_CONTROL_LOG:?}"; exit 99 ;;
esac
exec "$(dirname "$0")/tmux-read" "$@"
SH
    cat > "$dir/fakebin/ssh" <<'SH'
#!/usr/bin/env bash
printf called >> "${FM_RETIRED_CONTROL_LOG:?}"
exit 99
SH
    chmod +x "$dir/fakebin/tmux" "$dir/fakebin/ssh"
    : > "$dir/watch.out"
    PATH="$dir/fakebin:$PATH" FM_HOME="$dir" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$state" \
      FM_RETIRED_CONTROL_LOG="$dir/control.log" FM_FAKE_TMUX_WINDOW=firstmate:fm-mate FM_FAKE_TMUX_CURRENT_COMMAND="$current" \
      FM_SECONDMATE_LIVENESS_SECS=1 FM_POLL=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 \
      "$WATCH" > "$dir/watch.out" 2>&1 &
    local watch_pid=$! i=0
    while [ "$i" -lt 100 ] && [ ! -f "$state/.last-watcher-beat" ] && kill -0 "$watch_pid" 2>/dev/null; do
      sleep 0.05
      i=$((i + 1))
    done
    kill "$watch_pid" 2>/dev/null || true
    wait "$watch_pid" 2>/dev/null || true
    out=$(cat "$dir/watch.out")
    [ -f "$state/.last-watcher-beat" ] || fail "retired liveness $scenario did not complete a poll: $out"
    after=$(cat "$state/mate.meta" "$state/.secondmate-liveness-tick" "$state/.secondmate-relaunch-mate" "$sub/data/charter.md")
    assert_equals "$before" "$after" "retired liveness $scenario changed private custody records"
    [ ! -s "$dir/control.log" ] || fail "retired liveness $scenario controlled an endpoint"
    assert_no_grep 'auto-relaunch' "$state/.wake-queue" "retired liveness $scenario published a relaunch outcome"
  done
  pass "retired endpoint liveness inputs preserve custody and authorize no runtime control across seven states"
}


test_self_held_lock_reclaims_instead_of_deadlocking
test_subshell_lock_ownership_without_bashpid
test_bounded_lock_handoff_after_contention
test_live_presentation_holder_is_deadlined_without_weakening_ack
test_malformed_presentation_lock_reports_acquire_failure
test_self_announced_append_guards
test_separate_self_announced_answers_after_fold_are_owned
test_unreadable_status_is_not_owned
test_folded_worker_resolved_is_not_owned_lag
test_owned_growth_still_annotates_turn_ended
test_historical_annotation_skips_announced_status
test_concurrent_append_and_drain
test_signal_catchup_without_running_watcher
test_stale_enqueue_before_suppressor
test_not_working_stale_enqueue_before_suppressor
test_check_output_is_queued
test_atomic_double_drain
test_drain_dedupes_obvious_duplicates
test_retired_foreign_queues_are_preserved_without_supervision
test_drain_asserts_watcher_liveness
test_structural_signal_enrichment_preserves_raw_rows
test_enrichment_preserves_all_unread_lines_and_status_file_failures
test_slow_annotation_does_not_block_append_and_deleted_file_fails_open
test_uncountable_queue_still_raises_the_pending_alarm
test_unconsumable_rows_are_retired_instead_of_wedging_the_queue
test_main_ack_leaves_a_row_that_arrived_after_its_drain_unclaimed
test_wake_publish_requires_atomic_recovery_evidence
test_recovery_mint_and_delivery_log_avoid_sibling_subst
test_legacy_generationless_wake_is_adopted
test_handover_restore_undoes_only_its_own_stop
test_stale_recovery_generation_cannot_touch_a_newer_episode
test_stale_ack_that_consumes_nothing_names_the_current_wake
test_recovery_ack_failure_is_reported
test_interruption_before_and_after_raw_commit
test_wake_queue_prune_task
test_drain_rotates_orphaned_scratch
test_retired_liveness_records_do_not_authorize_runtime_control
