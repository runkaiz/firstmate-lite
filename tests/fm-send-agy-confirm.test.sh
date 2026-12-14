#!/usr/bin/env bash
# fm-send typed-plane submit-confirm budget for agy targets.
#
# A typed send is acknowledged only when the submit core sees delivery: native
# agent-state turning busy, or the composer reading empty again. agy can take
# several seconds after Enter before its turn visibly starts (~1.5s for a short
# steer and ~4-5s for a realistic brief, live-measured on agy 1.2.1), while
# the shared default confirm budget is 3 retries x 0.4s - so fm-send used to
# exit "not submitted" for a message that landed and ran, inviting a duplicate
# resend. fm-send gives agy typed targets a longer default budget (20 retries,
# ~8s at the default cadence); an explicit FM_SEND_RETRIES still wins and every
# other harness keeps the shared 3-retry default.
# These tests pin that behavior hermetically (fake herdr + sleep, no real
# agent): the fake pane's composer keeps holding the typed text until the
# CLEAR_AT-th Enter, so the number of Enter presses stands in for wall-clock
# latency and each case is deterministic:
#   1. agy target, composer clears at the 6th Enter: the send exits 0.
#   2. agy target, composer clears only at the 16th Enter (the long-brief
#      latency): the default budget still reaches it and exits 0.
#   3. agy target with an explicit FM_SEND_RETRIES=3: the operator knob wins
#      and the send keeps the unconfirmed verdict=pending refusal.
#   4. agy target whose composer never clears: no confirmation is fabricated.
#   5. codex target, same late-clearing composer: the shared 3-retry default
#      is untouched, so the send still refuses.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

SEND="$ROOT/bin/fm-send.sh"

TMP_ROOT=$(fm_test_tmproot fm-send-agy-confirm)

# make_stubs <dir> <clear-at>: a fake herdr whose single pane shows a composer
# holding text until the <clear-at>-th Enter, after which it shows an empty
# composer, plus a fake sleep that records every requested duration.
make_stubs() {  # <dir> <clear-at> -> echoes fakebin dir
  local dir=$1 clear_at=$2 fb="$1/fakebin"
  mkdir -p "$fb"
  fm_test_fake_herdr "$fb"
  printf '╭──────────────╮\n│ leftover txt │\n╰──────────────╯\n' > "$dir/screen"
  cat > "$fb/.herdr-hook" <<SH
#!/usr/bin/env bash
case "\${1:-} \${2:-} \${4:-}" in
  "pane send-keys enter")
    n=\$(( \$(cat "$dir/enter.count" 2>/dev/null || echo 0) + 1 ))
    printf '%s' "\$n" > "$dir/enter.count"
    [ "\$n" -lt $clear_at ] || printf '╭────╮\n│    │\n╰────╯\n' > "$dir/screen"
    ;;
esac
exit 0
SH
  chmod +x "$fb/.herdr-hook"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${1:-}" >> "$FM_SLEEP_LOG"
exit 0
SH
  chmod +x "$fb/sleep"
  printf '%s\n' "$fb"
}

# run_send <harness> <clear-at> [env=val ...]: build a fresh home whose
# recorded Herdr task runs <harness>, then run the real fm-send typed plane (a
# leading "/" keeps it off the inbox plane) against the stubs. Prints
# "rc <exit>" and "enters <count>"; leaves stderr in $dir/err.
run_send() {  # <harness> <clear-at> [env=val ...]
  local harness=$1 clear_at=$2 dir fb rc
  shift 2
  dir="$TMP_ROOT/case-$RANDOM-$RANDOM"; mkdir -p "$dir/state"
  fb=$(make_stubs "$dir" "$clear_at")
  fm_test_herdr_task "$dir" "$fb" agyw "harness=$harness"
  fm_test_in_herdr FM_GATE_REFUSE_BYPASS=1 FM_SEND_SETTLE=0 \
    FM_FAKE_HERDR_AGENT_STATUS=idle FM_FAKE_HERDR_SCREEN="$dir/screen" \
    PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$dir" FM_HOME="$dir" FM_SLEEP_LOG="$dir/sleep.log" \
    "$@" "$SEND" fm-test:wagyw:p1 '/append steer1 line to notes.md' 2>"$dir/err"
  rc=$?
  printf 'rc %s\nenters %s\ndir %s\n' "$rc" "$(cat "$dir/enter.count" 2>/dev/null || echo 0)" "$dir"
}

field() { printf '%s\n' "$1" | sed -n "s/^$2 //p"; }

out=$(run_send agy 6)
expect_code 0 "$(field "$out" rc)" "agy typed send whose composer clears at the 6th Enter confirms and exits 0"
[ "$(field "$out" enters)" = 6 ] || fail "agy typed send: expected the retry to reach the 6th Enter, got $(field "$out" enters)"
pass "agy typed send: the raised default budget reaches a late-clearing composer"

out=$(run_send agy 16)
expect_code 0 "$(field "$out" rc)" "agy typed send with a long-brief late clear confirms and exits 0"
pass "agy typed send: the long-brief latency (16th Enter) still confirms"

out=$(run_send agy 6 FM_SEND_RETRIES=3)
[ "$(field "$out" rc)" != 0 ] || fail "agy typed send must honor an explicit FM_SEND_RETRIES=3"
[ "$(field "$out" enters)" = 3 ] || fail "agy typed send FM_SEND_RETRIES=3: expected 3 Enters, got $(field "$out" enters)"
assert_contains "$(cat "$(field "$out" dir)/err")" "verdict=pending" "agy typed send FM_SEND_RETRIES=3: expected the unconfirmed refusal"
pass "agy typed send: an explicit FM_SEND_RETRIES=3 wins and keeps the unconfirmed refusal"

out=$(run_send agy 999)
[ "$(field "$out" rc)" != 0 ] || fail "agy typed send whose composer never clears must not report delivery"
[ "$(field "$out" enters)" = 20 ] || fail "agy typed send never-clear: expected the 20-retry default, got $(field "$out" enters)"
assert_contains "$(cat "$(field "$out" dir)/err")" "verdict=pending" "agy typed send never-clear: expected the unconfirmed refusal"
pass "agy typed send: a composer that never clears still refuses after the agy budget"

out=$(run_send codex 6)
[ "$(field "$out" rc)" != 0 ] || fail "codex typed send must keep the shared 3-retry default"
[ "$(field "$out" enters)" = 3 ] || fail "codex typed send: expected 3 Enters, got $(field "$out" enters)"
pass "codex typed send: the late clear still refuses (the agy budget is agy-scoped)"
