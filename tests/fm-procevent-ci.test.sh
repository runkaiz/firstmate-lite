#!/usr/bin/env bash
# Deterministic CI-only handoff tests: no live forge, daemon or model calls.
set -eu
# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"
LAB=$(fm_test_tmproot fm-procevent-ci)
cleanup_ci_test() {
  local test_state
  for test_state in "$LAB/home/state" "${state:-$LAB/unused-state}"; do
    if [ -f "$test_state/procevent/ci-run1.source" ]; then
      FM_STATE_OVERRIDE="$test_state" "$ROOT/bin/fm-procevent.sh" retire ci-run1 >/dev/null 2>&1 || true
    fi
  done
  fm_test_cleanup
}
trap cleanup_ci_test EXIT
mkdir -p "$LAB/fakebin" "$LAB/wt" "$LAB/home/state" "$LAB/home/config"
fm_git_identity ci-test ci-test@example.invalid
git -C "$LAB/wt" init -q
git -C "$LAB/wt" checkout -q -b fm/ci
git -C "$LAB/wt" commit -qm init --allow-empty
export CI_TEST_HEAD
CI_TEST_HEAD=$(git -C "$LAB/wt" rev-parse HEAD)
export CI_TEST_LAB=$LAB
export PATH="$LAB/fakebin:$PATH"
export FM_HOME="$LAB/home" FM_ROOT_OVERRIDE="$ROOT" FM_STATE_OVERRIDE="$LAB/home/state"
export FM_PROCEVENT_CLAIM_ROOT="$LAB/claims"
export CI_SCENARIO=pending CI_AFTER=5
printf 'kind=ship\nmode=no-mistakes\nworktree=%s\n' "$LAB/wt" > "$FM_STATE_OVERRIDE/task.meta"
chmod 600 "$FM_STATE_OVERRIDE/task.meta"
cat > "$LAB/fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
set -eu
count=0
[ ! -f "$CI_TEST_LAB/drives" ] || read -r count < "$CI_TEST_LAB/drives"
case "$CI_SCENARIO" in
  late-revalidate|late-head-change)
    if [ "$count" -gt 24 ]; then CI_TEST_HEAD=1111111111111111111111111111111111111111; fi
    ;;
esac
if [ "$*" = 'axi status' ]; then
  run=RUN1 branch=fm/ci state=running ci=running review=completed
  case "$CI_SCENARIO" in
    other-run) run=RUN2 ;;
    other-branch) branch=fm/other ;;
    revalidate) if [ "$count" -gt 0 ] && [ "$count" -lt 3 ]; then review=running; ci=pending; fi ;;
    late-revalidate) if [ "$count" -ge 23 ] && [ "$count" -le 24 ]; then review=running; ci=pending; fi ;;
    repairing) state=fixing ;;
    missing-required) : ;;
    changed-head|post-return-rebase) if [ "$count" -gt 0 ]; then CI_TEST_HEAD=1111111111111111111111111111111111111111; fi ;;
    broken) exit 1 ;;
    # v1.108.0 terminal statuses: the run already ended on green checks.
    released) state=checks_passed; ci=completed ;;
    handed) state=handed_off; ci=cancelled ;;
  esac
  printf 'run:\n  id: %s\n  branch: %s\n  status: %s\n  head_sha: %s\n  pr: https://github.com/example/repo/pull/1\n' "$run" "$branch" "$state" "$CI_TEST_HEAD"
  printf '  steps[9]{step,status,findings,duration_ms}:\n'
  for step in intent rebase review test document lint push pr ci; do
    status=completed
    [ "$step" != ci ] || status=$ci
    [ "$step" != review ] || status=$review
    printf '    %s,%s,0,0\n' "$step" "$status"
  done
  case "$CI_SCENARIO" in
    released) printf 'outcome: checks-passed\n' ;;
    handed) printf 'outcome: handed-off\n' ;;
    rewritten) printf 'branch_sync:\n  next_action:\n    code: recover_remote_rewritten\n' ;;
    rewritten-after)
      if [ "$count" -gt 0 ]; then printf 'branch_sync:\n  next_action:\n    code: recover_remote_rewritten\n'; fi ;;
  esac
  exit 0
fi
if [ "$*" = 'axi run --wait 1s' ]; then
  drive_identity() {
    local pr=https://github.com/example/repo/pull/1
    [ "$CI_SCENARIO" != wrong-pr ] || pr=https://github.com/example/repo/pull/2
    printf 'run:\n  id: RUN1\n  branch: fm/ci\n  status: running\n  head_sha: %s\n  pr: %s\n' "$CI_TEST_HEAD" "$pr"
  }
  count=$((count+1)); printf '%s\n' "$count" > "$CI_TEST_LAB/drives"
  if [ "$CI_SCENARIO" = hold ]; then
    if [ -f "$CI_TEST_LAB/release" ]; then drive_identity; printf 'outcome: checks-passed\n'; else printf 'run:\n  status: running\n'; fi
    exit 0
  fi
  if [ "$count" -lt "$CI_AFTER" ]; then
    # Version-matched emitAxiWaitElapsed contract, including its nonzero exit.
    printf 'error: wait of 1s elapsed while driving the run\nhelp[1]:\n  This bounded hold ended; it is not a pipeline failure and does not mean the daemon is dead.\n'
    exit 1
  fi
  case "$CI_SCENARIO" in
    stderr-progress) printf 'run: running\n  intent: completed\n  pr: completed\n  ci: running\n' >&2 ;;
    stderr-error) printf 'daemon socket refused on stderr\n' >&2; exit 1 ;;
  esac
  case "$CI_SCENARIO" in error|near-elapsed) ;; *) drive_identity ;; esac
  case "$CI_SCENARIO" in
    gate|revalidate) printf 'gate: ci\nfindings[1]{id,severity,file,line,action,description}:\n  c1,error,file,1,ask-user,CI failed; approval required\n' ;;
    failed) printf 'outcome: failed\nerror: checks failed\n'; exit 1 ;;
    error) printf 'error: daemon socket refused\n'; exit 1 ;;
    near-elapsed) printf 'error: wait of 1s elapsed while driving the run; daemon unconfirmed\n'; exit 1 ;;
    skips) printf 'outcome: passed-with-skips\n' ;;
    # `axi handoff` ended the monitor under the attached drive (v1.108.0).
    handoff|stale-handoff) printf 'handed_off: true\noutcome: handed-off\n' ;;
    rewritten-drive) printf 'outcome: handed-off\nbranch_sync:\n  next_action:\n    code: recover_remote_rewritten\n' ;;
    missing-required) printf 'gate: ci\nerror: required check has not reported\n' ;;
    *) printf 'outcome: checks-passed\n' ;;
  esac
  exit 0
fi
printf 'unexpected no-mistakes command: %s\n' "$*" >&2
exit 99
SH
cat > "$LAB/fakebin/gh" <<'SH'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$CI_TEST_LAB/forge-calls"
if [ "$*" = 'pr view https://github.com/example/repo/pull/1 --json statusCheckRollup --jq .statusCheckRollup | length' ]; then
  [ -n "${CI_CHECKS:-}" ] || exit 1
  read -r count < "$CI_TEST_LAB/drives"
  case "$CI_SCENARIO" in
    checks-disappear) if [ "$count" -gt 20 ]; then CI_CHECKS=0; fi ;;
    late-revalidate|late-head-change) if [ "$count" -gt 24 ]; then CI_CHECKS=0; fi ;;
  esac
  printf '%s\n' "$CI_CHECKS"
  exit 0
fi
[ "$*" = 'pr view https://github.com/example/repo/pull/1 --json url,headRefOid --jq [.url,.headRefOid] | @tsv' ] || exit 99
head=$CI_TEST_HEAD
case "$CI_SCENARIO" in
  stale-green|stale-handoff|post-return-rebase) head=1111111111111111111111111111111111111111 ;;
  late-revalidate|late-head-change)
    read -r count < "$CI_TEST_LAB/drives"
    if [ "$count" -gt 24 ]; then head=1111111111111111111111111111111111111111; fi
    ;;
esac
printf 'https://github.com/example/repo/pull/1\t%s\n' "$head"
SH
cat > "$LAB/fakebin/sleep" <<'SH'
#!/usr/bin/env bash
set -eu
if [ "$1" = 30 ]; then
  clock=0
  [ ! -f "$CI_TEST_LAB/clock" ] || read -r clock < "$CI_TEST_LAB/clock"
  printf '%s\n' "$((clock+30))" > "$CI_TEST_LAB/clock"
  if [ "$CI_SCENARIO" = hold ]; then /bin/sleep .05; fi
  exit 0
fi
exec /bin/sleep "$@"
SH
# Any accidental model/backend dispatch in this exercised path is observable.
for model in codex pi claude herdr; do
  cat > "$LAB/fakebin/$model" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$0 $*" >> "$CI_TEST_LAB/model-dispatches"
exit 99
SH
done
chmod +x "$LAB/fakebin/"*
ADAPTER="$ROOT/bin/fm-procevent-ci.sh"
PR=https://github.com/example/repo/pull/1
poll() { "$ADAPTER" poll task "$LAB/wt" RUN1 fm/ci "$PR"; }
reset_counts() { rm -f "$LAB/drives" "$LAB/clock" "$LAB/forge-calls"; }
check() { local name=$1; shift; if ! "$@"; then printf 'FAIL: %s\n' "$name" >&2; exit 1; fi; printf 'PASS: %s\n' "$name"; }
contains() { [[ "$1" == *"$2"* ]]; }
not_waiting() { ! fm_procevent_ci_waiting "$@"; }
line_count() { wc -l < "$1" | tr -d ' '; }
not_grep() { ! grep -q "$1" "$2"; }

out=$(poll)
check 'four unchanged pending holds consumed in one shell before action' test "$(cat "$LAB/drives")" = 5
check 'controlled clock advances without real CI wait' test "$(cat "$LAB/clock")" = 120
check 'zero worker/supervisor model dispatches during pending holds' test ! -e "$LAB/model-dispatches"
check 'only pipeline drive supplies green evidence' contains "$out" "outcome: checks-passed"
check 'forge verification only at actionable green return' test "$(line_count "$LAB/forge-calls")" = 1

reset_counts; export CI_SCENARIO=stderr-progress CI_AFTER=1
poll > "$LAB/stderr-progress.result"
check 'stderr progress cannot shadow the structured PR identity' test "$("$ADAPTER" classify "$LAB/stderr-progress.result")" = action
check 'noisy green return preserves the pipeline outcome' grep -Fxq 'outcome: checks-passed' "$LAB/stderr-progress.result"
check 'noisy green return verifies the forge head once' test "$(line_count "$LAB/forge-calls")" = 1

reset_counts; export CI_SCENARIO=stderr-error
poll > "$LAB/stderr-error.result"
check 'stderr-only drive failure remains a monitoring error' test "$("$ADAPTER" classify "$LAB/stderr-error.result")" = monitor-error
check 'stderr-only failure retains its diagnostic' grep -Fxq 'daemon socket refused on stderr' "$LAB/stderr-error.result"

reset_counts; export CI_SCENARIO=wrong-pr
out=$(poll)
check 'wrong PR in structured stdout remains a monitoring error' contains "$out" 'ci_wait: monitor-error'
check 'wrong structured PR is rejected before the forge head check' test ! -e "$LAB/forge-calls"

for scenario in gate failed error near-elapsed stale-green skips revalidate other-run other-branch broken missing-required changed-head post-return-rebase rewritten rewritten-after rewritten-drive; do
  reset_counts; export CI_SCENARIO=$scenario CI_AFTER=1
  [ "$scenario" != revalidate ] || export CI_AFTER=3
  out=$(poll)
  case "$scenario" in
    gate) check 'approval finding preserved verbatim' contains "$out" "ask-user,CI failed; approval required" ;;
    failed) check 'failure retained rather than hidden by wait' contains "$out" "outcome: failed" ;;
    error|near-elapsed|other-run|other-branch|broken) check "$scenario stops safely" contains "$out" "ci_wait: monitor-error" ;;
    stale-green) check 'new forge head cannot inherit stale green' contains "$out" "ci_wait: head-changed" ;;
    skips) check 'skipped CI remains explicit, never clean green' contains "$out" "outcome: passed-with-skips" ;;
    revalidate)
      check 'pipeline rebase/revalidation waits without worker observation turns' test "$(cat "$LAB/drives")" = 3
      check 'revalidation gate returns to original driver' contains "$out" 'gate: ci'
      ;;
    missing-required) check 'missing required checks remain visible through pipeline gate' contains "$out" "required check has not reported" ;;
    post-return-rebase) check 'matching new status and forge heads cannot launder an older drive green' contains "$out" 'ci_wait: head-changed' ;;
    changed-head) check 'pipeline head changes cannot inherit a prior forge head green' contains "$out" "ci_wait: head-changed" ;;
    rewritten*)
      check "$scenario prevents a green CI handoff" contains "$out" 'ci_wait: head-changed'
      check "$scenario preserves the recovery action" contains "$out" 'recover_remote_rewritten' ;;
  esac
done

# no-mistakes v1.108.0: a handed-off drive return is a green return and gets the
# same forge-head binding; a run that already ended as checks_passed or
# handed_off is returned to its driver without another drive.
reset_counts; export CI_SCENARIO=handoff CI_AFTER=1
out=$(poll)
check 'handed-off drive return reaches the original driver' contains "$out" 'ci_wait: action'
check 'handed-off drive return keeps the pipeline outcome' contains "$out" 'outcome: handed-off'
check 'handed-off drive return verifies the forge head once' test "$(line_count "$LAB/forge-calls")" = 1
reset_counts; export CI_SCENARIO=stale-handoff CI_AFTER=1
out=$(poll)
check 'new forge head cannot inherit a handed-off return' contains "$out" 'ci_wait: head-changed'
for scenario in released handed; do
  reset_counts; export CI_SCENARIO=$scenario CI_AFTER=1
  out=$(poll)
  check "$scenario run returns to its driver" contains "$out" 'ci_wait: action'
  check "$scenario run is not driven again" test ! -e "$LAB/drives"
  case "$scenario" in
    released) check 'released run evidence keeps its outcome' contains "$out" 'outcome: checks-passed' ;;
    handed) check 'handed-off run evidence keeps its outcome' contains "$out" 'outcome: handed-off' ;;
  esac
done

# Bounded zero-check surfacing: one wake with the PR URL at the bound, while only
# the pipeline's own later return can still supply a result.
queue=$FM_STATE_OVERRIDE/.wake-queue
rollup_calls() { touch "$LAB/forge-calls"; grep -c statusCheckRollup "$LAB/forge-calls" || true; }
reset_counts; rm -f "$queue"; export CI_SCENARIO=pending CI_AFTER=20 CI_CHECKS=0
out=$(poll)
check 'zero checks stay quiet before the bound' test ! -s "$queue"
check 'no forge read before the bound' test "$(rollup_calls)" = 0
reset_counts; export CI_AFTER=26
out=$(poll)
check 'zero checks surface at ten minutes of holds' test "$(line_count "$queue")" = 1
check 'bound is at least ten minutes on the hold clock' test "$(cat "$LAB/clock")" -ge 600
check 'wake carries the PR URL' grep -q "ci-no-checks:RUN1.*pr=$PR" "$queue"
check 'wake says zero checks are not green' grep -q 'zero checks are not green' "$queue"
check 'zero checks are read once then the wait keeps holding' test "$(rollup_calls)" = 1
check 'wait kept driving to the real pipeline outcome' test "$(cat "$LAB/drives")" = 26
check 'surfacing never reads a merge or writes to the PR' test "$(grep -vc '^pr view ' "$LAB/forge-calls")" = 0
reset_counts; rm -f "$queue"; export CI_CHECKS=2
out=$(poll)
check 'registered checks never surface' test ! -s "$queue"
check 'registered checks keep zero-check detection active' test "$(rollup_calls)" = 6
reset_counts; export CI_SCENARIO=checks-disappear
out=$(poll)
check 'checks disappearing after a positive read surface once' test "$(line_count "$queue")" = 1
for scenario in late-revalidate late-head-change; do
  for initial_checks in 2 0; do
    reset_counts; rm -f "$queue"; export CI_SCENARIO=$scenario CI_AFTER=48 CI_CHECKS=$initial_checks
    out=$(poll)
    if [ "$initial_checks" = 2 ]; then expected_wakes=1; else expected_wakes=2; fi
    check "$scenario allows one zero-check wake per CI round" test "$(line_count "$queue")" = "$expected_wakes"
    check "$scenario gives each CI round its own notice key" test "$(cut -f4 "$queue" | sort -u | wc -l | tr -d ' ')" = "$expected_wakes"
    check "$scenario keeps driving to the real pipeline outcome" contains "$out" 'outcome: checks-passed'
  done
done
reset_counts; rm -f "$queue"; export CI_SCENARIO=late-head-change CI_AFTER=44 CI_CHECKS=2
out=$(poll)
check 'a new head waits the full zero-check bound' test ! -s "$queue"
check 'a new head does not query checks before its bound' test "$(rollup_calls)" = 5
reset_counts; rm -f "$queue"; export CI_SCENARIO=pending CI_AFTER=26 CI_CHECKS=
out=$(poll)
check 'unreadable forge does not count as zero checks' test ! -s "$queue"
check 'unreadable forge retries on later holds' test "$(rollup_calls)" -gt 1
# 21 holds would pass the bound, but the first two are outside CI and restart it.
reset_counts; export CI_SCENARIO=revalidate CI_AFTER=22 CI_CHECKS=0
out=$(poll)
check 'pipeline repair restarts the zero-check bound' test ! -s "$queue"
check 'no forge read before the restarted bound' test "$(rollup_calls)" = 0
rm -f "$queue"; unset CI_CHECKS
# Recovery through the real runner after a delegated listener is killed.
reset_counts; export CI_SCENARIO=hold CI_AFTER=1
# shellcheck source=/dev/null
. "$ROOT/bin/fm-pr-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-procevent-lib.sh"
"$ADAPTER" arm task > "$LAB/recovery-arm.out"
for ((i=0; i<200; i++)); do [ -s "$LAB/drives" ] && break; /bin/sleep .05; done
check 'delegated listener drove the run before it died' test -s "$LAB/drives"
check 'live pending listener emits no wakes' test ! -s "$queue"
claim="$FM_PROCEVENT_CLAIM_ROOT/ci-run1.claim"
runner=$(cat "$FM_STATE_OVERRIDE/procevent/ci-run1.runner")
case "$runner" in ''|*[!0-9]*) exit 1 ;; esac
check 'fixture runner leads its isolated process group' test "$(ps -o pgid= -p "$runner" | tr -d '[:space:]')" = "$runner"
kill -KILL "-$runner"
for ((i=0; i<200; i++)); do kill -0 "-$runner" 2>/dev/null || break; /bin/sleep .05; done
check 'fixture listener group is gone' test "$i" -lt 200
check 'dead listener left the delegated wait registered' fm_procevent_ci_waiting "$FM_STATE_OVERRIDE" task "$ROOT"
# Model an unreadable claim after the interruption. Even with the worker
# parked, reconcile must preserve ownership until it can prove a restart safe.
cp "$claim" "$LAB/saved-claim"
printf 'incomplete claim\n' > "$claim"
out=$("$ROOT/bin/fm-procevent.sh" reconcile)
check 'uncertain ownership refuses to restart' contains "$out" 'started=0 stopped=0 uncertain=1'
check 'uncertain listener queues a stranded wake' grep -q 'procevent:ci-run1:stranded:.*cannot verify its listener' "$queue"
"$ROOT/bin/fm-procevent.sh" reconcile >/dev/null
check 'repeated reconciliation reports the strand once' test "$(line_count "$queue")" = 1
check 'uncertain claim is preserved' grep -Fxq 'incomplete claim' "$claim"
check 'dead listener did not leave a captured result' test ! -d "$FM_STATE_OVERRIDE/procevent-inbox"
mv "$LAB/saved-claim" "$claim"
out=$("$ROOT/bin/fm-procevent.sh" reconcile)
check 'reconcile restarts the wait once ownership is known dead' contains "$out" 'started=1'
check 'listener recovery dispatches no models' test ! -e "$LAB/model-dispatches"
# The poll is blocked on a fixture clock event; advance it once into green.
touch "$LAB/release"
# Publication precedes retirement; wait for both before acknowledging and
# reconciling the completed listener, with a bounded fixture-only deadline.
for ((i=0; i<200; i++)); do
  results=("$FM_STATE_OVERRIDE/procevent-inbox/ci-run1."*.result)
  [ -f "${results[0]}" ] && [ "$(line_count "$queue")" -eq 2 ] \
    && not_waiting "$FM_STATE_OVERRIDE" task "$ROOT" && break
  /bin/sleep .05
done
check 'action captured durably and queued' test -f "${results[0]}"
check 'one actionable transition adds one queued wake' test "$(line_count "$queue")" = 2
result_file=${results[0]}
check 'capture classified by owning adapter' test "$("$ADAPTER" classify "$result_file")" = action
seq=${result_file##*/ci-run1.}; seq=${seq%.result}
"$ROOT/bin/fm-procevent.sh" handled ci-run1 "$seq" >/dev/null
before=$(wc -l < "$FM_STATE_OVERRIDE/.wake-queue" | tr -d ' ')
"$ROOT/bin/fm-procevent.sh" reconcile >/dev/null
check 'handled action not reannounced after reconcile/restart' test "$(line_count "$FM_STATE_OVERRIDE/.wake-queue")" = "$before"
check 'terminal wait retires so it cannot wake completed worker again' not_waiting "$FM_STATE_OVERRIDE" task "$ROOT"
check 'entire exercised monitor path dispatches zero models' test ! -e "$LAB/model-dispatches"
# The surfaced wake reaches this home's queue through the real runner while the
# registered wait keeps ownership, and only the pipeline's return ends it.
reset_counts; rm -f "$LAB/release" "$queue"; export CI_SCENARIO=hold CI_CHECKS=0
"$ROOT/bin/fm-procevent.sh" register ci ci-run1 -- "$ADAPTER" poll task "$LAB/wt" RUN1 fm/ci "$PR" >/dev/null
"$ROOT/bin/fm-procevent.sh" ensure-listening ci-run1 >/dev/null
for ((i=0; i<400; i++)); do [ -s "$queue" ] && break; /bin/sleep .05; done
check 'runner-hosted wait surfaces zero checks' grep -q "ci-no-checks:RUN1.*pr=$PR" "$queue"
check 'surfacing keeps the wait registered' fm_procevent_ci_waiting "$FM_STATE_OVERRIDE" task "$ROOT"
"$ROOT/bin/fm-procevent.sh" retire ci-run1 >/dev/null
rm -f "$queue"; unset CI_CHECKS
# Public handoff verifies eligibility and exclusive ownership before parking.
reset_counts; rm -f "$LAB/release"
export CI_SCENARIO=repairing
if "$ADAPTER" arm task > "$LAB/arm.out" 2>&1; then exit 1; fi
check 'public arm refuses repair without registering a wait' test ! -e "$FM_STATE_OVERRIDE/procevent/ci-run1.source"
export CI_SCENARIO=hold
: > "$FM_STATE_OVERRIDE/task.check.sh"
if "$ADAPTER" arm task > "$LAB/arm.out" 2>&1; then exit 1; fi
check 'public arm refuses a duplicate PR monitor' test ! -e "$FM_STATE_OVERRIDE/procevent/ci-run1.source"
rm "$FM_STATE_OVERRIDE/task.check.sh"
"$ADAPTER" arm task > "$LAB/arm.out"
check 'public arm confirms durable CI listener' fm_procevent_ci_waiting "$FM_STATE_OVERRIDE" task "$ROOT"
check 'public arm prints the PR URL for the wait status' grep -Fq "pr=$PR" "$LAB/arm.out"
if "$ADAPTER" arm task > "$LAB/duplicate.out" 2>&1; then exit 1; fi
check 'repeated handoff cannot replace existing owner' grep -q "already registered" "$LAB/duplicate.out"
if "$ROOT/bin/fm-pr-check.sh" task "$PR" > "$LAB/merge.out" 2>&1; then exit 1; fi
check 'merge monitor refuses overlapping CI custody' grep -q "delegated CI wait" "$LAB/merge.out"
"$ROOT/bin/fm-procevent.sh" retire ci-run1 >/dev/null
if FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS=invalid "$ADAPTER" arm task > "$LAB/failed-arm.out" 2>&1; then exit 1; fi
check 'unconfirmed handoff retires its registration before driver resumes' test ! -e "$FM_STATE_OVERRIDE/procevent/ci-run1.source"
check 'failed confirmation explicitly returns drive ownership' grep -q 'registration retired, retain drive ownership' "$LAB/failed-arm.out"
# Exercise the real watcher stale path with a live registered wait. The task
# pane is deliberately idle and its declared pause is overdue; without the
# registration the same fixture must surface, making silence non-vacuous.
TMP_ROOT="$LAB/watch-cases"
case_dir=$(make_case ci-watch)
state="$case_dir/state"
export FM_STATE_OVERRIDE=$state
fm_test_write_herdr_meta "$state/task.meta" task kind=ship mode=no-mistakes harness=grok "worktree=$LAB/wt"
fm_test_fake_herdr "$case_dir/fakebin"
fm_test_herdr_seed "$case_dir/fakebin" task grok
chmod 600 "$state/task.meta"
printf 'paused: CI wait delegated\n' > "$state/task.status"
prime_status_seen "$state" "$state/task.status"
printf 'idle prompt\n' > "$case_dir/pane"
PATH="$case_dir/fakebin:$PATH" "$ADAPTER" arm task > "$case_dir/arm.out"
PATH="$case_dir/fakebin:$PATH" FM_FAKE_HERDR_SCREEN="$case_dir/pane" \
  FM_FAKE_HERDR_LOG="$case_dir/herdr.log" \
  FM_FAKE_CREW_STATE='state: paused · source: status-log · CI wait delegated' \
  FM_CREW_STATE_BIN="$case_dir/fakebin/fm-crew-state.sh" \
  FM_WATCH_HANDLING_SUCCESSOR=1 FM_PAUSE_RESURFACE_SECS=1 \
  FM_POLL=1 FM_SIGNAL_GRACE=0 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=1 \
  "$ROOT/bin/fm-watch.sh" > "$case_dir/watch.out" 2>&1 &
watch_pid=$!
# Observe three whole poll cycles using the beacon's actual updates.
file_mtime() {
  if [ "$(uname)" = Darwin ]; then stat -f %m "$1" 2>/dev/null || true
  else stat -c %Y "$1" 2>/dev/null || true; fi
}
beacon_cycles() {
  local last=none current i
  cycles=0
  for ((i=0; i<200; i++)); do
    current=$(file_mtime "$state/.last-watcher-beat")
    if [ -n "$current" ] && [ "$current" != "$last" ]; then cycles=$((cycles+1)); last=$current; fi
    [ "$cycles" -ge 4 ] && break
    /bin/sleep .05
  done
}
beacon_cycles
check 'real watcher completes repeated pending cycles' test "$cycles" -ge 4
check 'unchanged CI produces zero pane-review/heartbeat dispatch events' test ! -s "$state/.wake-queue"
check 'CI-owned task is never pane-read for stale review' not_grep 'pane read' "$case_dir/herdr.log"
"$ROOT/bin/fm-procevent.sh" retire ci-run1 >/dev/null
# Losing the durable owner restores the ordinary safety backstop.
wait_for_exit "$watch_pid" 100 || { kill "$watch_pid" 2>/dev/null || true; exit 1; }
check 'without CI ownership same idle worker becomes actionable' grep -q 'stale:' "$case_dir/watch.out"
# Delivery of the zero-check notice, not just its queue row: a real poll queues
# it and a real handling-successor watcher, which skips generic recovery, wakes
# firstmate once for that key.
case_dir=$(make_case ci-no-checks-delivery)
state="$case_dir/state"
export FM_STATE_OVERRIDE=$state
reset_counts; export CI_SCENARIO=pending CI_AFTER=26 CI_CHECKS=0
out=$(poll)
unset CI_CHECKS
successor_watch() {
  PATH="$case_dir/fakebin:$PATH" FM_WATCH_HANDLING_SUCCESSOR=1 \
    FM_POLL=1 FM_SIGNAL_GRACE=0 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    "$ROOT/bin/fm-watch.sh" > "$1" 2>&1 &
  watch_pid=$!
}
successor_watch "$case_dir/wake.out"
wait_for_exit "$watch_pid" 100 || { printf 'FAIL: zero-check notice never woke the successor watcher\n' >&2; cat "$case_dir/wake.out" >&2; exit 1; }
check 'successor watcher emits the zero-check wake' grep -Fq 'check: no-mistakes CI wait has zero registered checks: ci-no-checks:RUN1' "$case_dir/wake.out"
"$ROOT/bin/fm-wake-drain.sh" > "$case_dir/drain.out" 2> "$case_dir/drain.err" || true
check 'the drain following the wake presents the PR URL' grep -q "ci-no-checks:RUN1.*pr=$PR" "$case_dir/drain.out"
check 'a notice with no captured result names no handled command' not_grep PROCEVENT_HANDLED_REQUIRED "$case_dir/drain.err"
successor_watch "$case_dir/repeat.out"
beacon_cycles
check 'a later successor keeps polling on the already-surfaced key' kill -0 "$watch_pid"
kill "$watch_pid"; wait "$watch_pid" 2>/dev/null || true
check 'a surfaced key is not delivered twice' not_grep ci-no-checks "$case_dir/repeat.out"
# A later CI repair round in the same run wakes firstmate again with a fresh
# notice, while the already-delivered first round stays quiet.
reset_counts; export CI_SCENARIO=pending CI_AFTER=26 CI_CHECKS=0
out=$(CI_TEST_HEAD=1111111111111111111111111111111111111111 poll)
unset CI_CHECKS
successor_watch "$case_dir/round2.out"
wait_for_exit "$watch_pid" 100 || { printf 'FAIL: a later round notice never woke the successor watcher\n' >&2; cat "$case_dir/round2.out" >&2; exit 1; }
check 'a restarted listener in a later CI round delivers a fresh zero-check notice' grep -Fq 'ci-no-checks:RUN1:1111111111111111111111111111111111111111' "$case_dir/round2.out"
check 'the later round does not redeliver the first round' not_grep "ci-no-checks:RUN1:$CI_TEST_HEAD" "$case_dir/round2.out"
# Execute the handoff command emitted to a worker, rather than only looking
# for prose. Both config postures use the same supported command.
for posture in ordinary wait-no-turns; do
  genhome="$LAB/generated-$posture"
  mkdir -p "$genhome/state" "$genhome/config"
  [ "$posture" != wait-no-turns ] || touch "$genhome/config/wait-no-turns"
  mkdir -p "$genhome/data/task"
  FM_HOME="$genhome" STATE="$genhome/state" \
    bash -c '. "$1/bin/fm-dod-lib.sh" && fm_nm_write_recovery "$2" task' _ "$ROOT" "$genhome/data/task"
  cp "$LAB/home/state/task.meta" "$genhome/state/task.meta"
  # shellcheck disable=SC2016 # Extract the literal backtick-delimited command from the generated interface.
  command=$(sed -n 's/^Then do not reattach; delegate the next drive return using `\(.*\)`\.$/\1/p' "$genhome/data/task/pipeline-recovery.md")
  check 'generated handoff command is present in either wait configuration' test -n "$command"
  check 'generated wait status carries the PR URL' grep -Fq 'CI wait delegated for <the PR URL arming printed>' "$genhome/data/task/pipeline-recovery.md"
  bash -c "$command" > "$genhome/arm.out"
  check 'generated worker command confirms actual listener in either posture' fm_procevent_ci_waiting "$genhome/state" task "$ROOT"
  FM_STATE_OVERRIDE="$genhome/state" "$ROOT/bin/fm-procevent.sh" retire ci-run1 >/dev/null
done
printf 'CI wait tests passed\n'
