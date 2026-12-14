#!/usr/bin/env bash
# fm-send strict target resolution and key delivery reporting.
#
# A send that cannot be tied to a recorded task/lane or to an explicit
# well-formed backend target must fail loudly. These tests pin the historical
# silent-fallback failures: missing FM_HOME, unresolved selectors, prefixless
# herdr pane ids, dead explicit endpoints, and the healthy exact/fm-id paths.
# They also verify that a key send reports whether delivery actually succeeded.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

SEND="$ROOT/bin/fm-send.sh"
TMP_ROOT=$(fm_test_tmproot fm-send-strict)

make_stubs() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  fm_test_fake_herdr "$fb"
  fm_fake_exit0 "$fb" sleep
  printf '%s\n' "$fb"
}

setup_home() {  # <name> -> echoes home dir
  local home="$TMP_ROOT/$1-$RANDOM"
  mkdir -p "$home/state"
  printf '%s\n' "$home"
}

# record_task <home> <fakebin> <id> <ws> <pane> [extra-line...]: a live Herdr
# task endpoint in session fm-test plus its metadata.
record_task() {
  local home=$1 fb=$2 id=$3 ws=$4 pane=$5
  shift 5
  fm_test_fake_herdr_pane "$fb" "$ws" "$ws:t1" "$pane"
  fm_write_meta "$home/state/$id.meta" "window=fm-test:$pane" "backend=herdr" \
    "herdr_session=fm-test" "herdr_workspace_id=$ws" "herdr_tab_id=$ws:t1" "herdr_pane_id=$pane" \
    "kind=ship" "$@"
}

send() {  # <home> <fakebin> <log> <args...>
  local home=$1 fb=$2 log=$3
  shift 3
  fm_test_in_herdr PATH="$fb:$PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    FM_FAKE_HERDR_AGENT_STATUS="${FM_FAKE_HERDR_AGENT_STATUS:-idle}" FM_FAKE_HERDR_LOG="$log" FM_SEND_SETTLE=0 "$SEND" "$@"
}

# herdr_calls <log>: the fake herdr calls, one per line, words space-joined.
herdr_calls() { tr '\037' ' ' < "$1"; }

# sent_calls <log>: only the calls that deliver text or keys to a pane.
sent_calls() { herdr_calls "$1" | grep -E '^herdr pane (send-text|send-keys) ' || true; }

test_exact_lane_id_send_still_works() {
  local dir fb home err log rc got
  dir="$TMP_ROOT/exact"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home exact); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"
  record_task "$home" "$fb" mpf-lane-m8 w8 w8:p1

  send "$home" "$fb" "$log" mpf-lane-m8 "lost dispatch" >/dev/null 2>"$err"; rc=$?
  expect_code 0 "$rc" "exact task id send should succeed when metadata exists: $(cat "$err")"
  got=$(sent_calls "$log")
  assert_contains "$got" "herdr pane send-text w8:p1 : Firstmate instruction waiting" \
    "exact id should ring the doorbell at the meta target"
  assert_contains "$got" "herdr pane send-keys w8:p1 enter" "exact id should submit the doorbell with Enter"
  grep -qF 'lost dispatch' "$home/state/mpf-lane-m8.inbox/001.msg" \
    || fail "exact id should record the steer in the task inbox"
  pass "fm-send strict: exact task/lane ids resolve through home metadata"
}

test_unset_fm_home_fails() {
  local dir fb err log rc
  dir="$TMP_ROOT/nohome"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"

  env -u FM_HOME PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$dir" FM_FAKE_HERDR_LOG="$log" FM_SEND_SETTLE=0 \
    "$SEND" sess:win "hello" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "unset FM_HOME should fail"
  assert_contains "$(cat "$err")" "FM_HOME is not set" "unset FM_HOME diagnostic should be explicit"
  assert_contains "$(cat "$err")" "FM_HOME=$dir $SEND sess:win hello" "unset FM_HOME diagnostic should print the exact explicit-home rerun"
  [ ! -s "$log" ] || fail "unset FM_HOME still reached the backend"$'\n'"$(herdr_calls "$log")"
  pass "fm-send strict: unset FM_HOME fails before target resolution"
}

test_unresolvable_target_does_not_fall_back() {
  local dir fb home err log rc
  dir="$TMP_ROOT/unresolved"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home unresolved); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"

  send "$home" "$fb" "$log" lost-target "hello" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "unresolvable target should fail"
  assert_contains "$(cat "$err")" "not resolvable" "unresolvable diagnostic should be loud"
  assert_contains "$(cat "$err")" "metadata window/terminal lookup" "unresolvable diagnostic should name the attempted lookup"
  assert_contains "$(cat "$err")" "backend=none" "unresolvable diagnostic should name that no backend was assumed"
  [ -z "$(sent_calls "$log")" ] || fail "unresolvable target still sent"$'\n'"$(sent_calls "$log")"
  pass "fm-send strict: unresolvable selectors do not fall back to any backend"
}

test_prefixless_herdr_pane_id_fails() {
  local dir fb home err log rc
  dir="$TMP_ROOT/herdr-pane"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home herdr); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"
  fm_write_meta "$home/state/nudge.meta" \
    "window=default:wB:p2" "backend=herdr" "herdr_session=default" "herdr_pane_id=wB:p2" "kind=ship"

  send "$home" "$fb" "$log" wB:p2 "nudge" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "prefixless herdr pane id should fail"
  assert_contains "$(cat "$err")" "matches herdr_pane_id" "herdr pane diagnostic should name the meta match"
  assert_contains "$(cat "$err")" "expected <herdr-session>:<pane-id>" "herdr pane diagnostic should show expected shape"
  assert_contains "$(cat "$err")" "default:wB:p2" "herdr pane diagnostic should show the canonical target"
  [ -z "$(sent_calls "$log")" ] || fail "prefixless herdr pane id still sent"$'\n'"$(sent_calls "$log")"
  pass "fm-send strict: prefixless herdr pane ids are rejected before any send"
}

test_unmatched_explicit_target_must_exist() {
  local dir fb home err log rc
  dir="$TMP_ROOT/dead-explicit"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home deadexplicit); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"

  send "$home" "$fb" "$log" fm-test:w9:p9 "hello" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "dead explicit Herdr target should fail"
  assert_contains "$(cat "$err")" "not a live herdr endpoint" "dead explicit target diagnostic should name the assumed backend"
  assert_contains "$(cat "$err")" "backend=herdr" "dead explicit target diagnostic should name the tried backend"
  [ -z "$(sent_calls "$log")" ] || fail "dead explicit target still sent"$'\n'"$(sent_calls "$log")"
  pass "fm-send strict: unmatched explicit targets must verify live before sending"
}

test_fm_prefixed_herdr_session_is_an_explicit_target() {
  local dir fb home err log rc
  dir="$TMP_ROOT/fm-named-explicit"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home fmnamed); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"
  fm_test_fake_herdr_pane "$fb" w1 w1:t1 w1:p2

  send "$home" "$fb" "$log" fm-named:w1:p2 --key Enter >/dev/null 2>"$err"; rc=$?
  expect_code 0 "$rc" "an fm-prefixed Herdr session target should be accepted as explicit: $(cat "$err")"
  assert_contains "$(herdr_calls "$log")" 'herdr pane get w1:p2 --session fm-named' "fm-prefixed Herdr target was not verified in its session"
  assert_contains "$(herdr_calls "$log")" 'herdr pane send-keys w1:p2 enter --session fm-named' "fm-prefixed Herdr target was not sent its key in its session"
  assert_not_contains "$(herdr_calls "$log")" '--session default' "fm-prefixed Herdr target fell back to the default session"
  pass "fm-send strict: fm-prefixed Herdr sessions remain explicit backend targets"
}

test_healthy_fm_id_send_still_works() {
  local dir fb home err log rc got
  dir="$TMP_ROOT/healthy"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home healthy); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"
  record_task "$home" "$fb" lane-ok w2 w2:p1 "harness=codex"

  send "$home" "$fb" "$log" fm-lane-ok "hello captain" >/dev/null 2>"$err"; rc=$?
  expect_code 0 "$rc" "healthy fm-id send should succeed: $(cat "$err")"
  got=$(sent_calls "$log")
  assert_contains "$got" "herdr pane send-text w2:p1 : Firstmate instruction waiting" \
    "healthy send should ring the doorbell at the meta target"
  assert_contains "$got" "herdr pane send-keys w2:p1 enter" "healthy send should submit the doorbell with Enter"
  grep -qF 'hello captain' "$home/state/lane-ok.inbox/001.msg" \
    || fail "healthy send should record the steer in the task inbox"
  assert_contains "$(cat "$err")" "requested message WILL still be sent" "fm-send guard banner should keep send-specific continuation wording"
  pass "fm-send strict: healthy fm-<id> sends record the steer and ring once"
}

# A --key send is how firstmate interrupts a worker, so its exit status is the
# only signal that the interrupt actually landed.
# Reporting success for a key that was never delivered would leave supervision
# believing a runaway worker had been stopped, so the failing case must exit
# nonzero and name the key.
# Both directions are asserted from one stub so the failing case cannot go
# quietly vacuous if the key ever stops being delivered at all.
test_key_send_exit_status_follows_delivery() {
  local dir fb home err log rc
  dir="$TMP_ROOT/key-exit"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); home=$(setup_home keyexit); err="$dir/send.err"; log="$dir/herdr.log"; : > "$log"
  record_task "$home" "$fb" lane-key w3 w3:p1

  send "$home" "$fb" "$log" lane-key --key Escape >/dev/null 2>"$err"; rc=$?
  expect_code 0 "$rc" "a delivered --key interrupt should report success: $(cat "$err")"
  assert_contains "$(sent_calls "$log")" "herdr pane send-keys w3:p1 escape" "the delivered case should send the named key"

  : > "$log"
  FM_FAKE_HERDR_SEND_KEY_FAIL=escape send "$home" "$fb" "$log" lane-key --key Escape >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "an undelivered --key interrupt reported success"
  assert_contains "$(cat "$err")" "key 'Escape' not sent" "the undelivered case should name the key that failed"
  assert_contains "$(sent_calls "$log")" "herdr pane send-keys w3:p1 escape" "the undelivered case should still have attempted the send"
  pass "fm-send --key: exit status follows delivery, and an undelivered key never reports success"
}

test_exact_lane_id_send_still_works
test_key_send_exit_status_follows_delivery
test_unset_fm_home_fails
test_unresolvable_target_does_not_fall_back
test_prefixless_herdr_pane_id_fails
test_unmatched_explicit_target_must_exist
test_fm_prefixed_herdr_session_is_an_explicit_target
test_healthy_fm_id_send_still_works
