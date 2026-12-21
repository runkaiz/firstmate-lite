#!/usr/bin/env bash
# Behavior tests for bin/fm-context-use.sh: per-runtime readings, unknown
# verdicts and read-only behavior.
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
RULE='────────────────────────'
mkdir -p "$HOME_DIR/state" "$HOME_DIR/config" "$WORKTREE"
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
    FM_FAKE_HERDR_LOG="$LOG" "$HELPER" "$@" task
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
  expect_screen claude-latest 65% "raw Claude launcher uses the Claude parser" \
    "$RULE" '❯' "$RULE" '  Opus 5.5 | ctx 65% | 7d 17%'
  expect_screen codex-custom 65% "raw Codex launcher uses the Codex parser" '›' '  Context 35% left'
  expect_screen claude unknown "claude without a context cell" \
    '  Opus 5 | ctx 88%' "$RULE" '❯' "$RULE" '  ⏵⏵ bypass permissions on'
  expect_screen claude unknown "claude transcript with no composer" '  Opus 5 | ctx 88%'
  expect_screen pi 92% "pi status row" "$RULE" "$RULE" '/work (branch)' "$pi_row"
  expect_screen pi unknown "pi after compaction ignores a quoted reading" "$pi_row" "$RULE" "$RULE" '/work (branch)' '↑6.5M CH98.5% ?%/1.0M (auto)'
  expect_screen omp 2% "omp status row" '❯' ' π · ◒ Model · ◫ 2.3%/524K ⟲'
  expect_screen omp unknown "omp ignores quoted status above a footer without a reading" \
    ' π · ◒ Model · ◫ 92.3%/524K ⟲' '❯' ' π · ◒ Model'
  expect_screen agy 0% "agy four-character closing rule" "$RULE" '>' '──── ctx 0% ──' '? for shortcuts    auto · Model · ▁ 1%(1d)'
  expect_screen agy 65% "agy busy status row" "$RULE" '>' '──── ctx 65% ──' 'esc to cancel'
  expect_screen agy unknown "agy without a label ignores a quoted rule" \
    "$RULE ctx 92% ──" "$RULE" '>' "$RULE" '? for shortcuts    auto · Model · ▁ 1%(1d)'
  expect_screen agy 4% "agy background-task panel between the closing rule and status row" \
    "$RULE" '>' "$RULE$RULE ctx 4% ──" '  ● [13:23:15] sleep 25; echo two running' \
    '  ● [13:23:40] sleep 25; echo three running' "$RULE$RULE" \
    '? for shortcuts            auto · Gemini Neon · xhigh · ▆ 72%(6d) · 1 task(s) · /tasks'
  expect_screen agy 66% "agy queued-messages status row in a wide pane" \
    "$RULE" '>' "$RULE$RULE ctx 66% ──" 'Press up to edit queued messages'
  expect_screen agy 66% "agy queued-messages status row in a narrow pane" \
    "$RULE" '>' '──── ctx 66% ──' 'Press up to edit queued messages'
  expect_screen agy unknown "agy queued-messages row without a composer" \
    '──── ctx 66% ──' 'Press up to edit queued messages'
  expect_screen agy unknown "agy task row after an unlabelled rule is not a panel" \
    "$RULE" '>' "$RULE" '  ● [13:23:15] sleep 25 running' "$RULE" '? for shortcuts'
  expect_screen other unknown "unrecognized runtime" '  Opus 5.5 | ctx 56% | 7d 17%' "$pi_row"
  pass "screen runtimes report their footer reading or unknown"
}

test_agy_busy_context_requires_background_panel() {
  local got
  use_harness agy
  printf '%s\n' '>' '──── ctx 4% ──' '● [13:23:15] job running' "$RULE" '? for shortcuts' > "$SCREEN"
  got=$(FM_FAKE_HERDR_AGENT_STATUS=idle read_use --busy)
  [ "$got" = 4% ] || fail "the background task panel did not permit a busy context reading: $got"
  printf '%s\n' '- [13:23:15] migration still running' "$RULE" '>' '──── ctx 4% ──' '? for shortcuts' > "$SCREEN"
  got=$(FM_FAKE_HERDR_AGENT_STATUS=idle read_use --busy)
  [ "$got" = unknown ] || fail "the idle transcript permitted a busy context reading: $got"
  printf '%s\n' '- 2/6 steps · completed' 'Press up to edit queued messages' "$RULE" '>' '──── ctx 4% ──' '? for shortcuts' > "$SCREEN"
  got=$(FM_FAKE_HERDR_AGENT_STATUS=idle read_use --busy)
  [ "$got" = unknown ] || fail "transcript steps or queue hint permitted a busy context reading: $got"
  printf '%s\n' '∙ 2/6 steps · reading' '>' '──── ctx 4% ──' '? for shortcuts' > "$SCREEN"
  got=$(FM_FAKE_HERDR_AGENT_STATUS=idle read_use --busy)
  [ "$got" = 4% ] || fail "the progress row beside the composer did not permit a reading: $got"
  pass "the Antigravity busy context probe requires a running row inside the task panel"
}

test_codex_context_comes_from_the_worker_footer() {
  local codex_home="$TMP_ROOT/supervisor-codex" sessions
  sessions="$codex_home/sessions/2026/12/19"
  mkdir -p "$sessions"
  jq -cn --arg cwd "$WORKTREE" '
    {type:"session_meta",payload:{cwd:$cwd,source:"cli",timestamp:"2026-12-19T04:00:00.000Z"}},
    {type:"event_msg",payload:{type:"token_count",info:{
      last_token_usage:{total_tokens:260},model_context_window:1000}}}' \
    > "$sessions/rollout-2026-12-19T04.jsonl"
  CODEX_HOME="$codex_home" expect_screen codex 65% "Codex uses its own footer even with a matching supervisor rollout" \
    '›' '  gpt-5.5 xhigh · Context 35% left · /work' ''
  CODEX_HOME="$codex_home" expect_screen codex unknown "Codex with no footer reading ignores the matching supervisor rollout" \
    '  gpt-5.5 xhigh · Context 26% used' '›' '  gpt-5.5 xhigh · /work'
  expect_screen codex 50% "Codex reports the used percentage" '›' '  Context 50% used'
  expect_screen codex 100% "Codex inverts zero remaining" '›' '  Context 0% left'
  expect_screen codex 65% "Codex reads the default footer with a percentage" '›' '  ? for shortcuts     35% context left'
  expect_screen codex 65% "Codex reads the default footer with one column between the hint and percentage" '›' '  ? for shortcuts 35% context left'
  expect_screen codex 0% "Codex reads the observed status row before the hint row" \
    '›' ' Context 100% left · weekly 34% left · GPT-6.2-Sol medium' ' ← for agents · ? for shortcuts'
  expect_screen codex unknown "Codex ignores a transcript status line when the footer only has hints" \
    ' Context 35% left · weekly 34% left · GPT-6.2-Sol medium' '›' ' ← for agents · ? for shortcuts'
  expect_screen codex unknown "Codex default footer has no unambiguous reading at 100% left" '›' '  ? for shortcuts     100% context left'
  expect_screen codex unknown "Codex rejects an out-of-range percentage" '›' '  gpt-5.5 xhigh · Context 101% left'
  pass "Codex context comes from the worker's visible footer"
}

test_gone_endpoint_and_read_only() {
  local before after
  expect_screen claude 56% "live endpoint" "$RULE" '❯' "$RULE" '  Opus 5.5 | ctx 56%'
  before=$(cd "$TMP_ROOT" && find home worktree -type f -exec cksum {} + | sort)
  : > "$LOG"
  read_use >/dev/null
  after=$(cd "$TMP_ROOT" && find home worktree -type f -exec cksum {} + | sort)
  [ "$before" = "$after" ] || fail "the helper changed home files"
  if tr '\037' ' ' < "$LOG" | grep -Eq 'send-|pane run|create|close|server'; then
    fail "the helper issued a mutating endpoint call: $(tr '\037' ' ' < "$LOG")"
  fi
  [ "$(FM_FAKE_HERDR_PANE_GONE=1 read_use)" = unknown ] || fail "a gone endpoint must read unknown"
  expect_screen codex 65% "live Codex endpoint" '›' '  Context 65% used'
  [ "$(FM_FAKE_HERDR_PANE_GONE=1 read_use)" = unknown ] || fail "a gone codex worker must read unknown"
  PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" "$HELPER" missing >/dev/null 2>&1 \
    && fail "an unrecorded task must be refused"
  pass "the helper is read-only and reads unknown for a gone endpoint"
}

test_screen_runtimes
test_agy_busy_context_requires_background_panel
test_codex_context_comes_from_the_worker_footer
test_gone_endpoint_and_read_only
