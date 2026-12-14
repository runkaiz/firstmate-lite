#!/usr/bin/env bash
# fm-send pre-submit popup-settle selection (the codex `$<skill>` fix).
#
# Some TUIs open a completion popup when the composer's first character triggers
# it: codex (and others) for a leading `/` slash command, and codex specifically
# for a leading `$<skill>` invocation (e.g. `$no-mistakes`). Submitting before the
# popup settles lets it swallow the Enter, so the line never submits. fm-send
# absorbs this by pausing `settle` seconds AFTER typing and BEFORE the (retried)
# Enter - the first sleep the backend submit core makes. These tests pin the
# settle-SELECTION matrix hermetically (fake herdr + sleep, no real agent):
#
# The settle matrix governs the TYPED plane (harness-native invocations and
# explicit backend targets); a task-selector message that is not an invocation
# rides the durable inbox instead, where only the constant doorbell (fixed
# fast settle) touches the terminal:
#   /...            -> 1.2  (universal; `/` only starts a command, never plain text)
#   $... to codex   -> 1.2  (scoped: codex opens a `$<skill>` popup)
#   $... to claude  -> inbox plane (NOT codex: `$` commonly starts plain text)
#   $... explicit   -> 0.3  (session:pane target has no meta -> harness unknown
#                            -> non-codex safe default, still typed)
#   plain text      -> inbox plane for a selector, 0.3 typed for an explicit target
#
# The popup-settle is the FIRST sleep recorded: the submit core types the text,
# then `sleep "$settle"`, then the Enter-retry loop (sleep 0.4 each) and finally
# fm-send's own post-submit FM_SEND_SETTLE pause. So tail-vs-head matters: this
# suite asserts on the HEAD sleep, distinct from fm-send-settle.test.sh which pins
# the TAIL (post-submit) pause. The retried Enter in the submit core remains the
# real safety net; this settle is only the optimization that lets the popup clear so
# the first Enter lands.
#
# Every case below passes a LITERAL `$<skill>` / `$price` message in single quotes
# on purpose - the whole point is to send an unexpanded `$...` line to the agent -
# so SC2016 (which flags single-quoted `$` as a probably-forgotten expansion) is a
# false positive here and is disabled file-wide.
# shellcheck disable=SC2016
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

SEND="$ROOT/bin/fm-send.sh"

TMP_ROOT=$(fm_test_tmproot fm-send-popup-settle)

# Same stub shape as fm-send-settle.test.sh: a fake herdr pane (fm-test:w1:p1)
# with an idle registered agent and an empty bordered composer, so the submit
# path reads "empty" on the first Enter, and a fake sleep that records every
# requested duration (one per line) into FM_SLEEP_LOG instead of sleeping.
make_stubs() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  fm_test_fake_herdr "$fb"
  fm_test_fake_herdr_pane "$fb" w1 w1:t1 w1:p1
  printf '╭────╮\n│    │\n╰────╯\n' > "$dir/screen"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${1:-}" >> "$FM_SLEEP_LOG"
exit 0
SH
  chmod +x "$fb/sleep"
  printf '%s\n' "$fb"
}

# record_herdr_task <home> <id> <harness>: metadata for the fake pane.
record_herdr_task() {
  fm_write_meta "$1/state/$2.meta" "window=fm-test:w1:p1" "backend=herdr" "herdr_session=fm-test" \
    "herdr_workspace_id=w1" "herdr_tab_id=w1:t1" "herdr_pane_id=w1:p1" "harness=$3"
}

# run_popup_send <dir> <fakebin> <log> <target> <message>
run_popup_send() {
  local dir=$1 fb=$2 log=$3
  fm_test_in_herdr FM_FAKE_HERDR_AGENT_STATUS=idle FM_FAKE_HERDR_SCREEN="$dir/screen" \
    FM_SEND_SETTLE=0 PATH="$fb:$PATH" \
    FM_ROOT_OVERRIDE="$dir" FM_HOME="$dir" FM_SLEEP_LOG="$log" \
    "$SEND" "$4" "$5" 2>/dev/null
}

# first_settle <expected> <label> <harness|--explicit> <message> [selector-form]: build a fresh
# home, send <message> to a target whose meta records <harness> (or to a bare
# session:pane with NO meta when --explicit), and assert the FIRST recorded sleep
# (the popup-settle) equals <expected>. FM_SEND_SETTLE=0 strips the trailing
# post-submit pause so the log holds only the popup-settle plus the 0.4 Enter wait,
# keeping the head assertion crisp. FM_ROOT_OVERRIDE points at a non-repo dir so
# fm-guard's tangle check stays silent; its watcher-liveness note goes to stderr
# (discarded).
first_settle() {  # <expected> <label> <harness|--explicit> <message> [selector-form]
  local expected=$1 label=$2 harness=$3 msg=$4
  local selector_form=${5:-legacy}
  local dir fb log home target rc first meta_id
  dir="$TMP_ROOT/case-$RANDOM"; mkdir -p "$dir/state"
  fb=$(make_stubs "$dir"); log="$dir/sleep.log"; home="$dir"
  if [ "$harness" = --explicit ]; then
    target="fm-test:w1:p1"
  else
    case "$selector_form" in
      exact)
        target="popupcase"
        meta_id=popupcase
        ;;
      legacy)
        target="fm-popupcase"
        meta_id=popupcase
        ;;
      *)
        fail "$label: unknown selector form '$selector_form'"
        ;;
    esac
    record_herdr_task "$home" "$meta_id" "$harness"
  fi
  : > "$log"
  run_popup_send "$dir" "$fb" "$log" "$target" "$msg"; rc=$?
  expect_code 0 "$rc" "$label: send should succeed"
  first=$(head -1 "$log")
  [ "$first" = "$expected" ] || fail "$label: expected popup-settle $expected, got '$first'"$'\n'"--- sleeps ---"$'\n'"$(cat "$log")"
  pass "fm-send popup-settle: $label -> ${expected}s"
}

# rides_inbox <label> <harness> <message>: a task-selector message that is NOT
# a harness-native invocation no longer types its payload at all - it rides
# the durable inbox, so no popup-settle question exists for it. Assert the
# routing (record enqueued, payload never typed) and that the doorbell's own
# fixed fast settle (0.3) is the first sleep, so the codex-scoped `$` rule can
# never regress into slowing plain text again.
rides_inbox() {  # <label> <harness> <message>
  local label=$1 harness=$2 msg=$3
  local dir fb log home rc first
  dir="$TMP_ROOT/case-$RANDOM"; mkdir -p "$dir/state"
  fb=$(make_stubs "$dir"); log="$dir/sleep.log"; home="$dir"
  record_herdr_task "$home" popupcase "$harness"
  : > "$log"
  run_popup_send "$dir" "$fb" "$log" fm-popupcase "$msg"; rc=$?
  expect_code 0 "$rc" "$label: send should succeed"
  grep -qF -- "$msg" "$home/state/popupcase.inbox/001.msg" \
    || fail "$label: the steer should be enqueued in the task inbox"
  first=$(head -1 "$log")
  [ "$first" = "0.3" ] || fail "$label: the doorbell ring should keep the fast settle, got '$first'"$'\n'"--- sleeps ---"$'\n'"$(cat "$log")"
  pass "fm-send popup-settle: $label -> inbox plane, fast doorbell"
}

# Codex `$<skill>` gets the long settle so its `$` popup clears (the fix).
first_settle 1.2 'codex $skill -> long settle' codex '$no-mistakes'

# The same Codex `$<skill>` path must work when the target is addressed by exact
# task id, not only by the legacy `fm-<id>` window label.
first_settle 1.2 'codex $skill exact task id -> long settle' codex '$no-mistakes' exact

# Same `$` message to claude is ordinary text there: it rides the inbox and
# only the fast doorbell touches the terminal.
rides_inbox 'claude $-message' claude '$no-mistakes'

# `$`-prefixed plain text to claude (a price) is likewise ordinary text - the
# regression the codex scoping exists to prevent can no longer slow it.
rides_inbox 'claude "$5/month"' claude '$5/month is cheap'

# An explicit session:pane target has no meta, so the harness is unknown and
# treated as non-codex: the safe default keeps the fast path even for a `$` message.
first_settle 0.3 'explicit target $message -> fast path (unknown harness)' --explicit '$no-mistakes'

# The `/` slash case stays universal and unchanged: long settle regardless of
# harness (here a non-codex claude target).
first_settle 1.2 'claude /command -> long settle (slash unchanged)' claude '/no-mistakes'

# A `/` to codex is likewise still the long settle (slash path untouched).
first_settle 1.2 'codex /command -> long settle (slash unchanged)' codex '/help'

# Plain text to codex rides the inbox - the codex scope is `$`-prefixed only.
rides_inbox 'codex plain text' codex 'just a normal steer'
