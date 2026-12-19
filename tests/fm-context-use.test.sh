#!/usr/bin/env bash
# Behavior tests for bin/fm-context-use.sh: per-runtime readings, unknown
# verdicts, read-only behavior, and the rotation threshold.
set -u

# shellcheck source=tests/fixtures.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

HELPER="$ROOT/bin/fm-context-use.sh"
TMP_ROOT=$(fm_test_tmproot fm-context-use)
HOME_DIR="$TMP_ROOT/home"
WORKTREE="$TMP_ROOT/worktree"
SCREEN="$TMP_ROOT/screen"
LOG="$TMP_ROOT/herdr.log"
export CODEX_HOME="$TMP_ROOT/codex"
SESSIONS="$CODEX_HOME/sessions/2026/12/18"
RULE='────────────────────────'
mkdir -p "$HOME_DIR/state" "$HOME_DIR/config" "$WORKTREE" "$SESSIONS"
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
fm_test_fake_herdr "$FAKEBIN"

use_harness() {  # <harness>
  fm_write_meta "$HOME_DIR/state/task.meta" \
    "window=fm-test:w1:p1" "backend=herdr" "endpoint_task_id=task" "herdr_session=fm-test" \
    "herdr_workspace_id=w1" "herdr_tab_id=w1:t1" "herdr_pane_id=w1:p1" \
    "worktree=$WORKTREE" "harness=$1" "kind=ship" "spawn_gen=s1797638400.1.1"
}
use_harness claude
fm_test_fake_herdr_from_metas "$FAKEBIN" "$HOME_DIR/state"

read_use() {
  PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_FAKE_HERDR_SCREEN="$SCREEN" \
    FM_FAKE_HERDR_LOG="$LOG" "$HELPER" task
}

expect_screen() {  # <harness> <expected> <message> <row>...
  local harness=$1 expected=$2 message=$3 got
  shift 3
  use_harness "$harness"
  printf '%s\n' "$@" > "$SCREEN"
  got=$(read_use) || fail "$message: helper failed"
  [ "$got" = "$expected" ] || fail "$message: expected $expected, got $got"
}

test_screen_runtimes() {
  # shellcheck disable=SC2016 # The dollar sign is Pi's literal cost cell.
  local pi_row='↑6.5M ↓1.3M R401M CH98.5% $2.948 92.7%/1.0M (auto)      (opencode-go) model • max'
  expect_screen claude 56% "claude status line" \
    'notes | ctx 99% | quoted' "$RULE" '❯' "$RULE" '  Opus 5.5 | ctx 56% | 7d 17%' '  ⏵⏵ bypass permissions on'
  expect_screen claude unknown "claude without a context cell" \
    '  Opus 5 | ctx 88%' "$RULE" '❯' "$RULE" '  ⏵⏵ bypass permissions on'
  expect_screen claude unknown "claude transcript with no composer" '  Opus 5 | ctx 88%'
  expect_screen pi 92% "pi status row" "$RULE" "$RULE" '/work (branch)' "$pi_row"
  expect_screen pi unknown "pi after compaction" "$RULE" '/work (branch)' '↑6.5M CH98.5% ?%/1.0M (auto)'
  expect_screen pi unknown "pi row quoted far above the footer" "$pi_row" 1 2 3 4 5 6
  expect_screen omp 2% "omp status row" '❯' ' π · ◒ Model · ◫ 2.3%/524K ⟲'
  expect_screen agy 3% "agy closing rule" "$RULE" '>' "$RULE ctx 3% ──" '? for shortcuts    auto · Model · ▁ 1%(1d)'
  expect_screen agy unknown "agy without a label" "$RULE" '>' "$RULE" '? for shortcuts    auto · Model · ▁ 1%(1d)'
  expect_screen other unknown "unrecognized runtime" '  Opus 5.5 | ctx 56% | 7d 17%' "$pi_row"
  pass "screen runtimes report their footer reading or unknown"
}

rollout() {  # <name> <source-json> <timestamp> <tokens>
  jq -cn --arg cwd "$WORKTREE" --arg ts "$3" --argjson source "$2" \
    '{type:"session_meta",payload:{cwd:$cwd,source:$source,timestamp:$ts}}' > "$SESSIONS/rollout-$1.jsonl"
  jq -cn --argjson n "$4" '{type:"event_msg",payload:{type:"token_count",info:{
    total_token_usage:{total_tokens:99999999},last_token_usage:{total_tokens:$n},model_context_window:1000}}}' \
    >> "$SESSIONS/rollout-$1.jsonl"
  printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count","info":null}}' >> "$SESSIONS/rollout-$1.jsonl"
}

test_codex_session_file() {
  use_harness codex
  [ "$(read_use)" = unknown ] || fail "codex without a session must read unknown"
  rollout 2026-12-17T01 '"cli"' 2026-12-17T01:00:00.000Z 900
  [ "$(read_use)" = unknown ] || fail "a session older than the launch must not be reported"
  rollout 2026-12-19T01 '"cli"' 2026-12-19T01:00:00.000Z 267
  rollout 2026-12-19T02 '"exec"' 2026-12-19T02:00:00.000Z 800
  rollout 2026-12-19T03 '{"subagent":"review"}' 2026-12-19T03:00:00.000Z 850
  [ "$(read_use)" = 26% ] || fail "codex must read its own interactive session, got $(read_use)"
  pass "codex reads the last token count of the worker's current session"
}

test_gone_endpoint_and_read_only() {
  local before after
  expect_screen claude 56% "live endpoint" "$RULE" '  Opus 5.5 | ctx 56%'
  before=$(cd "$TMP_ROOT" && find home codex worktree -type f -exec cksum {} + | sort)
  : > "$LOG"
  read_use >/dev/null
  after=$(cd "$TMP_ROOT" && find home codex worktree -type f -exec cksum {} + | sort)
  [ "$before" = "$after" ] || fail "the helper changed home files"
  if tr '\037' ' ' < "$LOG" | grep -Eq 'send-|pane run|create|close|server'; then
    fail "the helper issued a mutating endpoint call: $(tr '\037' ' ' < "$LOG")"
  fi
  [ "$(FM_FAKE_HERDR_PANE_GONE=1 read_use)" = unknown ] || fail "a gone endpoint must read unknown"
  use_harness codex
  [ "$(FM_FAKE_HERDR_PANE_GONE=1 read_use)" = unknown ] || fail "a gone codex worker must read unknown"
  PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" "$HELPER" missing >/dev/null 2>&1 \
    && fail "an unrecorded task must be refused"
  pass "the helper is read-only and reads unknown for a gone endpoint"
}

test_threshold() {
  local file="$HOME_DIR/config/context-rotation-percent" value out
  [ "$(FM_HOME="$HOME_DIR" "$HELPER" --threshold)" = 50 ] || fail "absent threshold must default to 50"
  printf '35\n' > "$file"
  [ "$(FM_HOME="$HOME_DIR" "$HELPER" --threshold)" = 35 ] || fail "configured threshold ignored"
  for value in 0 100 5x ''; do
    printf '%s\n' "$value" > "$file"
    out=$(FM_HOME="$HOME_DIR" "$HELPER" --threshold 2>"$TMP_ROOT/err")
    [ "$out" = 50 ] || fail "invalid threshold '$value' must fall back to 50, got $out"
    assert_grep "one integer from 1 to 99" "$TMP_ROOT/err" "invalid threshold '$value' must warn"
  done
  pass "the threshold defaults to 50, is configurable, and warns when invalid"
}

test_screen_runtimes
test_codex_session_file
test_gone_endpoint_and_read_only
test_threshold
