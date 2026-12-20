#!/usr/bin/env bash
# tests/fm-task-inbox.test.sh - the per-task steering inbox
# (bin/fm-task-inbox-lib.sh) and the watcher's re-ring ladder.
#
# The inbox+doorbell design replaces typed steer payloads with durable
# sequenced records acknowledged by an atomic mv into handled/; the terminal
# carries only a constant doorbell line, and the watcher re-rings an
# unacknowledged message before escalating once as an ordinary stale wake.
# These tests pin the semantics with real processes:
#   1. A message is written durably and appears in the inbox, byte-exact
#      including newlines, with a doorbell naming the inbox glob, numeric order,
#      and handled/.
#   2. Sequencing dedups per worker lifetime: the handled mv retires a record,
#      re-acking it is a no-op, and an acknowledged sequence is never reissued.
#      The idempotent enqueue (the remote steer leg's primitive) additionally
#      dedups an exact-body re-run onto the existing record, handled or not.
#   3. Concurrent writers serialize on the sequence lock: no clobbered records.
#   4. The re-ring ladder: within grace is quiet, past grace rings, ring
#      spacing holds, a spent budget escalates exactly once, and an
#      acknowledgement resets the ladder for the next message.
#   5. A real fm-watch.sh subprocess re-rings the doorbell for an unhandled
#      aged message on an idle pane WITHOUT waking firstmate, waits on a busy
#      pane, stays silent on a healthy/empty inbox, surfaces unwritable ladder
#      bookkeeping only while its record remains unhandled, and emits exactly
#      one stale wake once the ring budget is spent.
#   6. Dead panes: the doorbell line is a shell no-op when executed by a bare
#      shell, the ring skips an agent the backend classifies dead, and the
#      watcher surfaces such a record exactly once instead of re-ringing.
#   7. A fire-and-forget record stays outside the ladder, but one whose first
#      ring did not land gets exactly one retry ring and never escalates. The
#      retry waits while the worker has an open decision of its own.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

WATCH="$ROOT/bin/fm-watch.sh"
TMP_ROOT=$(fm_test_tmproot fm-task-inbox)
# The doorbell line canonicalizes its paths, so keep the fixture root
# canonical too (a trailing-slash TMPDIR otherwise yields a double slash).
TMP_ROOT=$(cd "$TMP_ROOT" && pwd)

# Run one library function against a state dir through a subshell that sources
# the production library, so the tests exercise the executable surface rather
# than re-implementing any format knowledge here.
inbox_lib() {  # <state> <function> [args...]
  local state=$1
  shift
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fn=$2
    shift 2
    "$fn" "$@"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$@"
}

# A fake herdr for the watcher cases (tests/fixtures.sh fm_test_fake_herdr_knobs):
# the pane replays FM_FAKE_PANE_CAPTURE, and every typed text is logged to
# FM_SEND_LOG so a doorbell ring is observable. FM_FAKE_PANE_AGENT=zsh reads
# the pane as a dead bare shell, and an unset agent leaves it unclassifiable.
make_watch_stubs() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  fm_test_fake_herdr_knobs "$fb" t1
  make_fake_crew_state "$fb" >/dev/null
  printf '%s\n' "$fb"
}

watch_bg() {  # <state> <fakebin> <out> [extra env assignments...]
  local state=$1 fakebin=$2 out=$3
  shift 3
  PATH="$fakebin:$PATH" FM_STATE_OVERRIDE="$state" \
    FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" \
    FM_FAKE_CREW_STATE='state: working · source: run-step · validating (running)' \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    FM_TASK_INBOX_GRACE_SECS=1 \
    env "$@" "$WATCH" > "$out" 2>/dev/null &
}

wait_watcher_gone() {  # <pid> [limit-ticks]
  local pid=$1 limit=${2:-120} i=0
  while [ "$i" -lt "$limit" ]; do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

age_path() {  # <path>  (set mtime well past any grace under test)
  touch -t 202001010000 "$1"
}

test_write_is_durable_and_exact() {
  local state rec rec2 doorbell doorbell2 doorbell3 expected actual expected2 actual2 text
  state="$TMP_ROOT/write/state"; mkdir -p "$state"
  text=$'line one\nline two with  spaces\n/slash body\n\n'
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "$text") \
    || fail "inbox write failed"
  [ -f "$rec" ] || fail "inbox write printed a path that does not exist: $rec"
  case "$rec" in
    "$state/t1.inbox/001.msg") : ;;
    *) fail "first record should be 001.msg under the task inbox, got $rec" ;;
  esac
  expected="$state/expected.body"
  actual="$state/actual.body"
  printf '%s' "$text" > "$expected"
  inbox_lib "$state" fm_task_inbox_body "$rec" > "$actual" \
    || fail "record body could not be read"
  cmp -s "$expected" "$actual" \
    || fail "record body did not preserve trailing and blank-line bytes"
  rec2=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "no trailing newline") \
    || fail "second inbox write failed"
  expected2="$state/expected-no-newline.body"
  actual2="$state/actual-no-newline.body"
  printf '%s' "no trailing newline" > "$expected2"
  inbox_lib "$state" fm_task_inbox_body "$rec2" > "$actual2" \
    || fail "second record body could not be read"
  cmp -s "$expected2" "$actual2" \
    || fail "record body added a trailing newline"
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  doorbell2=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec2")
  [ "$doorbell" = "$doorbell2" ] \
    || fail "every record in one inbox should ring the same drain-all doorbell"
  assert_contains "$doorbell" "list \"\$FM_TASK_INBOX\"/*.msg" "doorbell should list all unhandled records through FM_TASK_INBOX"
  assert_contains "$doorbell" "in inbox 't1.inbox'" "doorbell should quote and name the inbox"
  assert_contains "$doorbell" "numeric order" "doorbell should require ordered processing"
  assert_contains "$doorbell" "touch \"\$FM_TASK_INBOX/handled/NNN.msg.read\" before acting, then mv NNN.msg into its handled/" \
    "doorbell should distinguish reading from completing a steer"
  assert_contains "$doorbell" "Firstmate instruction waiting" "doorbell should be self-describing"
  case "$doorbell" in
    *$'\n'*) fail "the doorbell must be a single line" ;;
  esac
  mkdir -p "$state/t1.inbox/handled"
  mv -f "$rec2" "$state/t1.inbox/handled/${rec2##*/}"
  doorbell3=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$state/t1.inbox/handled/${rec2##*/}")
  [ "$doorbell3" = "$doorbell" ] \
    || fail "a record already acknowledged into handled/ must still ring its own inbox, got: $doorbell3"
  pass "inbox: a steer is written durably and round-trips byte-exact with a self-describing doorbell"
}

# The doorbell may land in a pane whose agent has exited, where it is a shell
# command line. Execute the real line in real shells and assert it is inert:
# exit 0, no output, and nothing in the inbox touched.
test_doorbell_is_a_shell_noop() {
  local state task rec doorbell sh out before after marker
  state="$TMP_ROOT/noop/state"
  task="x; touch marker; #'s space"
  marker="$state/marker"
  mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" "$task" "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  case "$doorbell" in
    ': '*) ;;
    *) fail "the doorbell must start with the shell no-op prefix, got: $doorbell" ;;
  esac
  assert_contains "$doorbell" "'\\''s space.inbox'" \
    "the doorbell should escape an embedded single quote in its quoted inbox name"
  before=$(ls -R "$state/$task.inbox")
  for sh in sh bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    out=$(cd "$state" && FM_TASK_INBOX="$state/$task.inbox" "$sh" -c "$doorbell" 2>&1) \
      || fail "$sh executed the hostile-path doorbell with a non-zero status: $out"
    [ -z "$out" ] || fail "$sh produced output while executing the hostile-path doorbell: $out"
    [ ! -e "$marker" ] || fail "$sh executed shell syntax embedded in the inbox name"
  done
  # An interactive-style zsh with the line fed on stdin, the closest portable
  # stand-in for a dead pane's login shell reading typed keystrokes.
  if command -v zsh >/dev/null 2>&1; then
    out=$(cd "$state" && printf '%s\n' "$doorbell" | FM_TASK_INBOX="$state/$task.inbox" zsh -s 2>&1) \
      || fail "zsh reading the hostile-path doorbell from stdin failed: $out"
    [ -z "$out" ] || fail "zsh printed while reading the hostile-path doorbell: $out"
    [ ! -e "$marker" ] || fail "zsh executed shell syntax from the stdin doorbell"
  fi
  after=$(ls -R "$state/$task.inbox")
  [ "$before" = "$after" ] || fail "executing the doorbell changed the inbox:"$'\n'"$after"
  [ -f "$rec" ] || fail "executing the doorbell removed the unhandled record"
  pass "inbox: a hostile-name doorbell executes as a no-op in bare shells"
}

test_doorbell_rejects_terminal_controls() {
  local dir state task rec doorbell control label log marker rc
  dir="$TMP_ROOT/control-path"
  state="$dir/state"
  marker="$dir/marker"
  mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  for label in etx esc; do
    case "$label" in
      etx) control=$'\003' ;;
      esc) control=$'\033' ;;
    esac
    task="${control}touch marker; # $label"
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" "$task" "please continue")
    doorbell=
    rc=0
    doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec") || rc=$?
    [ "$rc" -ne 0 ] || fail "a $label inbox name should make doorbell construction fail"
    [ -z "$doorbell" ] || fail "a rejected $label inbox name emitted doorbell bytes"
    log="$dir/$label.send.log"; : > "$log"
    rc=0
    PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" \
      inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1 || rc=$?
    [ "$rc" = 2 ] || fail "a rejected $label inbox name should return send-failed status 2, got $rc"
    [ ! -s "$log" ] || fail "a $label inbox name reached send-keys:"$'\n'"$(cat "$log")"
    [ ! -e "$marker" ] || fail "a $label inbox name executed its crafted command"
    [ -f "$rec" ] || fail "rejecting a $label inbox name removed the durable record"
  done
  pass "inbox: terminal-control inbox names are rejected without typing"
}

# fm_task_inbox_ring against a backend whose agent classifies dead or missing:
# nothing is typed and the distinct return code lets callers route to recovery.
# An unreadable endpoint still rings, so a blind classifier never starves a
# live worker.
test_ring_skips_dead_agent() {
  local dir state rec log rc
  dir="$TMP_ROOT/ring-dead"
  state="$dir/state"
  mkdir -p "$state"
  make_watch_stubs "$dir" >/dev/null
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  log="$dir/send.log"; : > "$log"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_PANE_AGENT=zsh \
    inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 3 ] || fail "a dead agent should return 3 from the ring, got $rc"
  [ ! -s "$log" ] || fail "a dead pane was typed into:"$'\n'"$(cat "$log")"
  [ -f "$rec" ] || fail "skipping the ring must leave the durable record in place"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_PANE_MISSING=1 \
    inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 3 ] || fail "a missing endpoint should return 3 from the ring, got $rc"
  [ ! -s "$log" ] || fail "a missing endpoint was typed into:"$'\n'"$(cat "$log")"
  [ -f "$rec" ] || fail "skipping a missing endpoint must leave the durable record in place"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_PANE_AGENT=claude \
    inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 0 ] || fail "a live agent should still be rung, got $rc"
  grep -qF 'Firstmate instruction waiting' "$log" || fail "a live agent did not receive the doorbell"
  : > "$log"
  rc=0
  PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" \
    inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1 || rc=$?
  [ "$rc" = 0 ] || fail "an endpoint the classifier cannot see should still be rung, got $rc"
  grep -qF 'Firstmate instruction waiting' "$log" || fail "an unclassifiable endpoint did not receive the doorbell"
  pass "inbox: the ring skips dead or missing endpoints and still rings live or unclassifiable endpoints"
}

# A fake herdr whose pane is a composer that keeps its content in
# FM_FAKE_COMPOSER: typed text appends to it, a read renders it wrapped between
# rules, and Enter submits it (logged as SUBMIT) unless FM_FAKE_DROP_ENTERS
# still holds a count of Enters to swallow.
make_composer_stub() {  # <dir> <harness>
  mkdir -p "$1/fakebin"
  fm_test_fake_herdr "$1/fakebin"
  fm_test_herdr_seed "$1/fakebin" t1 "$2"
  cat > "$1/fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
set -u
STATE="${0%/*}/.herdr-state.json"
deliver_receipt() {
  [ "${FM_FAKE_RECEIPT_AT:-}" = "$1" ] || return 0
  : > "$FM_FAKE_RECEIPT"
  if [ -n "${FM_FAKE_REPLACEMENT_DRAFT:-}" ]; then
    printf '%s' "$FM_FAKE_REPLACEMENT_DRAFT" > "$FM_FAKE_COMPOSER"
  fi
}
case "${1:-} ${2:-}" in
  "pane send-text")
    printf '%s' "${4:-}" >> "$FM_FAKE_COMPOSER"
    deliver_receipt type
    exit 200 ;;
  "pane send-keys")
    case "${4:-}" in
      enter)
        drops=$(cat "$FM_FAKE_DROP_ENTERS" 2>/dev/null || echo 0)
        if [ "$drops" -gt 0 ]; then
          echo $((drops - 1)) > "$FM_FAKE_DROP_ENTERS"
          deliver_receipt retry
        elif [ -s "$FM_FAKE_COMPOSER" ]; then
          printf 'SUBMIT: %s\n' "$(cat "$FM_FAKE_COMPOSER")" >> "$FM_SEND_LOG"
          : > "$FM_FAKE_COMPOSER"
        fi
        ;;
      ctrl+u)
        if [ -n "${FM_FAKE_CLEAR_REPLACEMENT:-}" ] && [ ! -s "$FM_FAKE_CLEAR_LOG" ]; then
          printf '%s' "$FM_FAKE_CLEAR_REPLACEMENT" > "$FM_FAKE_COMPOSER"
        else
          : > "$FM_FAKE_COMPOSER"
        fi
        printf 'clear\n' >> "${FM_FAKE_CLEAR_LOG:-/dev/null}"
        ;;
    esac
    exit 200 ;;
esac
screen="${0%/*}/.composer-screen"
width=${FM_FAKE_COMPOSER_WIDTH:-60}
rule=$(printf '─%.0s' $(seq "$((width + 4))"))
prompt='❯'; close=$rule; status='  ? for shortcuts'
if [ "$FM_FAKE_COMPOSER_HARNESS" = agy ]; then
  prompt='>'
  close="${rule%──────────} ctx 23% ─"
  if [ -s "$FM_FAKE_COMPOSER" ]; then
    status='                  auto · Gemini 4 Neon · high · ▁ 1%(1d)'
  fi
fi
{
  printf '● done\n%s\n' "$rule"
  if [ -s "$FM_FAKE_COMPOSER" ]; then
    fold -w "$width" "$FM_FAKE_COMPOSER" | awk -v prompt="$prompt" 'NR == 1 { print prompt " " $0; next } { print "  " $0 }'
  else
    printf '%s \n' "$prompt"
  fi
  printf '%s\n%s\n' "$close" "$status"
} > "$screen"
jq --arg c "$screen" '.tabs |= map(.screen = $c)' "$STATE" > "$STATE.tmp.$$" && mv "$STATE.tmp.$$" "$STATE"
exit 0
SH
  chmod +x "$1/fakebin/.herdr-hook"
}

# The stuck-doorbell deadlock: a doorbell whose Enter never landed sits in the
# composer, and a ring that skipped every pending composer blocked all later
# rings. Our own exact doorbell is submitted instead; any other pending text
# still skips untouched; and a lost Enter after typing gets one retry.
test_ring_submits_its_own_stuck_doorbell() {
  local harness=$1 dir state rec doorbell log composer drops rc other legacy
  dir="$TMP_ROOT/ring-stuck-$harness"
  state="$dir/state"
  mkdir -p "$state"
  make_composer_stub "$dir" "$harness"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  log="$dir/send.log"; composer="$dir/composer"; drops="$dir/drops"
  ring() {
    PATH="$dir/fakebin:$PATH" FM_SEND_LOG="$log" FM_FAKE_COMPOSER="$composer" \
      FM_FAKE_COMPOSER_HARNESS="$harness" \
      FM_FAKE_DROP_ENTERS="$drops" inbox_lib "$state" fm_task_inbox_ring herdr fm-test:wt1:p1 "$rec" fm-t1
  }

  : > "$log"; printf '%s' "$doorbell" > "$composer"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a composer holding our own stuck doorbell should be submitted, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "$harness should submit the stuck doorbell exactly once, without retyping:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "the stuck doorbell was left in the composer"

  : > "$log"; printf '%s' "$doorbell" > "$composer"; echo 1 > "$drops"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a stuck doorbell whose first Enter is lost should still report rung, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "the retry Enter should submit the stuck doorbell once, not retype it:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "a lost Enter left the stuck doorbell unsubmitted"

  legacy=": Firstmate instruction waiting: list \"\$FM_TASK_INBOX\"/*.msg in your 't1.inbox' steering inbox, read and act on each in numeric order, then mv each into its handled/."
  : > "$log"; printf '%s' "$legacy" > "$composer"; echo 1 > "$drops"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a pending pre-upgrade doorbell should be submitted, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $legacy" ] || fail "the retry did not submit the pre-upgrade doorbell once"
  [ ! -s "$composer" ] || fail "the pre-upgrade doorbell was left in the composer"

  for other in 'a half-typed draft' "$doorbell and a draft" "${legacy/t1.inbox/t2.inbox}"; do
    : > "$log"; printf '%s' "$other" > "$composer"
    rc=0; ring || rc=$?
    [ "$rc" = 1 ] || fail "other pending text should skip the ring, got rc $rc for: $other"
    [ ! -s "$log" ] || fail "other pending text was submitted:"$'\n'"$(cat "$log")"
    [ "$(cat "$composer")" = "$other" ] || fail "other pending text was changed: $(cat "$composer")"
  done

  : > "$log"; : > "$composer"; echo 1 > "$drops"
  rc=0; ring || rc=$?
  [ "$rc" = 0 ] || fail "a ring whose first Enter is lost should still report rung, got rc $rc"
  [ "$(cat "$log")" = "SUBMIT: $doorbell" ] \
    || fail "the retry Enter should submit the doorbell once:"$'\n'"$(cat "$log")"
  [ ! -s "$composer" ] || fail "a lost Enter left the doorbell unsubmitted"
  pass "inbox: $harness submits its own stuck doorbell, skips other pending text, and retries a lost Enter once on both paths"
}

test_agy_inbox_composer_proof_uses_visible_viewport() {
  local dir state target rec doorbell rule meter visible recent fixture_path
  dir="$TMP_ROOT/agy-viewport"
  state="$dir/state"
  target=fm-test:wt1:p1
  mkdir -p "$state" "$dir/fakebin"
  fm_test_fake_herdr "$dir/fakebin"
  fm_test_herdr_seed "$dir/fakebin" t1 agy
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  rule=$(printf '%64s' '' | sed 's/ /─/g')
  meter="${rule%──────────} ctx 23% ─"
  visible="$dir/visible"
  recent="$dir/recent"
  {
    printf 'Transcript line %s\n' {1..8}
    printf '%s\n' "$rule"
    printf '%s\n' "$doorbell" | fold -w 60 | awk 'NR == 1 { print "> " $0; next } { print "  " $0 }'
    printf '%s\n' "$meter" '? for shortcuts'
  } > "$visible"
  {
    printf '%s\n' "$rule" '>' "$meter" '? for shortcuts'
    cat "$visible"
  } > "$recent"
  cat > "$dir/fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
case "$1 ${2:-} ${5:-}" in
  'pane read visible') cat "$FM_TEST_VISIBLE_CAPTURE" || exit 1; exit 200 ;;
  'pane read recent') cat "$FM_TEST_RECENT_CAPTURE" || exit 1; exit 200 ;;
esac
SH
  chmod +x "$dir/fakebin/.herdr-hook"

  fixture_path="$dir/fakebin:$PATH"
  (
    export FM_TEST_VISIBLE_CAPTURE="$recent" FM_TEST_RECENT_CAPTURE="$recent"
    [ "$(PATH="$fixture_path" inbox_lib "$state" fm_backend_composer_state herdr "$target")" = unknown ] \
      || fail "a visible copy of the agy composer must make the pending check ambiguous"
    if PATH="$fixture_path" inbox_lib "$state" fm_task_inbox_composer_holds herdr "$target" "$doorbell"; then
      fail "the inbox must refuse content proof while the same-width copy is visible"
    fi

    export FM_TEST_VISIBLE_CAPTURE="$visible"
    [ "$(PATH="$fixture_path" inbox_lib "$state" fm_backend_composer_state herdr "$target")" = pending ] \
      || fail "the visible agy composer should show a pending doorbell after the copy scrolls offscreen"
    PATH="$fixture_path" inbox_lib "$state" fm_task_inbox_composer_holds herdr "$target" "$doorbell" \
      || fail "a composer copy in scrollback must not block proof of the visible doorbell"
  ) || fail "agy viewport proof regression"
  pass "inbox: agy doorbell proof agrees with the pending check when a composer copy scrolls offscreen"
}

test_idempotent_write_dedups_exact_body() {
  local state r1 r2 r3 r4 count text
  state="$TMP_ROOT/idem/state"; mkdir -p "$state"
  text=$'re-runnable steer\nsecond line'
  r1=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent write failed"
  [ "$r1" = "$state/t1.inbox/001.msg" ] || fail "first idempotent write should create 001.msg, got $r1"
  # Re-running the same enqueue (the safe recovery after an ambiguous remote
  # transport failure) lands on the SAME record, never a duplicate.
  r2=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent re-run failed"
  [ "$r2" = "$r1" ] || fail "an identical re-run should return the existing record, got $r2"
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "an identical re-run must not enqueue a duplicate, found $count records"
  # A different body - two logical requests differ at least by their embedded
  # correlation token - still enqueues normally.
  r3=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 $'re-runnable steer\nsecond line changed') \
    || fail "idempotent write of a different body failed"
  [ "$r3" = "$state/t1.inbox/002.msg" ] || fail "a different body should enqueue a new record, got $r3"
  # A body the worker already acknowledged still dedups: the re-run reports
  # the handled record rather than re-delivering an instruction that was
  # already acted on.
  mv "$r1" "$state/t1.inbox/handled/"
  r4=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "idempotent re-run after the ack failed"
  [ "$r4" = "$state/t1.inbox/handled/001.msg" ] \
    || fail "a re-run of an acknowledged steer should land on the handled record, got $r4"
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "a re-run of an acknowledged steer must not re-enqueue it, found $count unhandled records"
  pass "inbox: the idempotent enqueue dedups an exact re-run onto the same record, handled or not"
}

test_idempotent_write_follows_concurrent_ack() {
  local state rec result count text
  state="$TMP_ROOT/idem-ack-race/state"; mkdir -p "$state"
  text="acknowledge while dedup scans"
  rec=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "$text") \
    || fail "race fixture write failed"
  result=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    eval "$(declare -f fm_task_inbox_body | sed "1s/fm_task_inbox_body/_original_fm_task_inbox_body/")"
    fm_task_inbox_body() {
      candidate=$1
      case "$candidate" in
        */handled/*) ;;
        *) mv "$candidate" "${candidate%/*}/handled/" || return 1
           candidate="${candidate%/*}/handled/${candidate##*/}" ;;
      esac
      _original_fm_task_inbox_body "$candidate"
    }
    fm_task_inbox_write_idempotent "$2" t1 "$3"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$state" "$text") \
    || fail "idempotent enqueue failed while acknowledgement moved its candidate"
  [ "$result" = "$state/t1.inbox/handled/${rec##*/}" ] \
    || fail "dedup did not follow the concurrently acknowledged record: $result"
  count=$(find "$state/t1.inbox" -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 1 ] || fail "acknowledgement racing dedup created a duplicate record"
  pass "inbox: idempotent enqueue follows a record concurrently moved to handled"
}

test_handled_mv_dedups_by_sequence() {
  local state r1 r2 oldest r3
  state="$TMP_ROOT/dedup/state"; mkdir -p "$state"
  r1=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "first")
  r2=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "second")
  [ "$r2" = "$state/t1.inbox/002.msg" ] || fail "second record should be 002.msg, got $r2"
  oldest=$(inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1)
  [ "$oldest" = "$r1" ] || fail "oldest unhandled should be 001, got $oldest"
  mv "$r1" "$state/t1.inbox/handled/"
  oldest=$(inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1)
  [ "$oldest" = "$r2" ] || fail "after the ack mv the oldest should advance to 002, got $oldest"
  # Re-acking the same message is a no-op: the record is already retired and
  # nothing re-lists it as unhandled.
  mv "$state/t1.inbox/001.msg" "$state/t1.inbox/handled/" 2>/dev/null \
    && fail "a second mv of an acked record should find nothing to move"
  mv "$r2" "$state/t1.inbox/handled/"
  if inbox_lib "$state" fm_task_inbox_oldest_unhandled "$state" t1 >/dev/null; then
    fail "a fully handled inbox should report no unhandled record"
  fi
  # An acknowledged sequence is never reissued, so a message is processed at
  # most once per worker lifetime even if every doorbell is duplicated.
  r3=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "third")
  [ "$r3" = "$state/t1.inbox/003.msg" ] || fail "a handled sequence was reissued: $r3"
  pass "inbox: the handled mv is the idempotent ack and sequences are never reissued"
}

test_concurrent_writers_never_clobber() {
  local state i pids=() count
  state="$TMP_ROOT/race/state"; mkdir -p "$state"
  for i in 1 2 3 4 5 6; do
    inbox_lib "$state" fm_task_inbox_write "$state" t1 "steer number $i" >/dev/null &
    pids+=($!)
  done
  for i in "${pids[@]}"; do
    wait "$i" || fail "a concurrent inbox write failed"
  done
  count=$(find "$state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')
  [ "$count" = 6 ] || fail "6 concurrent writes should yield 6 records, got $count:"$'\n'"$(ls "$state/t1.inbox")"
  for i in 1 2 3 4 5 6; do
    grep -rqF "steer number $i" "$state/t1.inbox" \
      || fail "steer number $i was lost in the concurrent write race"
  done
  pass "inbox: concurrent writers serialize on the sequence lock and lose nothing"
}

test_writer_retries_after_a_vanished_lock_collision() {
  local state fakebin marker rec real_ln
  state="$TMP_ROOT/vanished-lock-race/state"
  fakebin="$TMP_ROOT/vanished-lock-race/fakebin"
  marker="$TMP_ROOT/vanished-lock-race/first-ln-failed"
  mkdir -p "$state" "$fakebin"
  real_ln=$(command -v ln)
  cat > "$fakebin/ln" <<'SH'
#!/usr/bin/env bash
set -u
if [ ! -e "$FM_FAKE_LN_MARKER" ]; then
  : > "$FM_FAKE_LN_MARKER"
  exit 1
fi
exec "$FM_REAL_LN" "$@"
SH
  chmod +x "$fakebin/ln"

  rec=$(PATH="$fakebin:$PATH" FM_REAL_LN="$real_ln" FM_FAKE_LN_MARKER="$marker" \
    inbox_lib "$state" fm_task_inbox_write "$state" t1 "steer after collision") \
    || fail "a writer abandoned an acquisition whose competing lock had already vanished"
  [ -f "$rec" ] || fail "the retry after a vanished lock collision did not write its record"
  pass "inbox: a writer retries when a competing lock vanishes after its failed claim"
}

test_ladder_writes_ignore_vanished_inbox() {
  local state rec
  state="$TMP_ROOT/vanished/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "retired task")
  rm -rf "$state/t1.inbox"
  inbox_lib "$state" fm_task_inbox_record_ring "$state" t1 "$rec" \
    || fail "ring bookkeeping should ignore a concurrently removed inbox"
  inbox_lib "$state" fm_task_inbox_record_escalated "$state" t1 "$rec" \
    || fail "escalation bookkeeping should ignore a concurrently removed inbox"
  [ ! -e "$state/t1.inbox" ] || fail "bookkeeping recreated a retired task inbox"
  pass "inbox: ladder bookkeeping ignores a concurrently removed inbox"
}

test_fire_and_forget_records_never_enter_the_ladder() {
  local state fire tracked action
  state="$TMP_ROOT/fire-and-forget/state"; mkdir -p "$state"
  fire=$(inbox_lib "$state" fm_task_inbox_write_idempotent "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a fire-and-forget record entered the re-ring ladder: $action"
  tracked=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tracked steer")
  age_path "$tracked"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "escalate $tracked 0" ] \
    || fail "a fire-and-forget record hid the later tracked steer: $action"
  [ -f "$fire" ] || fail "excluding fire-and-forget from escalation removed its durable record"
  pass "inbox: fire-and-forget records stay durable and outside the ladder"
}

test_fire_and_forget_retry_is_owed_once() {
  local state fire tracked action
  state="$TMP_ROOT/faf-retry/state"; mkdir -p "$state" "$TMP_ROOT/faf-retry/config"
  : > "$TMP_ROOT/faf-retry/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$TMP_ROOT/faf-retry/config"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=3600 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a retry inside grace should be quiet, got: $action"
  age_path "$state/t1.inbox/.retry-ring"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "retry $fire" ] || fail "an aged retry mark should be due its ring, got: $action"
  # An ordinary record's ladder rings the same inbox, so the retry waits behind it.
  tracked=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tracked steer")
  age_path "$tracked"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $tracked" ] || fail "a pending ordinary record should own the ring, got: $action"
  mv "$tracked" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "retry $fire" ] || fail "the retry should resume once the ordinary record is handled, got: $action"
  # Once spent, the record is quiet for good: no second retry and no escalation.
  inbox_lib "$state" fm_task_inbox_clear_retry "$state" t1 "$fire"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a spent retry rang or escalated again: $action"
  # An acknowledged record drops its mark.
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  mv "$fire" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an acknowledged record's retry should be dropped, got: $action"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "an acknowledged record kept its retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "inbox: a fire-and-forget record whose ring did not land is owed exactly one retry"
}

# A retry mark is ignored while config/wait-no-turns is absent.
test_fire_and_forget_retry_is_quiet_without_the_flag() {
  local state fire action
  state="$TMP_ROOT/faf-retry-off/state"; mkdir -p "$state" "$TMP_ROOT/faf-retry-off/config"
  export FM_CONFIG_OVERRIDE="$TMP_ROOT/faf-retry-off/config"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an absent flag still owed a retry ring, got: $action"
  [ -e "$state/t1.inbox/.retry-ring" ] || fail "an absent flag removed a retry mark it should have left"
  unset FM_CONFIG_OVERRIDE
  pass "inbox: without config/wait-no-turns a fire-and-forget retry mark stays quiet"
}

test_ring_ladder_policy() {
  local state rec action
  state="$TMP_ROOT/ladder/state"; mkdir -p "$state"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "do the thing")
  # Within grace: quiet.
  action=$(FM_TASK_INBOX_GRACE_SECS=3600 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a fresh unhandled message inside grace should be quiet, got: $action"
  # Past grace: one ring is due.
  age_path "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "an aged unhandled message should be due a ring, got: $action"
  # A just-recorded ring holds the spacing: quiet until another grace elapses.
  inbox_lib "$state" fm_task_inbox_record_ring "$state" t1 "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a ring within the spacing window should be quiet, got: $action"
  # Backdate the ladder: the next ring becomes due, and at the budget the
  # action turns into a single escalation.
  printf '001.msg\t1\t100\n' > "$state/t1.inbox/.ring-state"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "an aged ladder should ring again, got: $action"
  printf '001.msg\t3\t100\n' > "$state/t1.inbox/.ring-state"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "escalate $rec 3" ] || fail "a spent ring budget should escalate, got: $action"
  # Escalation fires at most once per message.
  inbox_lib "$state" fm_task_inbox_record_escalated "$state" t1 "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "an escalated message should stay quiet for recovery, got: $action"
  # The acknowledgement resets the ladder: the next message starts fresh.
  mv "$rec" "$state/t1.inbox/handled/"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = quiet ] || fail "a handled inbox should be quiet, got: $action"
  [ ! -e "$state/t1.inbox/.escalated" ] || fail "the ack should clear the escalation marker"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "next thing")
  age_path "$rec"
  action=$(FM_TASK_INBOX_GRACE_SECS=60 FM_TASK_INBOX_RING_MAX=3 inbox_lib "$state" fm_task_inbox_due_action "$state" t1)
  [ "$action" = "ring $rec" ] || fail "the next message should start a fresh ladder, got: $action"
  pass "inbox: the re-ring ladder paces by grace, escalates once, and resets on ack"
}

setup_watch_case() {  # <name> -> echoes case dir; state in <dir>/state
  local name=$1 dir
  dir="$TMP_ROOT/$name"
  mkdir -p "$dir/state"
  make_watch_stubs "$dir" >/dev/null
  fm_test_write_herdr_meta "$dir/state/t1.meta" t1 "kind=ship" "harness=agy"
  printf '%s\n' "$dir"
}

idle_capture() {  # <dir>
  printf '╭────╮\n│    │\n╰────╯\n' > "$1/idle.capture"
  printf '%s\n' "$1/idle.capture"
}

test_watcher_rerings_idle_pane_quietly() {
  local dir state out log pid rec
  dir=$(setup_watch_case rering)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  local i=0
  while [ "$i" -lt 100 ]; do
    grep -qF 'Firstmate instruction waiting' "$log" 2>/dev/null && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  grep -qF "Firstmate instruction waiting: list \"\$FM_TASK_INBOX\"/*.msg in inbox 't1.inbox'" "$log" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never re-rang the doorbell:"$'\n'"$(cat "$log")"; }
  kill -0 "$pid" 2>/dev/null \
    || fail "a healthy re-ring must not wake firstmate (watcher exited):"$'\n'"$(cat "$out")"
  [ ! -s "$state/.wake-queue" ] \
    || { kill "$pid" 2>/dev/null; fail "a healthy re-ring queued a wake:"$'\n'"$(cat "$state/.wake-queue")"; }
  # The acknowledgement silences the ladder: no further doorbells after the mv.
  mv "$rec" "$state/t1.inbox/handled/"
  sleep 2.5
  : > "$log"
  sleep 2.5
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  [ ! -s "$log" ] || fail "the watcher kept ringing after the ack:"$'\n'"$(cat "$log")"
  pass "watcher: an unhandled aged message on an idle pane re-rings without waking firstmate, and the ack silences it"
}

# A fresh process for each check proves the busy budget survives watcher restarts.
busy_steer_check() {  # <case-dir> [capture] [busy-max]
  PATH="$1/fakebin:$PATH" FM_STATE_OVERRIDE="$1/state" FM_SEND_LOG="$1/send.log" \
    FM_FAKE_PANE_CAPTURE="${2:-$1/busy.capture}" \
    FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_BUSY_MAX="${3-2}" \
    bash -c '. "$1" && inbox_steer_check fm-test:wt1:p1 t1' _ "$WATCH" > "$1/check.out" 2>&1
}

busy_case() {
  local dir rec
  dir=$(setup_watch_case "$1")
  printf 'some output\nesc to cancel\n' > "$dir/busy.capture"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "please continue")
  age_path "$rec"
  printf '%s' "$dir"
}

test_watcher_waits_on_busy_pane() {
  local dir wakes
  dir=$(busy_case busywait)
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "first busy deferral must wait"
  busy_steer_check "$dir"
  grep -q 'stuck-busy' "$dir/state/.wake-queue" \
    || fail "consecutive busy deferrals did not escalate across watcher restart"
  [ ! -s "$dir/send.log" ] || fail "busy escalation typed into the pane"
  wakes=$(wc -l < "$dir/state/.wake-queue")
  busy_steer_check "$dir"
  [ "$(wc -l < "$dir/state/.wake-queue")" = "$wakes" ] || fail "busy escalation repeated"
  [ -f "$dir/state/t1.inbox/001.msg" ] || fail "busy escalation lost the steer"
  pass "watcher: busy deferrals survive restart, escalate once at the bound, and never type"
}

test_watcher_receipt_suppresses_idle_and_busy_alerts() {
  local dir rec capture queue action
  dir=$(busy_case receipt-suppresses)
  rec="$dir/state/t1.inbox/001.msg"
  queue="$dir/state/.wake-queue"
  capture=$(idle_capture "$dir")
  # Prior ring and busy bookkeeping for 001.msg should clear once the worker
  # writes the read receipt.
  FM_TASK_INBOX_RING_MAX=5 busy_steer_check "$dir" "$capture"
  grep -qF 'Firstmate instruction waiting' "$dir/send.log" \
    || fail "unread 001.msg did not receive its initial re-ring"
  : > "$dir/send.log"
  busy_steer_check "$dir"
  [ -f "$dir/state/t1.inbox/.ring-state" ] && [ -f "$dir/state/t1.inbox/.busy-state" ] \
    || fail "fixture did not seed prior ladder and busy bookkeeping"

  : > "$dir/state/t1.inbox/handled/001.msg.read"
  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=0 \
    inbox_lib "$dir/state" fm_task_inbox_due_action "$dir/state" t1)
  [ "$action" = quiet ] || fail "a receipted head should be quiet, got: $action"
  [ ! -e "$dir/state/t1.inbox/.ring-state" ] || fail "a receipted head retained stale .ring-state"
  [ ! -e "$dir/state/t1.inbox/.busy-state" ] || fail "a receipted head retained stale .busy-state"

  # Idle prompt with 001.msg + handled/001.msg.read: no duplicate doorbell and
  # no false unread escalation.
  FM_TASK_INBOX_RING_MAX=1 busy_steer_check "$dir" "$capture"
  FM_TASK_INBOX_RING_MAX=0 busy_steer_check "$dir" "$capture"
  [ ! -s "$dir/send.log" ] || fail "idle watcher re-rang a receipted instruction:"$'\n'"$(cat "$dir/send.log")"
  [ ! -s "$queue" ] || fail "idle watcher escalated a receipted instruction:"$'\n'"$(cat "$queue")"
  [ ! -e "$dir/state/t1.inbox/.escalated" ] || fail "idle suppression wrote .escalated"
  [ -f "$rec" ] || fail "the read receipt removed the pending instruction"

  # Busy pane with 001.msg + handled/001.msg.read: PR #80 stuck-busy
  # suppression still holds.
  busy_steer_check "$dir"
  busy_steer_check "$dir"
  [ ! -s "$dir/send.log" ] || fail "busy watcher typed into pane for receipted instruction"
  [ ! -s "$queue" ] || fail "busy watcher raised stuck-busy for receipted instruction:"$'\n'"$(cat "$queue")"
  [ ! -e "$dir/state/t1.inbox/.escalated" ] || fail "busy suppression wrote .escalated"
  [ -f "$rec" ] || fail "busy check removed the pending instruction"
  pass "watcher: a read receipt clears ladder state and suppresses both idle re-rings and unread alerts"
}

test_watcher_unread_successor_behind_receipted_head() {
  local mode=$1 dir first next capture queue action
  dir=$(busy_case "unread-successor-$mode")
  first="$dir/state/t1.inbox/001.msg"
  queue="$dir/state/.wake-queue"
  capture=$(idle_capture "$dir")
  : > "$dir/state/t1.inbox/handled/001.msg.read"
  next=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "later unread instruction")
  age_path "$next"

  action=$(FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=1 \
    inbox_lib "$dir/state" fm_task_inbox_due_action "$dir/state" t1)
  [ "$action" = "ring $next" ] || fail "receipted 001.msg masked unread 002.msg: $action"

  case "$mode" in
    idle)
      FM_TASK_INBOX_RING_MAX=1 busy_steer_check "$dir" "$capture"
      grep -qF 'Firstmate instruction waiting' "$dir/send.log" \
        || fail "idle watcher did not ring unread 002.msg behind receipted 001.msg"
      [ "$(cut -f1 "$dir/state/t1.inbox/.ring-state")" = "${next##*/}" ] \
        || fail "ring ladder tracked the wrong record"
      [ ! -s "$queue" ] || fail "idle watcher escalated 002.msg before spending its ring budget"

      FM_TASK_INBOX_RING_MAX=1 busy_steer_check "$dir" "$capture"
      grep -qF "$next still unhandled after 1 doorbell delivery attempts with an idle pane" "$queue" \
        || fail "idle watcher did not escalate unread 002.msg:"$'\n'"$(cat "$queue")"
      [ "$(cat "$dir/state/t1.inbox/.escalated")" = "${next##*/}" ] \
        || fail "idle escalation did not record 002.msg"

      # A follow-up poll (alive or dead) must not repeat or ping-pong onto 001.msg.
      FM_TASK_INBOX_RING_MAX=1 busy_steer_check "$dir" "$capture"
      FM_FAKE_PANE_AGENT=zsh busy_steer_check "$dir" "$capture"
      [ "$(wc -l < "$queue" | tr -d ' ')" = 1 ] \
        || fail "watcher re-escalated or ping-ponged onto 001.msg:"$'\n'"$(cat "$queue")"
      ;;
    busy)
      busy_steer_check "$dir"
      [ ! -s "$queue" ] || fail "first busy deferral for unread 002.msg escalated early"
      [ "$(cut -f1 "$dir/state/t1.inbox/.busy-state")" = "${next##*/}" ] \
        || fail "busy tracker did not track unread 002.msg"
      busy_steer_check "$dir"
      grep -qF "stuck-busy after 2 consecutive busy-deferred due doorbells; $next stays unhandled" "$queue" \
        || fail "busy watcher did not escalate unread 002.msg:"$'\n'"$(cat "$queue")"
      [ ! -s "$dir/send.log" ] || fail "busy watcher typed into pane"
      [ "$(cat "$dir/state/t1.inbox/.escalated")" = "${next##*/}" ] \
        || fail "busy escalation did not record 002.msg"
      busy_steer_check "$dir"
      [ "$(wc -l < "$queue" | tr -d ' ')" = 1 ] || fail "busy watcher escalated 002.msg twice"
      ;;
  esac
  [ -f "$first" ] && [ -f "$next" ] || fail "$mode check removed pending records"
  pass "watcher: $mode tracks, rings, and escalates unread 002.msg behind receipted 001.msg"
}

test_watcher_recovers_receipted_unavailable_endpoint() {
  local mode=$1 dir rec capture queue agent='' missing=0
  dir=$(busy_case "receipted-unavailable-$mode")
  rec="$dir/state/t1.inbox/001.msg"
  queue="$dir/state/.wake-queue"
  capture=$(idle_capture "$dir")
  : > "${rec%/*}/handled/${rec##*/}.read"
  case "$mode" in
    dead) agent=zsh ;;
    missing) missing=1 ;;
  esac
  FM_FAKE_PANE_AGENT="$agent" FM_FAKE_PANE_MISSING="$missing" busy_steer_check "$dir" "$capture"
  grep -qF 'pending firstmate instruction:' "$queue" || fail "$mode recovery mislabeled a receipted instruction"
  grep -qF 'agent has exited' "$queue" || fail "a receipt prevented $mode unavailable-worker recovery"
  grep -qF "$rec" "$queue" || fail "$mode recovery did not identify the pending instruction"
  [ ! -s "$dir/send.log" ] || fail "$mode unavailable recovery attempted delivery"
  [ -f "$rec" ] || fail "$mode recovery removed the pending instruction"
  [ "$(cat "${rec%/*}/.escalated")" = "${rec##*/}" ] || fail "$mode recovery did not record .escalated"
  FM_FAKE_PANE_AGENT="$agent" FM_FAKE_PANE_MISSING="$missing" FM_TASK_INBOX_RING_MAX=0 \
    busy_steer_check "$dir" "$capture"
  [ "$(wc -l < "$queue" | tr -d ' ')" = 1 ] || fail "$mode recovery escalated twice"
  pass "watcher: $mode endpoint recovery still surfaces a receipted pending instruction once"
}

test_watcher_receipt_during_check() {
  local mode=$1 dir rec queue ring_max=0
  dir=$(busy_case "late-receipt-$mode")
  rec="$dir/state/t1.inbox/001.msg"
  queue="$dir/state/.wake-queue"
  case "$mode" in
    idle-ring|ring-preflight) ring_max=1 ;;
    pending-current|pending-legacy)
      ring_max=1
      printf 'existing doorbell' > "$dir/fakebin/.herdr-composer"
      ;;
    retry-preflight)
      mv "$rec" "${rec%/*}/handled/"
      rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "retry instruction" fire-and-forget)
      inbox_lib "$dir/state" fm_task_inbox_mark_retry "$dir/state" t1 "$rec"
      mkdir "$dir/config"
      : > "$dir/config/wait-no-turns"
      ;;
  esac
  PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$dir/state" FM_SEND_LOG="$dir/send.log" \
    FM_CONFIG_OVERRIDE="$dir/config" \
    FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX="$ring_max" FM_TASK_INBOX_BUSY_MAX=2 \
    bash -c '
      . "$1"
      mode=$2 receipt=$3
      fm_backend_agent_state() { return 0; }
      case "$mode" in
        busy|busy-error)
          watcher_capture() { WATCHER_CAPTURE=; }
          window_is_busy() { return 0; }
          fm_task_inbox_record_busy() {
            : > "$receipt"
            [ "$mode" != busy-error ] || return 1
            printf 2
          }
          ;;
        idle-ring|idle-escalate)
          watcher_capture() {
            : > "$receipt"
            WATCHER_CAPTURE=
          }
          window_is_busy() { return 1; }
          ;;
        ring-preflight|retry-preflight)
          watcher_capture() { WATCHER_CAPTURE=; }
          window_is_busy() { return 1; }
          fm_backend_source herdr || exit 1
          fm_backend_composer_state() { printf empty; }
          fm_backend_herdr_agent_identity_raw() { : > "$receipt"; }
          ;;
        pending-current|pending-legacy)
          watcher_capture() { WATCHER_CAPTURE=; }
          window_is_busy() { return 1; }
          fm_backend_composer_state() { printf pending; }
          fm_task_inbox_composer_holds() {
            case "$mode:$3" in
              pending-current:*"touch "*|pending-legacy:*"your "*) return 0 ;;
              *) return 1 ;;
            esac
          }
          fm_backend_busy_state() { : > "$receipt"; printf idle; }
          ;;
      esac
      inbox_steer_check fm-test:wt1:p1 t1
    ' _ "$WATCH" "$mode" "${rec%/*}/handled/${rec##*/}.read" > "$dir/check.out" 2>&1 \
    || fail "$mode watcher check failed: $(cat "$dir/check.out")"
  [ -f "${rec%/*}/handled/${rec##*/}.read" ] || fail "$mode did not create a late receipt"
  [ -f "$rec" ] || fail "$mode receipt completed the instruction"
  case "$mode" in
    pending-*) [ -s "$dir/fakebin/.herdr-composer" ] || fail "$mode submitted the existing doorbell" ;;
  esac
  case "$mode" in
    busy-error)
      grep -qF 'fm-test:wt1:p1 (steering-inbox busy bookkeeping unwritable:' "$queue" \
        || fail "receipt hid or relabeled the busy bookkeeping failure"
      [ "$(cat "${rec%/*}/.escalated")" = "${rec##*/}" ] || fail "$mode did not mark escalation"
      ;;
    *)
      [ ! -s "$dir/send.log" ] || fail "$mode typed a doorbell after the receipt arrived"
      [ ! -s "$queue" ] || fail "$mode alerted after the receipt arrived"
      [ ! -e "$queue.seq" ] || fail "suppression allocated a wake sequence"
      [ ! -e "$dir/state/.watcher-down" ] || fail "suppression published a recovery marker"
      [ ! -e "${rec%/*}/.escalated" ] || fail "$mode marked escalation after the receipt arrived"
      [ ! -e "${rec%/*}/.ring-state" ] || fail "$mode recorded a ring after the receipt arrived"
      [ ! -e "${rec%/*}/.retry-ring" ] || fail "$mode left a retry mark after the receipt arrived"
      ;;
  esac
  pass "watcher: $mode accounts for a receipt written after candidate selection"
}

test_watcher_receipt_after_typing() {
  local receipt_at=$1 draft=$2 harness=$3 dir state rec receipt composer
  local edit=${4:-} width=240 clear_replacement='' expected='' clears=0 doorbell
  dir=$(setup_watch_case "late-typed-$receipt_at-$harness-${edit:-${draft:+replaced}}")
  state="$dir/state"
  composer="$dir/composer"
  make_composer_stub "$dir" "$harness"
  fm_test_write_herdr_meta "$state/t1.meta" t1 "kind=ship" "harness=$harness"
  mkdir "$dir/config"
  : > "$composer"
  : > "$dir/send.log"
  if [ "$receipt_at" = retry ]; then
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "retry instruction" fire-and-forget)
    inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$rec"
    : > "$dir/config/wait-no-turns"
    printf '1\n' > "$dir/drops"
  else
    rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "tracked instruction")
    printf '0\n' > "$dir/drops"
  fi
  receipt="${rec%/*}/handled/${rec##*/}.read"
  doorbell=$(inbox_lib "$state" fm_task_inbox_doorbell_line "$rec")
  case "$edit" in
    newline) draft=${doorbell/ /$'\n'} ;;
    wrapped) width=60 ;;
    between-clears) clear_replacement=$'replacement draft\non two rows' ;;
  esac
  expected=$draft
  if [ "$edit" = wrapped ]; then
    expected=$doorbell
  elif [ -n "$clear_replacement" ]; then
    expected=$clear_replacement
    clears=1
  elif [ -z "$draft" ]; then
    clears=1
  fi
  : > "$dir/clear.log"
  FM_CONFIG_OVERRIDE="$dir/config" FM_FAKE_COMPOSER="$composer" \
    FM_FAKE_COMPOSER_HARNESS="$harness" FM_FAKE_DROP_ENTERS="$dir/drops" \
    FM_FAKE_RECEIPT_AT="$receipt_at" FM_FAKE_RECEIPT="$receipt" FM_FAKE_REPLACEMENT_DRAFT="$draft" \
    FM_FAKE_COMPOSER_WIDTH="$width" FM_FAKE_CLEAR_LOG="$dir/clear.log" FM_FAKE_CLEAR_REPLACEMENT="$clear_replacement" \
    busy_steer_check "$dir" "$(idle_capture "$dir")" \
    || fail "$receipt_at watcher check failed: $(cat "$dir/check.out")"
  [ -f "$receipt" ] && [ -f "$rec" ] || fail "$receipt_at did not receipt a still-pending record"
  [ ! -s "$dir/send.log" ] || fail "$receipt_at submitted a draft after the receipt"
  [ "$(cat "$composer")" = "$expected" ] || fail "${edit:-$receipt_at} mishandled the staged composer content"
  [ "$(wc -l < "$dir/clear.log" | tr -d ' ')" = "$clears" ] || fail "${edit:-$receipt_at} sent an unexpected Ctrl+U"
  [ ! -e "${rec%/*}/.ring-state" ] || fail "$receipt_at advanced the ladder after cancellation"
  [ ! -e "${rec%/*}/.retry-ring" ] || fail "$receipt_at left the canceled retry due"
  [ ! -s "$state/.wake-queue" ] || fail "$receipt_at queued a wake after cancellation"
  pass "watcher: $harness suppresses Enter on a receipt at $receipt_at and preserves unrelated text"
}

claude_busy_case() {  # <name>
  local dir
  dir=$(setup_watch_case "$1")
  fm_test_write_herdr_meta "$dir/state/t1.meta" t1 "kind=ship" "harness=claude"
  "$ROOT/bin/fm-busy-event.sh" arm "$dir/state" t1 --state idle >/dev/null \
    || fail "could not arm the busy record"
  printf 'working on it\n' > "$dir/busy.capture"
  printf '%s' "$dir"
}
test_watcher_submitted_doorbell_still_spends_busy_budget() {
  local dir rec
  dir=$(claude_busy_case busy-submitted-doorbell)
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "please continue")
  perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1] or exit 1' "$(( $(date +%s) - 5 ))" "$rec" \
    || fail "could not age the steer"
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/state" t1 busy --current-gen --source claude-hook \
    --event inbox-doorbell || fail "could not seed a retained doorbell event"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "first busy deferral must wait"
  busy_steer_check "$dir"
  grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" \
    || fail "the retained submission event masked an unread steer"
  pass "watcher: even a recorded doorbell submission spends the unread busy budget"
}

test_watcher_unrelated_busy_turn_spends_budget() {
  local dir rec
  dir=$(claude_busy_case busy-unrelated-turn)
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "please continue")
  perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1] or exit 1' "$(( $(date +%s) - 5 ))" "$rec" \
    || fail "could not give enqueue and submission distinct timestamps"
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/state" t1 busy --current-gen --source claude-hook \
    --event user-prompt-submit || fail "could not record the unrelated turn"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "first busy deferral must wait"
  busy_steer_check "$dir"
  grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" \
    || fail "unrelated activity exempted an unconfirmed steer from the busy budget"
  pass "watcher: an unrelated typed turn after enqueue spends the busy budget"
}

test_watcher_busy_budget_resets_on_ring_and_ack() {
  local dir rec
  dir=$(busy_case busy-reset)
  busy_steer_check "$dir"
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "idle transition did not ring"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "delivered ring did not reset busy budget"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "next steer")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "ack did not reset busy budget for already queued successor"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  busy_steer_check "$dir"
  [ ! -e "$dir/state/t1.inbox/.busy-state" ] || fail "empty inbox retained busy budget"
  pass "watcher: delivery and acknowledgement reset the durable busy budget"
}

test_watcher_busy_bookkeeping_failure_surfaces() {
  local dir
  dir=$(busy_case busy-unwritable)
  mkdir "$dir/state/t1.inbox/.busy-state"
  busy_steer_check "$dir"
  grep -q 'bookkeeping unwritable' "$dir/state/.wake-queue" \
    || fail "unwritable busy budget silently deferred forever"
  [ ! -s "$dir/send.log" ] || fail "bookkeeping failure typed into busy pane"
  pass "watcher: unwritable busy bookkeeping surfaces without typing"
}

# Fail only the busy-state unlink, leaving reads and escalation-marker writes
# available. Unlike directory permissions, this fault also works as root in CI.
block_busy_reset() {  # <case-dir>
  local real_rm
  real_rm=$(command -v rm)
  cat > "$1/fakebin/rm" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in */t1.inbox/.busy-state) exit 1 ;; esac
done
exec "$real_rm" "\$@"
SH
  chmod +x "$1/fakebin/rm"
}

test_watcher_successor_busy_reset_failure_surfaces() {
  local mode=$1 dir rec check capture
  dir=$(busy_case "successor-reset-failure-$mode")
  busy_steer_check "$dir"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "queued successor")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  block_busy_reset "$dir"
  capture=$(idle_capture "$dir")
  [ "$mode" != busy ] || capture="$dir/busy.capture"
  for check in 1 2 3; do
    busy_steer_check "$dir" "$capture"
    if [ "$mode" = busy ] && [ "$check" = 1 ]; then
      [ ! -s "$dir/state/.wake-queue" ] || fail "successor inherited its predecessor's busy count"
      continue
    fi
    [ "$(wc -l < "$dir/state/.wake-queue" 2>/dev/null | tr -d ' ')" = 1 ] \
      || fail "$mode successor must surface once, including check $check"
  done
  [ "$(cat "$dir/state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "reset failure did not mark the successor as escalated"
  case "$mode" in
    idle)
      grep -q 'steering-inbox busy bookkeeping unwritable' "$dir/state/.wake-queue" || fail "successor lost the reset failure reason"
      [ "$(cut -f1 "$dir/state/t1.inbox/.busy-state")" = 001.msg ] || fail "successor fixture did not retain predecessor state"
      ;;
    busy)
      grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" || fail "successor did not get its own busy budget"
      ;;
  esac
  [ ! -s "$dir/send.log" ] || fail "reset failure tried delivery before reporting the error"
  [ -f "$rec" ] || fail "reset failure lost the queued successor"
  pass "watcher: $mode successor surfaces once despite unremovable predecessor bookkeeping"
}

test_watcher_nonbusy_reset_failure_escalates_once() {
  local mode=$1 dir rec capture check
  dir=$(busy_case "reset-failure-$mode")
  rec="$dir/state/t1.inbox/001.msg"
  busy_steer_check "$dir"
  block_busy_reset "$dir"
  capture=$(idle_capture "$dir")
  if [ "$mode" = protected ]; then
    printf '╭──────────────────╮\n│ captain draft    │\n╰──────────────────╯\n' > "$capture"
  fi
  for check in 1 2 3; do
    busy_steer_check "$dir" "$capture"
    [ "$(grep -cF 'fm-test:wt1:p1 (steering-inbox busy bookkeeping unwritable:' "$dir/state/.wake-queue" 2>/dev/null)" = 1 ] \
      || fail "$mode reset failure repeated or lost its wake on check $check"
  done
  [ "$(cat "$dir/state/t1.inbox/.escalated")" = 001.msg ] || fail "$mode reset failure was not marked escalated"
  [ ! -s "$dir/send.log" ] || fail "$mode reset failure typed into the pane"
  [ -f "$rec" ] || fail "$mode reset failure lost the unhandled instruction"
  # The marker belongs to this record, not the next one after repair and ack.
  rm "$dir/fakebin/rm"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "after repair")
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "$mode repair did not restore delivery"
  [ "$(cut -f1 "$dir/state/t1.inbox/.ring-state")" = "${rec##*/}" ] || fail "$mode repair lost the delivery ladder"
  pass "watcher: persistent $mode busy-reset failure escalates once and later instructions still deliver"
}

test_watcher_busy_limit_validation() {
  local limit=$1 expected=$2 dir check
  dir=$(busy_case "busy-limit-$limit")
  for ((check=1; check<expected; check++)); do
    busy_steer_check "$dir" "$dir/busy.capture" "$limit"
    [ ! -s "$dir/state/.wake-queue" ] || fail "busy limit '$limit' escalated early at $check"
  done
  busy_steer_check "$dir" "$dir/busy.capture" "$limit"
  grep -q "stuck-busy after $expected consecutive" "$dir/state/.wake-queue" 2>/dev/null \
    || fail "busy limit '$limit' did not escalate at $expected"
  busy_steer_check "$dir" "$dir/busy.capture" "$limit"
  [ "$(wc -l < "$dir/state/.wake-queue" | tr -d ' ')" = 1 ] || fail "busy limit '$limit' repeated escalation"
  [ ! -s "$dir/send.log" ] || fail "busy limit '$limit' typed into the pane"
  pass "watcher: busy limit '$limit' escalates exactly once at $expected"
}

test_watcher_retry_ignores_busy_reset_failure() {
  local dir rec check
  dir=$(busy_case retry-reset-failure)
  busy_steer_check "$dir"
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "one-shot steer" fire-and-forget)
  inbox_lib "$dir/state" fm_task_inbox_mark_retry "$dir/state" t1 "$rec"
  block_busy_reset "$dir"
  for check in 1 2 3; do
    FM_CONFIG_OVERRIDE="$dir/config" busy_steer_check "$dir" "$(idle_capture "$dir")"
    [ ! -s "$dir/state/.wake-queue" ] || fail "fire-and-forget retry escalated a busy reset failure on check $check"
  done
  [ "$(grep -c 'Firstmate instruction waiting' "$dir/send.log")" = 1 ] || fail "fire-and-forget retry did not ring exactly once"
  [ ! -e "$dir/state/t1.inbox/.retry-ring" ] || fail "fire-and-forget retry kept its retry mark"
  [ ! -e "$dir/state/t1.inbox/.escalated" ] || fail "fire-and-forget retry entered escalation"
  [ -f "$rec" ] || fail "fire-and-forget retry lost its instruction"
  pass "watcher: unremovable obsolete busy state does not block or escalate a fire-and-forget retry"
}

test_watcher_successor_escalation_stays_quiet() {
  local mode=$1 dir rec agent='' missing=0 check
  dir=$(busy_case "successor-$mode")
  busy_steer_check "$dir" "$(idle_capture "$dir")"
  grep -q 'Firstmate instruction waiting' "$dir/send.log" || fail "predecessor did not ring"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "queued successor")
  mv "$dir/state/t1.inbox/001.msg" "$dir/state/t1.inbox/handled/"
  case "$mode" in
    busy)
      busy_steer_check "$dir"
      [ ! -s "$dir/state/.wake-queue" ] || fail "successor escalated on its first busy check"
      ;;
    dead) agent=zsh ;;
    missing) missing=1 ;;
    unwritable) mkdir "$dir/state/t1.inbox/.busy-state" ;;
  esac
  FM_FAKE_PANE_AGENT="$agent" FM_FAKE_PANE_MISSING="$missing" busy_steer_check "$dir"
  grep -qF "$rec" "$dir/state/.wake-queue" || fail "$mode successor did not escalate"
  for check in 1 2 3; do
    FM_FAKE_PANE_AGENT="$agent" FM_FAKE_PANE_MISSING="$missing" busy_steer_check "$dir"
    [ "$(wc -l < "$dir/state/.wake-queue" | tr -d ' ')" = 1 ] \
      || fail "$mode successor escalation repeated on check $check with stale predecessor ring history"
  done
  [ "$(cut -f1 "$dir/state/t1.inbox/.ring-state")" = 001.msg ] \
    || fail "$mode successor changed the predecessor's delivery history"
  [ "$(wc -l < "$dir/send.log" | tr -d ' ')" = 1 ] || fail "$mode successor was typed into"
  [ -f "$rec" ] || fail "$mode successor lost its unhandled instruction"
  mv "$rec" "$dir/state/t1.inbox/handled/"
  rec=$(inbox_lib "$dir/state" fm_task_inbox_write "$dir/state" t1 "next instruction")
  [ "$(FM_TASK_INBOX_GRACE_SECS=0 inbox_lib "$dir/state" fm_task_inbox_due_action "$dir/state" t1)" = "ring $rec" ] \
    || fail "$mode successor escalation suppressed the next instruction"
  pass "watcher: $mode successor escalates once despite stale predecessor ring history"
}

test_watcher_nonbusy_attempt_resets_busy_streak() {
  local mode=$1 dir capture send_fail=0
  dir=$(busy_case "busy-reset-$mode")
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "$mode first busy check escalated"
  capture=$(idle_capture "$dir")
  case "$mode" in
    protected)
      printf '╭──────────────────╮\n│ captain draft    │\n╰──────────────────╯\n' > "$capture"
      ;;
    failed) send_fail=1 ;;
  esac
  FM_FAKE_PANE_SEND_FAIL="$send_fail" busy_steer_check "$dir" "$capture"
  case "$mode" in
    protected) [ ! -s "$dir/send.log" ] || fail "protected composer was typed into" ;;
    failed) grep -q '^send failed$' "$dir/send.log" || fail "delivery failure was not exercised" ;;
  esac
  [ "$(cut -f2 "$dir/state/t1.inbox/.ring-state")" = 1 ] \
    || fail "$mode delivery did not consume one ordinary attempt"
  busy_steer_check "$dir"
  [ ! -s "$dir/state/.wake-queue" ] || fail "$mode non-busy delivery did not reset the busy streak"
  busy_steer_check "$dir"
  grep -q 'stuck-busy after 2 consecutive' "$dir/state/.wake-queue" \
    || fail "$mode fresh busy streak did not escalate at the bound"
  [ "$(cut -f2 "$dir/state/t1.inbox/.ring-state")" = 1 ] \
    || fail "$mode busy checks changed the ordinary attempt ladder"
  [ -f "$dir/state/t1.inbox/001.msg" ] || fail "$mode lost the unhandled instruction"
  pass "watcher: a non-busy $mode delivery breaks the busy streak and preserves the attempt ladder"
}

test_watcher_quiet_on_healthy_inbox() {
  local dir state out log pid
  dir=$(setup_watch_case healthy)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  mkdir -p "$state/t1.inbox/handled"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  sleep 4
  kill -0 "$pid" 2>/dev/null || fail "the watcher exited on a healthy empty inbox:"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  [ ! -s "$log" ] || fail "an empty inbox rang a doorbell:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] || fail "an empty inbox queued a wake:"$'\n'"$(cat "$state/.wake-queue")"
  pass "watcher: a healthy or empty inbox stays completely silent"
}

test_watcher_ack_silences_unwritable_ladder() {
  local dir state out log pid rec rings i=0
  dir=$(setup_watch_case ack-unwritable-ladder)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  mkdir "$state/t1.inbox/.ring-state"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_ACK_RECORD="$rec" FM_TASK_INBOX_RING_MAX=99
  pid=$!
  while [ "$i" -lt 100 ]; do
    [ -f "$state/t1.inbox/handled/001.msg" ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  [ -f "$state/t1.inbox/handled/001.msg" ] \
    || { kill "$pid" 2>/dev/null; fail "the doorbell stub did not acknowledge the record"; }
  sleep 2
  kill -0 "$pid" 2>/dev/null \
    || fail "the watcher escalated ladder failure after the record was acknowledged:"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "acknowledgement should silence retries, got $rings doorbells:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] \
    || fail "an acknowledged record queued a bookkeeping wake:"$'\n'"$(cat "$state/.wake-queue")"
  pass "watcher: acknowledgement silences an unwritable ladder without a stale wake"
}

test_watcher_surfaces_unwritable_ladder() {
  local dir state out log pid rec rings wakes
  dir=$(setup_watch_case unwritable-ladder)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  mkdir "$state/t1.inbox/.ring-state"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher silently retried with unwritable ladder bookkeeping"; }
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected one doorbell before the bookkeeping wake, got $rings:"$'\n'"$(cat "$log")"
  wakes=$(grep -cF 'steering-inbox ladder bookkeeping unwritable' "$state/.wake-queue" || true)
  [ "$wakes" = 1 ] \
    || fail "expected exactly one bookkeeping-unwritable stale wake, got $wakes:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "$state/t1.inbox/.ring-state cannot be written" "$state/.wake-queue" \
    || fail "the stale wake did not identify the unwritable ladder:"$'\n'"$(cat "$state/.wake-queue")"
  [ -f "$rec" ] || fail "the unhandled record disappeared during bookkeeping failure"
  grep -qF 'stale:' "$out" \
    || fail "the watcher should exit through the ordinary stale wake:"$'\n'"$(cat "$out")"
  pass "watcher: unwritable ladder bookkeeping surfaces a stale wake after the doorbell"
}

test_watcher_pays_fire_and_forget_retry_once() {
  local dir state out log pid fire rings i=0
  dir=$(setup_watch_case faf-retry)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_CONFIG_OVERRIDE="$dir/config" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=1
  pid=$!
  while [ "$i" -lt 100 ]; do
    grep -qF 'Firstmate instruction waiting' "$log" 2>/dev/null && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  sleep 3
  kill -0 "$pid" 2>/dev/null \
    || fail "a fire-and-forget retry must not wake firstmate (watcher exited):"$'\n'"$(cat "$out")"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly one retry ring, got $rings:"$'\n'"$(cat "$log")"
  [ ! -s "$state/.wake-queue" ] || fail "a fire-and-forget retry queued a wake:"$'\n'"$(cat "$state/.wake-queue")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the retry mark"
  [ ! -e "$state/t1.inbox/.ring-state" ] || fail "a fire-and-forget retry entered the re-ring ladder"
  [ -f "$fire" ] || fail "the retry ring removed the durable record"
  pass "watcher: a fire-and-forget record's owed retry rings exactly once and never escalates"
}

# One watcher inbox check against an idle pane, through the production watcher
# functions, so a status log the case writes is not also read as a wake.
steer_check_once() {  # <case-dir>
  PATH="$1/fakebin:$PATH" FM_STATE_OVERRIDE="$1/state" FM_SEND_LOG="$1/send.log" \
    FM_FAKE_PANE_CAPTURE="$(idle_capture "$1")" FM_TASK_INBOX_GRACE_SECS=1 \
    bash -c '. "$1" && inbox_steer_check fm-test:wt1:p1 t1' _ "$WATCH" >/dev/null 2>&1
}

test_watcher_holds_retry_while_the_worker_decides() {
  local dir state log fire rings
  dir=$(setup_watch_case faf-retry-decision)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$dir/config"
  state="$dir/state"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  printf 'needs-decision [key=pick]: ship alpha or beta?\n' > "$state/t1.status"
  steer_check_once "$dir"
  steer_check_once "$dir"
  [ ! -s "$log" ] || fail "the retry rang a worker waiting on its own decision:"$'\n'"$(cat "$log")"
  [ -e "$state/t1.inbox/.retry-ring" ] || fail "the held retry lost its mark"

  printf 'resolved [key=pick]: alpha\n' >> "$state/t1.status"
  steer_check_once "$dir"
  steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly one retry ring once the decision closed, got $rings:"$'\n'"$(cat "$log")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "watcher: a fire-and-forget retry waits out the worker's own decision, then rings once"
}

test_watcher_retry_keeps_a_newer_mark() {
  local dir state log fire newer rings
  dir=$(setup_watch_case faf-retry-newer)
  mkdir -p "$dir/config"
  : > "$dir/config/wait-no-turns"
  export FM_CONFIG_OVERRIDE="$dir/config"
  state="$dir/state"; log="$dir/send.log"; : > "$log"
  fire=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "one-shot steer" fire-and-forget)
  age_path "$fire"
  inbox_lib "$state" fm_task_inbox_mark_retry "$state" t1 "$fire"
  age_path "$state/t1.inbox/.retry-ring"
  newer=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "newer steer" fire-and-forget)
  FM_RING_MARKS_RETRY="$newer" steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected the owed retry to ring once, got $rings:"$'\n'"$(cat "$log")"
  [ "$(cat "$state/t1.inbox/.retry-ring" 2>/dev/null)" = "${newer##*/}" ] \
    || fail "the spent retry removed a newer record's mark written during its ring"
  age_path "$state/t1.inbox/.retry-ring"
  steer_check_once "$dir"
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 2 ] || fail "the newer record's retry did not ring, got $rings:"$'\n'"$(cat "$log")"
  [ ! -e "$state/t1.inbox/.retry-ring" ] || fail "the watcher did not spend the newer retry mark"
  unset FM_CONFIG_OVERRIDE
  pass "watcher: spending a retry keeps a newer record's mark written during its ring"
}

test_watcher_escalates_once_after_budget() {
  local dir state out log pid rec rings
  dir=$(setup_watch_case escalate)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_TASK_INBOX_RING_MAX=1
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never escalated a spent ring budget"; }
  rings=$(grep -cF 'Firstmate instruction waiting' "$log" || true)
  [ "$rings" = 1 ] || fail "expected exactly 1 doorbell before escalation, got $rings:"$'\n'"$(cat "$log")"
  grep -qF 'unread firstmate instruction' "$state/.wake-queue" \
    || fail "the escalation should queue a stale wake naming the unread instruction:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "$rec" "$state/.wake-queue" \
    || fail "the stale wake should name the record path:"$'\n'"$(cat "$state/.wake-queue")"
  [ "$(grep -cF 'unread firstmate instruction' "$state/.wake-queue")" = 1 ] \
    || fail "the escalation must fire exactly once:"$'\n'"$(cat "$state/.wake-queue")"
  grep -qF 'stale:' "$out" || fail "the watcher should exit through the ordinary stale wake:"$'\n'"$(cat "$out")"
  pass "watcher: a spent ring budget emits exactly one ordinary stale wake for recovery"
}

test_watcher_dead_pane_escalates_once_without_ringing() {
  local dir state out log pid rec
  dir=$(setup_watch_case dead-pane)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$(idle_capture "$dir")" \
    FM_FAKE_PANE_AGENT=zsh FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "the watcher never surfaced a dead pane's unhandled instruction"; }
  [ ! -s "$log" ] || fail "a dead pane was typed into:"$'\n'"$(cat "$log")"
  [ "$(grep -cF 'pending firstmate instruction' "$state/.wake-queue" 2>/dev/null || true)" = 1 ] \
    || fail "a dead pane should surface exactly one stale wake:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  grep -qF "agent has exited" "$state/.wake-queue" \
    || fail "the stale wake should say the agent has exited:"$'\n'"$(cat "$state/.wake-queue")"
  grep -qF "$rec" "$state/.wake-queue" || fail "the stale wake should name the record path"
  [ -f "$rec" ] || fail "the durable record must survive for recovery"
  [ "$(cat "$state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "the escalation marker should suppress further surfacing of this record"
  [ ! -e "$state/t1.inbox/.ring-state" ] || fail "a dead pane must not enter the re-ring ladder"
  # The ladder is capped: nothing further is due for this record, so no later
  # poll rings the dead pane or queues a second wake.
  [ "$(inbox_lib "$state" fm_task_inbox_due_action "$state" t1)" = quiet ] \
    || fail "a dead pane already surfaced must be quiet on later polls"
  pass "watcher: a positively dead pane is never typed into and surfaces exactly one stale wake"
}

test_watcher_dead_pane_ignores_stale_busy_state() {
  local dir state out log pid rec
  dir=$(setup_watch_case dead-pane-busy)
  state="$dir/state"; out="$dir/watch.out"; log="$dir/send.log"; : > "$log"
  printf 'some output\nesc to cancel\n' > "$dir/busy.capture"
  rec=$(inbox_lib "$state" fm_task_inbox_write "$state" t1 "please continue")
  age_path "$rec"
  watch_bg "$state" "$dir/fakebin" "$out" \
    FM_SEND_LOG="$log" FM_FAKE_PANE_CAPTURE="$dir/busy.capture" \
    FM_FAKE_PANE_AGENT=zsh FM_TASK_INBOX_RING_MAX=99
  pid=$!
  wait_watcher_gone "$pid" \
    || { kill "$pid" 2>/dev/null; fail "stale busy state hid a dead pane's unhandled instruction"; }
  [ ! -s "$log" ] || fail "a busy-marked dead pane was typed into:"$'\n'"$(cat "$log")"
  [ "$(grep -cF 'pending firstmate instruction' "$state/.wake-queue" 2>/dev/null || true)" = 1 ] \
    || fail "a busy-marked dead pane should surface exactly once:"$'\n'"$(cat "$state/.wake-queue" 2>/dev/null)"
  [ -f "$rec" ] || fail "the durable record must survive stale busy-state recovery"
  [ "$(cat "$state/t1.inbox/.escalated")" = "${rec##*/}" ] \
    || fail "stale busy-state recovery should suppress repeated surfacing"
  pass "watcher: dead-pane recovery overrides stale busy state"
}

test_write_is_durable_and_exact
test_doorbell_is_a_shell_noop
test_doorbell_rejects_terminal_controls
test_ring_skips_dead_agent
test_ring_submits_its_own_stuck_doorbell claude
test_ring_submits_its_own_stuck_doorbell agy
test_agy_inbox_composer_proof_uses_visible_viewport
test_idempotent_write_dedups_exact_body
test_idempotent_write_follows_concurrent_ack
test_handled_mv_dedups_by_sequence
test_concurrent_writers_never_clobber
test_writer_retries_after_a_vanished_lock_collision
test_ladder_writes_ignore_vanished_inbox
test_fire_and_forget_records_never_enter_the_ladder
test_fire_and_forget_retry_is_owed_once
test_fire_and_forget_retry_is_quiet_without_the_flag
test_ring_ladder_policy
test_watcher_rerings_idle_pane_quietly
test_watcher_waits_on_busy_pane
test_watcher_receipt_suppresses_idle_and_busy_alerts
test_watcher_unread_successor_behind_receipted_head idle
test_watcher_unread_successor_behind_receipted_head busy
test_watcher_recovers_receipted_unavailable_endpoint dead
test_watcher_recovers_receipted_unavailable_endpoint missing
test_watcher_receipt_during_check busy
test_watcher_receipt_during_check busy-error
test_watcher_receipt_during_check idle-ring
test_watcher_receipt_during_check idle-escalate
test_watcher_receipt_during_check ring-preflight
test_watcher_receipt_during_check retry-preflight
test_watcher_receipt_during_check pending-current
test_watcher_receipt_during_check pending-legacy
test_watcher_receipt_after_typing type '' claude
test_watcher_receipt_after_typing retry '' agy
test_watcher_receipt_after_typing type 'captain draft' claude
test_watcher_receipt_after_typing retry '[Pasted text #1]' agy
test_watcher_receipt_after_typing type '' claude newline
test_watcher_receipt_after_typing type '' claude wrapped
test_watcher_receipt_after_typing retry '' agy between-clears
test_watcher_busy_budget_resets_on_ring_and_ack
test_watcher_submitted_doorbell_still_spends_busy_budget
test_watcher_unrelated_busy_turn_spends_budget
test_watcher_busy_bookkeeping_failure_surfaces
test_watcher_successor_busy_reset_failure_surfaces idle
test_watcher_successor_busy_reset_failure_surfaces busy
test_watcher_nonbusy_reset_failure_escalates_once idle
test_watcher_nonbusy_reset_failure_escalates_once protected
test_watcher_busy_limit_validation 999999999999999999999999999999 2
test_watcher_busy_limit_validation 1000000000 2
test_watcher_busy_limit_validation 0 2
test_watcher_busy_limit_validation 000 2
test_watcher_busy_limit_validation '' 2
test_watcher_busy_limit_validation invalid 2
test_watcher_busy_limit_validation 1 1
test_watcher_busy_limit_validation 3 3
test_watcher_retry_ignores_busy_reset_failure
test_watcher_successor_escalation_stays_quiet busy
test_watcher_successor_escalation_stays_quiet dead
test_watcher_successor_escalation_stays_quiet missing
test_watcher_successor_escalation_stays_quiet unwritable
test_watcher_nonbusy_attempt_resets_busy_streak protected
test_watcher_nonbusy_attempt_resets_busy_streak failed
test_watcher_quiet_on_healthy_inbox
test_watcher_ack_silences_unwritable_ladder
test_watcher_surfaces_unwritable_ladder
test_watcher_pays_fire_and_forget_retry_once
test_watcher_holds_retry_while_the_worker_decides
test_watcher_retry_keeps_a_newer_mark
test_watcher_escalates_once_after_budget
test_watcher_dead_pane_escalates_once_without_ringing
test_watcher_dead_pane_ignores_stale_busy_state
