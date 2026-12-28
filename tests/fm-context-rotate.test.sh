#!/usr/bin/env bash
# tests/fm-context-rotate.test.sh - the watcher's automatic context-rotation
# handoff (bin/fm-context-rotate.sh).
#
# Each case runs the real helper against a hermetic home whose send, control,
# and current-state commands are recording stubs, so a test observes exactly
# which steer was queued, which relaunch was requested, which wake reason was
# printed, and what the durable handoff record says afterwards:
#   1. start sends one standard steer naming the next unused notes path and
#      records it; a repeated trigger in the same session sends nothing more.
#   2. start defers, without sending, while the worker has a declared wait, an
#      open decision, or an executing no-mistakes step; sweep retries later.
#   3. A resume-bound adapter (Pi) and a failed send each escalate exactly once.
#   4. A finished worker and a non-worker record are left alone.
#   5. ready verifies the notes and the handled receipt before relaunching with
#      a note naming the notes; every failed check or relaunch escalates once
#      and preserves the files.
#   6. ready with no handoff in flight escalates unless the report predates the
#      current session.
#   7. sweep escalates a handoff with no readiness report past its window once,
#      and drops records for replaced sessions and retired tasks.
#   8. Rotation is off by default for claude, codex, and agy, and `off` or `0`
#      in the home's config turns it off for every harness.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROTATE="$ROOT/bin/fm-context-rotate.sh"
TMP_ROOT=$(fm_test_tmproot fm-context-rotate)
SPAWN_EPOCH=1797000000
GEN="s$SPAWN_EPOCH.11.22"

# Build one hermetic case and echo its directory. The send stub records each
# call and, unless told to fail, writes the steer into the real inbox through
# the production inbox library; the control stub records each call and exits
# with FM_TEST_CONTROL_RC. The config opts every harness into rotation at 65%.
make_rotate_case() {  # <name> [harness] [kind]
  local dir="$TMP_ROOT/$1" harness=${2:-claude} kind=${3:-ship}
  mkdir -p "$dir/home/state" "$dir/home/data/t1" "$dir/home/config" "$dir/fakebin"
  {
    printf 'kind=%s\n' "$kind"
    printf 'harness=%s\n' "$harness"
    printf 'backend=herdr\n'
    printf 'window=w9:p1\nherdr_session=w9\nherdr_pane_id=p1\n'
    printf 'spawn_gen=%s\n' "$GEN"
  } > "$dir/home/state/t1.meta"
  printf 'working [at=%s]: implementing\n' "$((SPAWN_EPOCH + 10))" > "$dir/home/state/t1.status"
  printf '65\n' > "$dir/home/config/context-rotation-percent"
  cat > "$dir/fakebin/fm-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_SEND_LOG"
if [ "${FM_TEST_SEND_RC:-0}" != 0 ]; then
  printf 'error: fake send refused\n' >&2
  exit "$FM_TEST_SEND_RC"
fi
[ "${FM_TEST_SEND_WRITE:-1}" = 1 ] || exit 0
# shellcheck disable=SC1091
. "$FM_TEST_ROOT/bin/fm-task-inbox-lib.sh"
record=$(fm_task_inbox_write "$FM_STATE_OVERRIDE" "$1" "$2") || exit 1
if [ "${FM_TEST_SEND_HANDLE:-0}" = 1 ]; then
  : > "${record%/*}/handled/${record##*/}.read"
  mv "$record" "${record%/*}/handled/" || exit 1
fi
[ "${FM_SEND_PRINT_INBOX_RECORD:-0}" != 1 ] || printf 'inbox-record: %s\n' "${record##*/}"
SH
  cat > "$dir/fakebin/fm-control.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_CONTROL_LOG"
if [ "${FM_TEST_CONTROL_RC:-0}" != 0 ]; then
  printf 'error: fake relaunch refused\n' >&2
  exit "$FM_TEST_CONTROL_RC"
fi
SH
  cat > "$dir/fakebin/fm-crew-state.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${FM_TEST_CREW_STATE:-state: unknown · source: none · fake default}"
SH
  cat > "$dir/fakebin/fm-context-use.sh" <<'SH'
#!/usr/bin/env bash
[ "${FM_TEST_CONTEXT:-}" != hang ] || exec sleep 60
printf '%s\n' "${FM_TEST_CONTEXT:-unknown}"
SH
  cat > "$dir/fakebin/herdr" <<'SH'
#!/usr/bin/env bash
[ "$1 $2 $3 $4 $5" = "agent get p1 --session w9" ] || exit 1
printf '%s\n' "${FM_TEST_AGENT_REGISTRATION:-}"
SH
  chmod +x "$dir/fakebin/herdr" "$dir/fakebin/fm-send.sh" "$dir/fakebin/fm-control.sh" "$dir/fakebin/fm-crew-state.sh" \
    "$dir/fakebin/fm-context-use.sh"
  : > "$dir/send.log"
  : > "$dir/control.log"
  printf '%s\n' "$dir"
}

rotate() {  # <case-dir> <args...>
  local dir=$1
  shift
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_STATE_OVERRIDE="$dir/home/state" FM_DATA_OVERRIDE="$dir/home/data" \
    FM_CONFIG_OVERRIDE="$dir/home/config" FM_TEST_ROOT="$ROOT" \
    FM_CREW_STATE_BIN="$dir/fakebin/fm-crew-state.sh" \
    FM_CONTEXT_ROTATE_SEND_BIN="$dir/fakebin/fm-send.sh" \
    FM_CONTEXT_ROTATE_CONTROL_BIN="$dir/fakebin/fm-control.sh" \
    FM_CONTEXT_ROTATE_USE_BIN="$dir/fakebin/fm-context-use.sh" \
    FM_TEST_SEND_LOG="$dir/send.log" FM_TEST_CONTROL_LOG="$dir/control.log" \
    bash "$ROTATE" "$@"
}

record_of() { cat "$1/home/state/t1.rotation-handoff" 2>/dev/null; }

record_field() {  # <case-dir> <field>
  local field
  for field in $(record_of "$1"); do
    case "$field" in "$2="*) printf '%s' "${field#"$2"=}"; return 0 ;; esac
  done
  return 1
}

line_count() { grep -c . "$1" 2>/dev/null || true; }

# Act as a worker that obeyed the handoff steer: write the notes, create the
# read receipt, and move the instruction into handled/.
obey_handoff() {  # <case-dir>
  local dir=$1 msg seq inbox
  msg=$(record_field "$dir" msg) || fail "no handoff message recorded"
  seq=$(record_field "$dir" seq) || fail "no notes sequence recorded"
  inbox="$dir/home/state/t1.inbox"
  printf '%s\n' '## Summary' 'next: continue' > "$dir/home/data/t1/rotation-notes-$seq.md"
  : > "$inbox/handled/$msg.read"
  mv "$inbox/$msg" "$inbox/handled/$msg"
}

test_start_sends_once_and_records() {
  local dir out out2 msg want
  dir=$(make_rotate_case start-once)
  printf 'old\n' > "$dir/home/data/t1/rotation-notes-1.md"
  printf 'old\n' > "$dir/home/data/t1/rotation-notes-2.md"
  out=$(rotate "$dir" start t1 66) || fail "start exited nonzero"
  [ -z "$out" ] || fail "a routine start woke the supervisor: $out"
  [ "$(line_count "$dir/send.log")" = 1 ] || fail "start did not send exactly one steer"
  grep -F "$dir/home/data/t1/rotation-notes-3.md" "$dir/send.log" >/dev/null \
    || fail "the steer did not name the next unused notes path: $(cat "$dir/send.log")"
  grep -F "working [at=<epoch>]: context rotation ready" "$dir/send.log" >/dev/null \
    || fail "the steer did not give the readiness report line"
  for want in 'self-contained resume checkpoint' 'exactly these six fields' '(1) Branch/HEAD' '(2) Dirty' \
    '(3) Active constraints/decisions' 'mid-task instructions still in force' 'open decisions or gates' \
    '(4) Tests run' '(5) Owned resources/run' 'active validation run' '(6) Exact next step' \
    'Hard cap <= 2 KB' 'unsafe to lose' 'instead of telling your replacement to read them' \
    'stop at its next gate or outcome'; do
    grep -F "$want" "$dir/send.log" >/dev/null || fail "the steer does not ask for: $want"
  done
  [ "$(record_field "$dir" state)" = sent ] || fail "start did not record a sent handoff: $(record_of "$dir")"
  [ "$(record_field "$dir" gen)" = "$GEN" ] || fail "the record does not name the current session"
  [ "$(record_field "$dir" seq)" = 3 ] || fail "the record does not name the notes sequence"
  msg=$(record_field "$dir" msg)
  [ -f "$dir/home/state/t1.inbox/$msg" ] || fail "the record does not name the queued inbox message: $msg"
  out2=$(rotate "$dir" start t1 71) || fail "repeated start exited nonzero"
  [ -z "$out2" ] || fail "a repeated trigger woke the supervisor: $out2"
  [ "$(line_count "$dir/send.log")" = 1 ] || fail "a repeated trigger sent a second steer"
  pass "start sends one handoff steer, records it, and never repeats it in the same session"
}

test_start_prefers_the_new_unread_message() {
  local dir msg inbox
  dir=$(make_rotate_case start-reused-seq)
  inbox="$dir/home/state/t1.inbox"
  mkdir -p "$inbox/handled"
  printf 'older handoff naming %s\n' "$dir/home/data/t1/rotation-notes-1.md" > "$inbox/handled/001.msg"
  : > "$inbox/handled/001.msg.read"
  rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  msg=$(record_field "$dir" msg)
  [ "$msg" != 001.msg ] || fail "start recorded an older handled handoff instead of the one it sent"
  [ -f "$inbox/$msg" ] || fail "the recorded message is not the new unread one: $msg"
  pass "start records the steer it queued even when an older handled steer names the same notes path"
}

test_start_tracks_new_message_already_handled() {
  local dir msg inbox out
  dir=$(make_rotate_case start-already-handled)
  inbox="$dir/home/state/t1.inbox"
  mkdir -p "$inbox/handled"
  printf 'older handoff naming %s\n' "$dir/home/data/t1/rotation-notes-1.md" > "$inbox/001.msg"
  out=$(FM_TEST_SEND_HANDLE=1 rotate "$dir" start t1 66) || fail "start exited nonzero"
  msg=$(record_field "$dir" msg)
  [ -z "$out" ] && [ "$msg" = 002.msg ] && [ -f "$inbox/handled/$msg.read" ] \
    || fail "start did not track the already-handled message it created: $msg"
  printf 'Next: continue\n' > "$dir/home/data/t1/rotation-notes-1.md"
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))" "$GEN") || fail "ready exited nonzero"
  [ -z "$out" ] && [ "$(line_count "$dir/control.log")" = 1 ] && [ -f "$inbox/001.msg" ] \
    || fail "readiness used the older unread message: $out"
  pass "rotation tracks the exact enqueue even when that message is handled before send returns"
}

test_start_defers_then_sweep_retries() {
  local why dir out crew at log want began
  for why in run-step paused decision; do
    dir=$(make_rotate_case "defer-$why")
    log="$dir/home/state/.watch-triage.log"
    crew=''
    [ "$why" != run-step ] || crew='state: working · source: run-step · validating (running)'
    case "$why" in
      paused)
        printf 'paused [at=%s]: waiting on CI\n' "$((SPAWN_EPOCH + 20))" >> "$dir/home/state/t1.status"
        ;;
      decision)
        printf 'needs-decision [at=%s]: choose A or B\n' "$((SPAWN_EPOCH + 20))" >> "$dir/home/state/t1.status"
        ;;
    esac
    out=$(FM_TEST_CREW_STATE=$crew rotate "$dir" start t1 66) || fail "$why: start exited nonzero"
    [ -z "$out" ] || fail "$why: a deferred start woke the supervisor: $out"
    [ "$(line_count "$dir/send.log")" = 0 ] || fail "$why: start sent a steer while it should defer"
    [ "$(record_field "$dir" state)" = deferred ] || fail "$why: start did not record a deferral: $(record_of "$dir")"
    at=$(record_field "$dir" at)
    out=$(FM_TEST_CREW_STATE=$crew rotate "$dir" sweep "$((at + 300))") || fail "$why: sweep exited nonzero"
    [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] \
      || fail "$why: sweep sent or woke while the deferral still holds"
    [ "$(cat "$log")" = "$(grep -F 'context rotation deferred for t1 at 66%' "$log")" ] && [ "$(line_count "$log")" = 1 ] \
      || fail "$why: only the first deferral should be logged: $(cat "$log")"
    case "$why" in
      paused|decision)
        printf 'resolved [at=%s]: cleared\n' "$((SPAWN_EPOCH + 30))" >> "$dir/home/state/t1.status"
        printf 'working [at=%s]: resumed\n' "$((SPAWN_EPOCH + 31))" >> "$dir/home/state/t1.status"
        ;;
    esac
    at=$(record_field "$dir" at)
    out=$(rotate "$dir" sweep "$((at + 299))") || fail "$why: sweep exited nonzero"
    [ "$(line_count "$dir/send.log")" = 0 ] || fail "$why: sweep retried before its retry window"
    case "$why" in run-step) want=81% ;; paused) want=unknown ;; decision) want=hang ;; esac
    began=$SECONDS
    out=$(FM_TEST_CONTEXT=$want rotate "$dir" sweep "$((at + 300))") || fail "$why: retry sweep exited nonzero"
    [ "$((SECONDS - began))" -lt 30 ] || fail "$why: a hung context read held up the sweep"
    case "$want" in 81%) want=81 ;; *) want='?' ;; esac
    [ -z "$out" ] || fail "$why: the retried handoff woke the supervisor: $out"
    [ "$(line_count "$dir/send.log")" = 1 ] || fail "$why: sweep did not send the deferred handoff once it cleared"
    [ "$(record_field "$dir" state)" = sent ] || fail "$why: the retried handoff was not recorded as sent"
    [ "$(record_field "$dir" first)" = 66 ] && [ "$(record_field "$dir" percent)" = "$want" ] \
      || fail "$why: the retry did not keep the first reading beside the one it was sent at: $(record_of "$dir")"
    [ "$(line_count "$log")" = 2 ] || fail "$why: the retry logged more than its deferral and send: $(cat "$log")"
    assert_grep "context rotation handoff sent to t1 at $want% (first seen at 66%)" "$log" \
      "$why: the sent handoff did not log both percentages"
    [ "$want" = 81 ] || grep -F 'Context rotation handoff (66% context when first seen)' "$dir/send.log" >/dev/null \
      || fail "$why: the steer passed an old reading off as current"
  done
  pass "start defers on a declared wait, open decision, or active validation step, and sweep sends once it clears"
}

test_resume_bound_adapter_escalates_once() {
  local dir out registration
  dir=$(make_rotate_case pi-bound pi)
  registration='{"result":{"agent":{"agent":"pi","agent_session":{"kind":"id","value":"the-worker-session"}}}}'
  out=$(FM_TEST_AGENT_REGISTRATION=$registration rotate "$dir" start t1 67) || fail "start exited nonzero"
  [ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail "a resume-bound worker did not produce exactly one wake: $out"
  case "$out" in
    'stale: w9:p1 (context rotation for t1 at 67%: '*'bound pi conversation'*'stuck-crewmate-recovery)') ;;
    *) fail "unexpected resume-bound wake reason: $out" ;;
  esac
  [ "$(line_count "$dir/send.log")" = 0 ] || fail "a resume-bound worker was sent a handoff steer"
  [ "$(record_field "$dir" state)" = escalated ] || fail "the escalation was not recorded"
  out=$(FM_TEST_AGENT_REGISTRATION=$registration rotate "$dir" start t1 70) || fail "repeated start exited nonzero"
  [ -z "$out" ] || fail "a resume-bound worker escalated twice: $out"
  for registration in '{"result":{"agent":{"agent":"pi"}}}' \
    '{"result":{"agent":{"agent":"claude","agent_session":{"kind":"id","value":"other-session"}}}}'; do
    dir=$(make_rotate_case pi-unbound-$RANDOM pi)
    out=$(FM_TEST_AGENT_REGISTRATION=$registration rotate "$dir" start t1 67) || fail "unbound Pi start exited nonzero"
    [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 1 ] || fail "unbound Pi did not get a silent handoff: $out"
  done
  pass "a resume-bound adapter escalates once instead of rotating automatically"
}

test_failed_send_escalates_once() {
  local dir out
  dir=$(make_rotate_case send-fails)
  out=$(FM_TEST_SEND_RC=1 rotate "$dir" start t1 66) || fail "start exited nonzero"
  case "$out" in
    *'context rotation for t1 at 66%: the handoff steer could not be sent (error: fake send refused)'*) ;;
    *) fail "a failed send did not escalate with its output: $out" ;;
  esac
  [ "$(record_field "$dir" state)" = escalated ] || fail "the failed send was not recorded"
  out=$(FM_TEST_SEND_RC=1 rotate "$dir" start t1 68) || fail "repeated start exited nonzero"
  [ -z "$out" ] || fail "a failed send escalated twice: $out"
  dir=$(make_rotate_case send-unrecorded)
  out=$(FM_TEST_SEND_WRITE=0 rotate "$dir" start t1 66) || fail "start exited nonzero"
  case "$out" in
    *'reported success without its inbox record'*) ;;
    *) fail "a send that queued nothing did not escalate: $out" ;;
  esac
  pass "a failed or unverifiable handoff steer escalates once"
}

test_finished_and_non_worker_are_ignored() {
  local dir out
  dir=$(make_rotate_case finished)
  printf 'done [at=%s]: PR ready\n' "$((SPAWN_EPOCH + 50))" >> "$dir/home/state/t1.status"
  out=$(rotate "$dir" start t1 66) || fail "start exited nonzero for a finished worker"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] && [ -z "$(record_of "$dir")" ] \
    || fail "a finished worker was handed off: $out"
  dir=$(make_rotate_case non-worker claude secondary)
  out=$(rotate "$dir" start t1 66) || fail "start exited nonzero for a non-worker record"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] && [ -z "$(record_of "$dir")" ] \
    || fail "a non-worker record was handed off: $out"
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 60))") || fail "ready exited nonzero for a non-worker record"
  [ -z "$out" ] && [ "$(line_count "$dir/control.log")" = 0 ] || fail "a non-worker record was relaunched: $out"
  pass "a finished worker and a non-worker record are never handed off"
}

test_ready_relaunches_after_verifying() {
  local dir out notes
  dir=$(make_rotate_case ready-ok)
  rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  obey_handoff "$dir"
  notes="$dir/home/data/t1/rotation-notes-1.md"
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))") || fail "ready exited nonzero"
  [ -z "$out" ] || fail "verified readiness did not complete silently: $out"
  [ "$(cat "$dir/control.log")" = "t1 relaunch --note Context rotation 1: read $notes first and continue from its next action. Open earlier rotation notes only for a detail it points to." ] \
    || fail "ready did not relaunch with a note naming the notes: $(cat "$dir/control.log")"
  [ -z "$(record_of "$dir")" ] || fail "a completed handoff left its record behind"
  [ -s "$notes" ] || fail "the relaunch removed the resume notes"
  pass "ready verifies the notes and receipt, then relaunches pointing at the notes"
}

test_ready_failed_checks_escalate() {
  local fault dir out msg inbox notes
  for fault in no-notes unmoved no-receipt; do
    dir=$(make_rotate_case "ready-$fault")
    rotate "$dir" start t1 66 >/dev/null || fail "$fault: start exited nonzero"
    obey_handoff "$dir"
    msg=$(record_field "$dir" msg)
    inbox="$dir/home/state/t1.inbox"
    notes="$dir/home/data/t1/rotation-notes-1.md"
    case "$fault" in
      no-notes) : > "$notes" ;;
      unmoved) mv "$inbox/handled/$msg" "$inbox/$msg" ;;
      no-receipt) rm -f "$inbox/handled/$msg.read" ;;
    esac
    out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))") || fail "$fault: ready exited nonzero"
    case "$fault:$out" in
      no-notes:*'reported ready but its resume notes '*' are missing or empty'*) ;;
      unmoved:*'reported ready but its handoff instruction '*' is still in the inbox root'*) ;;
      no-receipt:*'reported ready but its handoff instruction or read receipt is missing'*) ;;
      *) fail "$fault: unexpected escalation: $out" ;;
    esac
    [ "$(line_count "$dir/control.log")" = 0 ] || fail "$fault: a failed check still relaunched"
    [ "$(record_field "$dir" state)" = escalated ] || fail "$fault: the failed check was not recorded"
    [ -e "$notes" ] || fail "$fault: a failed check removed the notes"
    out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 110))") || fail "$fault: repeated ready exited nonzero"
    case "$out" in
      *'reported ready after its automatic handoff was escalated'*) ;;
      *) fail "$fault: a repeated ready after escalation was not named as such: $out" ;;
    esac
  done
  pass "ready escalates a missing notes file, unmoved instruction, or missing receipt without relaunching"
}

test_ready_failed_relaunch_escalates() {
  local dir out
  dir=$(make_rotate_case ready-relaunch-fails)
  rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  obey_handoff "$dir"
  out=$(FM_TEST_CONTROL_RC=4 rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))") || fail "ready exited nonzero"
  case "$out" in
    *'the automatic relaunch failed with exit 4 (error: fake relaunch refused); the notes at '*' are preserved'*) ;;
    *) fail "a failed relaunch did not escalate with its output: $out" ;;
  esac
  [ "$(record_field "$dir" state)" = escalated ] || fail "the failed relaunch was not recorded"
  [ -s "$dir/home/data/t1/rotation-notes-1.md" ] || fail "a failed relaunch removed the notes"
  pass "a failed automatic relaunch escalates once and preserves the notes"
}

test_ready_without_handoff() {
  local dir out
  dir=$(make_rotate_case ready-none)
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH - 5))") || fail "ready exited nonzero"
  [ -z "$out" ] || fail "a readiness report from an earlier session woke the supervisor: $out"
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 5))") || fail "ready exited nonzero"
  case "$out" in
    *'reported ready but no automatic handoff is in flight'*) ;;
    *) fail "an unexpected readiness report did not escalate: $out" ;;
  esac
  [ "$(line_count "$dir/control.log")" = 0 ] || fail "an unexpected readiness report relaunched the worker"
  pass "ready with no handoff in flight escalates unless the report predates the current session"
}

test_stale_generation_cannot_start_or_finish_handoff() {
  local dir out
  dir=$(make_rotate_case stale-report)
  out=$(rotate "$dir" start t1 66 "$GEN" "$((SPAWN_EPOCH - 1))") || fail "old report failed"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] || fail "an old threshold report started a handoff"
  out=$(rotate "$dir" start t1 66 "s$((SPAWN_EPOCH - 1)).11.22") || fail "old sample failed"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] || fail "an old pane sample started a handoff"
  rotate "$dir" start t1 66 "$GEN" "$SPAWN_EPOCH" >/dev/null || fail "current report failed"
  obey_handoff "$dir"
  out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH - 1))" "$GEN") || fail "old readiness failed"
  [ -z "$out" ] && [ "$(line_count "$dir/control.log")" = 0 ] && [ "$(record_field "$dir" state)" = sent ] \
    || fail "old readiness affected the current sent handoff"
  pass "earlier generations cannot start or finish the current handoff"
}

test_ready_respects_later_lifecycle() {
  local dir out event at state
  for event in 'blocked: waiting on a credential' 'done: requested work published' 'paused: waiting on CI' gate control-race; do
    dir=$(make_rotate_case "ready-${event%%:*}")
    state="$dir/home/state"
    rotate "$dir" start t1 66 >/dev/null || fail "start failed"
    obey_handoff "$dir"
    printf 'working [at=%s]: context rotation ready\n' "$((SPAWN_EPOCH + 100))" >> "$state/t1.status"
    case "$event" in
      gate)
        out=$(FM_TEST_CREW_STATE='state: parked · source: run-step · awaiting review' \
          rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))" "$GEN") || fail "parked readiness failed"
        ;;
      control-race)
        out=$(FM_TEST_CONTROL_RC=75 rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))" "$GEN") \
          || fail "readiness failed when the control guard deferred"
        ;;
      *)
        printf '%s\n' "$event" >> "$state/t1.status"
        case "$event" in done:*) printf 'working: cleanup\n' >> "$state/t1.status" ;; esac
        out=$(rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))" "$GEN") || fail "ready failed"
        ;;
    esac
    [ -z "$out" ] || fail "readiness woke while lifecycle changed: $event"
    case "$event" in
      control-race) [ "$(line_count "$dir/control.log")" = 1 ] || fail "did not reach the control guard" ;;
      *) [ "$(line_count "$dir/control.log")" = 0 ] || fail "readiness relaunched despite $event" ;;
    esac
    case "$event" in
      done:*)
        [ -z "$(record_of "$dir")" ] || fail "completion retained a handoff"
        ;;
      *)
        [ "$(record_field "$dir" state)" = ready ] || fail "lost verified readiness during $event"
        printf 'resolved: cleared\nworking: resumed\n' >> "$state/t1.status"
        mark_current "$state"
        at=$(record_field "$dir" at)
        out=$(rotate "$dir" sweep "$((at + 300))") || fail "sweep failed after $event cleared"
        [ -z "$out" ] && [ -z "$(record_of "$dir")" ] && [ "$(line_count "$dir/send.log")" = 1 ] \
          || fail "verified readiness did not complete quietly after $event"
        case "$event" in
          control-race) [ "$(line_count "$dir/control.log")" = 2 ] || fail "control did not retry" ;;
          *) [ "$(line_count "$dir/control.log")" = 1 ] || fail "sweep did not relaunch after $event" ;;
        esac
        ;;
    esac
  done
  pass "verified readiness survives temporary deferral and retires on completion"
}

mark_current() {
  FM_STATE_OVERRIDE="$1" bash -c '
    . "$1/bin/fm-wake-lib.sh"
    fm_wake_status_mark_current "$2" "$2/t1.status"
  ' _ "$ROOT" "$1" || fail "could not prime the status cursor"
}

test_sweep_retires_terminal_and_below_threshold_handoffs() {
  local dir out at lifecycle
  for lifecycle in sent deferred ready; do
    dir=$(make_rotate_case "terminal-$lifecycle")
    case "$lifecycle" in
      deferred)
        FM_TEST_CREW_STATE='state: parked · source: run-step · awaiting review' \
          rotate "$dir" start t1 66 >/dev/null || fail "deferred start failed"
        ;;
      *)
        rotate "$dir" start t1 66 >/dev/null || fail "start failed"
        if [ "$lifecycle" = ready ]; then
          obey_handoff "$dir"
          FM_TEST_CREW_STATE='state: parked · source: run-step · awaiting review' \
            rotate "$dir" ready t1 "$((SPAWN_EPOCH + 100))" >/dev/null || fail "ready failed"
        fi
        ;;
    esac
    at=$(record_field "$dir" at)
    printf 'failed: work ended\nworking: cleanup\n' >> "$dir/home/state/t1.status"
    out=$(rotate "$dir" sweep "$((at + 2700))") || fail "terminal sweep failed"
    [ -z "$out" ] && [ -z "$(record_of "$dir")" ] && [ "$(line_count "$dir/control.log")" = 0 ] \
      || fail "terminal sweep kept or processed a $lifecycle handoff"
  done
  dir=$(make_rotate_case raised-threshold)
  FM_TEST_CREW_STATE='state: parked · source: run-step · awaiting review' \
    rotate "$dir" start t1 66 >/dev/null || fail "deferred start failed"
  at=$(record_field "$dir" at)
  printf '%s 65\n' "$GEN" > "$dir/home/state/t1.context-rotation"
  printf '75\n' > "$dir/home/config/context-rotation-percent"
  out=$(rotate "$dir" sweep "$((at + 300))") || fail "threshold sweep failed"
  [ -z "$out" ] && [ -z "$(record_of "$dir")" ] && [ "$(line_count "$dir/send.log")" = 0 ] \
    && [ ! -e "$dir/home/state/t1.context-rotation" ] || fail "sweep kept or sent the below-threshold handoff"
  out=$(rotate "$dir" start t1 70) || fail "below-threshold start failed"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 0 ] || fail "start accepted a below-threshold crossing"
  out=$(rotate "$dir" start t1 75) || fail "matching start failed"
  [ -z "$out" ] && [ "$(line_count "$dir/send.log")" = 1 ] || fail "start rejected the new threshold"
  pass "sweep drops terminal and below-threshold handoffs"
}

test_rotation_off() {
  local dir out harness value at
  for harness in claude claude-latest codex codex-cli agy; do
    dir=$(make_rotate_case "default-$harness" "$harness")
    rm "$dir/home/config/context-rotation-percent"
    out=$(rotate "$dir" start t1 101) || fail "$harness start failed"
    [ -z "$out$(record_of "$dir")" ] && [ "$(line_count "$dir/send.log")" = 0 ] \
      || fail "$harness was handed off without an opt-in"
  done
  dir=$(make_rotate_case default-omp omp)
  rm "$dir/home/config/context-rotation-percent"
  rotate "$dir" start t1 65 >/dev/null || fail "omp start failed"
  [ "$(line_count "$dir/send.log")" = 1 ] || fail "omp lost its default handoff at 65%"
  dir=$(make_rotate_case default-agy-variant agy-other)
  printf 'off' > "$dir/home/config/context-rotation-percent"
  rotate "$dir" start t1 100 >/dev/null || fail "unterminated off start failed"
  [ "$(line_count "$dir/send.log")" = 0 ] || fail "'off' without a trailing newline was ignored"
  rm "$dir/home/config/context-rotation-percent"
  rotate "$dir" start t1 65 >/dev/null || fail "other harness start failed"
  [ "$(line_count "$dir/send.log")" = 1 ] || fail "a harness that is not agy lost its default handoff"
  for value in off 0; do
    dir=$(make_rotate_case "turned-$value" omp)
    FM_TEST_CREW_STATE='state: parked · source: run-step · awaiting review' \
      rotate "$dir" start t1 102 >/dev/null || fail "deferred start failed"
    [ "$(record_field "$dir" state)" = deferred ] || fail "enabled rotation did not defer at 102%"
    at=$(record_field "$dir" at)
    printf '%s 65\n' "$GEN" > "$dir/home/state/t1.context-rotation"
    printf '%s\n' "$value" > "$dir/home/config/context-rotation-percent"
    out=$(rotate "$dir" sweep "$((at + 1))") || fail "sweep with rotation '$value' failed"
    [ -z "$out$(record_of "$dir")" ] || fail "rotation '$value' kept a deferred handoff"
    [ ! -e "$dir/home/state/t1.context-rotation" ] || fail "rotation '$value' kept the deferred sample"
    out=$(rotate "$dir" start t1 102) || fail "start with rotation '$value' failed"
    [ -z "$out$(record_of "$dir")" ] && [ "$(line_count "$dir/send.log")" = 0 ] \
      || fail "rotation '$value' still handed off a worker"
  done
  pass "rotation is off by default for harnesses that compact their own context, and off for all with 'off' or '0'"
}

test_sweep_times_out_and_drops_stale_records() {
  local dir out at
  dir=$(make_rotate_case sweep-timeout)
  mark_current "$dir/home/state"
  FM_TEST_CONTEXT=66% rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  at=$(record_field "$dir" at)
  out=$(rotate "$dir" sweep "$((at + 2699))") || fail "sweep exited nonzero"
  [ -z "$out" ] || fail "sweep escalated a handoff inside its window: $out"
  out=$(rotate "$dir" sweep "$((at + 2700))") || fail "sweep exited nonzero"
  case "$out" in
    *'context rotation for t1 at 66%: no readiness report '*'s after the handoff steer '*) ;;
    *) fail "an overdue handoff did not escalate: $out" ;;
  esac
  out=$(rotate "$dir" sweep "$((at + 2700))") || fail "sweep exited nonzero"
  [ -z "$out" ] || fail "an overdue handoff escalated twice: $out"
  [ "$(line_count "$dir/send.log")" = 1 ] || fail "sweep re-sent an escalated handoff"

  dir=$(make_rotate_case sweep-replaced)
  rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  sed -i "s/^spawn_gen=.*/spawn_gen=s$((SPAWN_EPOCH + 500)).1.1/" "$dir/home/state/t1.meta"
  out=$(rotate "$dir" sweep) || fail "sweep exited nonzero"
  [ -z "$out" ] || fail "sweep escalated a record for a replaced session: $out"
  [ -z "$(record_of "$dir")" ] || fail "sweep kept a record for a replaced session"

  dir=$(make_rotate_case sweep-retired)
  rotate "$dir" start t1 66 >/dev/null || fail "start exited nonzero"
  rm -f "$dir/home/state/t1.meta"
  out=$(rotate "$dir" sweep) || fail "sweep exited nonzero"
  [ -z "$out" ] && [ -z "$(record_of "$dir")" ] || fail "sweep kept or escalated a retired task's record: $out"
  pass "sweep escalates an overdue handoff once and drops records for replaced sessions and retired tasks"
}

test_usage_errors() {
  local dir rc
  dir=$(make_rotate_case usage)
  for args in "start t1" "start t1 abc" "start ../t1 66" "ready" "sweep extra" "bogus"; do
    # shellcheck disable=SC2086
    rotate "$dir" $args >/dev/null 2>&1
    rc=$?
    [ "$rc" = 2 ] || fail "'$args' exited $rc instead of the usage error"
  done
  [ "$(line_count "$dir/send.log")" = 0 ] || fail "a usage error sent a steer"
  pass "malformed invocations are usage errors that act on nothing"
}

test_start_sends_once_and_records
test_start_prefers_the_new_unread_message
test_start_tracks_new_message_already_handled
test_start_defers_then_sweep_retries
test_resume_bound_adapter_escalates_once
test_failed_send_escalates_once
test_finished_and_non_worker_are_ignored
test_ready_relaunches_after_verifying
test_ready_failed_checks_escalate
test_ready_failed_relaunch_escalates
test_ready_without_handoff
test_stale_generation_cannot_start_or_finish_handoff
test_ready_respects_later_lifecycle
test_sweep_retires_terminal_and_below_threshold_handoffs
test_rotation_off
test_sweep_times_out_and_drops_stale_records
test_usage_errors
