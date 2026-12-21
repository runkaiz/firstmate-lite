#!/usr/bin/env bash
# Behavior tests for the per-adapter semantic busy-state wiring that
# bin/fm-spawn.sh installs under the contract owned by bin/fm-busy-lib.sh.
#
# These tests run the REAL fm-spawn against a fake herdr pane and a native
# task copy, then drive the generated adapter artifact (the Pi extension,
# the OpenCode plugin) in a plain Node host, so the artifact, the real
# bin/fm-busy-event.sh writer, and the real classifier are exercised together
# with no live harness session.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-busy-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-busy-adapter-wiring)

make_spawn_case() {  # <name> <harness> <id>
  local name=$1 harness=$2 id=$3 case_dir home proj wt fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt=$(fm_test_native_wt "$home" "$id")
  fakebin=$(make_spawn_fakebin "$case_dir/fake" pi omp opencode claude codex gemini)
  fm_test_spawn_home "$home" "$harness"
  fm_test_spawn_project "$proj"
  fm_test_spawn_brief "$home" "$id"
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin"
}

run_spawn() {  # <home> <wt> <fakebin> <spawn-args...>
  # Every case here is a ship spawn, which carries an explicit delivery contract
  # (AGENTS.md section 7); these tests are about busy-state wiring, so they pass a
  # fixed valid one.
  local home=$1 wt=$2 fakebin=$3
  shift 3
  GROK_HOME="$home/grok-home" \
    fm_test_run_spawn "$home" "$wt" "$fakebin" "$@" --mode no-mistakes --yolo off
}

read_case_record() {
  # shellcheck disable=SC2034 # CASE_DIR is part of the shared record shape
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR <<EOF
$1
EOF
}

classify() {  # <harness> <id> <state-dir>
  fm_busy_classify herdr fake:w1:p1 "$1" "$2" "$3"
}

# drive_pi_ext <ext-path> <mode>: load the generated Pi extension in a plain
# Node host and fire one lifecycle handler. Modes: agent-start, settle-idle,
# settle-continuing, turn-end.
drive_pi_ext() {
  EXT_PATH="$1" MODE="$2" node --input-type=module 2>&1 <<'EOF'
import { pathToFileURL } from "node:url";
const mod = await import(pathToFileURL(process.env.EXT_PATH).href);
const handlers = {};
mod.default({ on: (name, fn) => { handlers[name] = fn; }, events: { on: (name, fn) => { handlers[name] = fn; } } });
const ctx = { isIdle: () => process.env.MODE !== "settle-continuing" };
switch (process.env.MODE) {
  case "agent-start": await handlers["agent_start"]({}, ctx); break;
  case "settle-idle": await handlers["agent_settled"]({}, ctx); break;
  case "settle-continuing": await handlers["agent_settled"]({}, ctx); break;
  case "settle-then-start":
    await handlers["agent_settled"]({}, ctx);
    await handlers["agent_start"]({}, ctx);
    break;
  case "turn-end": await handlers["turn_end"]({}, ctx); break;
  case "progress": await handlers["codex-native:progress"]({ type: "commandExecution", phase: "completed" }); break;
  default: throw new Error("unknown mode " + process.env.MODE);
}
if (["turn-end", "progress"].includes(process.env.MODE)) {
  await new Promise((resolve) => setTimeout(resolve, 200));
}
EOF
}

test_pi_extension_semantic_lifecycle() {
  local rec id=busy-pi-1 out state ext
  rec=$(make_spawn_case pi-lifecycle pi "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "pi spawn should succeed: $out"
  state="$HOME_DIR/state"
  ext="$state/$id.pi-ext.ts"
  assert_present "$ext" "pi spawn did not write the per-task extension"

  out=$(classify pi "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "seed after spawn must be 'busy fm-spawn', got '$out'"

  rm -f "$state/$id.turn-ended"
  out=$(drive_pi_ext "$ext" progress) || fail "native progress drive failed: $out"
  [ -f "$state/$id.progress" ] || fail "native progress did not write its separate marker"
  [ ! -e "$state/$id.turn-ended" ] || fail "native progress fabricated a completed turn"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "native progress changed semantic state: $out"
  out=$(drive_pi_ext "$ext" turn-end) || fail "turn_end drive failed: $out"
  [ -f "$state/$id.turn-ended" ] || fail "turn_end did not write the notification marker"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "turn_end must stay a notification, not a state edge, got '$out'"

  out=$(drive_pi_ext "$ext" settle-idle) || fail "agent_settled drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "idle pi-ext" ] || fail "agent_settled with isIdle must classify 'idle pi-ext', got '$out'"

  out=$(drive_pi_ext "$ext" agent-start) || fail "agent_start drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy pi-ext" ] || fail "agent_start must classify 'busy pi-ext', got '$out'"

  out=$(drive_pi_ext "$ext" settle-continuing) || fail "continuing settle drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy pi-ext" ] || fail "a settle while another run continues must stay busy, got '$out'"

  out=$(drive_pi_ext "$ext" settle-idle) || fail "final settle drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "idle pi-ext" ] || fail "the final settle must classify idle, got '$out'"
  pass "pi extension reports agent_start busy, settles idle only via ctx.isIdle(), and keeps turn_end a notification"
}

test_pi_extension_serializes_settle_before_next_start() {
  local rec id=busy-pi-order out state ext
  rec=$(make_spawn_case pi-order pi "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "pi spawn should succeed: $out"
  state="$HOME_DIR/state"
  ext="$state/$id.pi-ext.ts"

  out=$(drive_pi_ext "$ext" settle-then-start) || fail "settle/start drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy pi-ext" ] || fail "a fresh agent_start after agent_settled must win, got '$out'"
  pass "pi extension awaits agent_settled before the next agent_start without a test delay"
}

test_pi_extension_stale_incarnation_rejected() {
  local rec id=busy-pi-2 out state ext
  rec=$(make_spawn_case pi-stale pi "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "pi spawn should succeed: $out"
  state="$HOME_DIR/state"
  ext="$state/$id.pi-ext.ts"
  # A re-arm (a rewired incarnation) supersedes the gen embedded in the old
  # extension file: its late events must be rejected and never change state.
  "$ROOT/bin/fm-busy-event.sh" arm "$state" "$id" >/dev/null
  out=$(drive_pi_ext "$ext" settle-idle) || fail "stale settle drive failed: $out"
  out=$(classify pi "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "a stale extension event must not change state, got '$out'"
  out=$(drive_pi_ext "$ext" progress) || fail "stale progress drive failed: $out"
  [ ! -e "$state/$id.progress" ] || fail "stale native progress refreshed the new incarnation"
  rm -f "$state/$id.turn-ended"
  out=$(drive_pi_ext "$ext" turn-end) || fail "stale turn_end drive failed: $out"
  [ ! -e "$state/$id.turn-ended" ] || fail "a stale Pi turn end wrote a notification for the replacement"
  pass "pi extension events from a superseded incarnation are rejected as stale"
}

test_omp_turn_end_keeps_busy_state_and_rejects_stale_writers() {
  local rec id=busy-omp-1 out state ext gen
  rec=$(make_spawn_case omp-lifecycle omp "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "Oh My Pi spawn should succeed: $out"
  state="$HOME_DIR/state"
  ext="$state/$id.omp-ext.ts"
  gen=$(cat "$state/$id.busy-gen")
  out=$(drive_pi_ext "$ext" turn-end) || fail "Oh My Pi turn_end drive failed: $out"
  case "$(cat "$state/$id.turn-ended")" in "turn-end:$gen:"*) ;; *) fail "Oh My Pi turn end lacked its generation" ;; esac
  [ "$(classify omp "$id" "$state")" = "busy fm-spawn" ] || fail "Oh My Pi notification changed the busy state"
  "$ROOT/bin/fm-busy-event.sh" arm "$state" "$id" >/dev/null
  rm -f "$state/$id.turn-ended"
  out=$(drive_pi_ext "$ext" turn-end) || fail "stale Oh My Pi turn_end drive failed: $out"
  [ ! -e "$state/$id.turn-ended" ] || fail "a stale Oh My Pi turn end wrote a notification"
  pass "Oh My Pi turn ends are generation-bound notifications without semantic state changes"
}

run_claude_hook() {  # <settings.json> <hook-event>
  local cmd
  cmd=$(jq -r ".hooks[\"$2\"][0].hooks[0].command" "$1")
  [ -n "$cmd" ] && [ "$cmd" != null ] || fail "no $2 hook command in $1"
  sh -c "$cmd"
}

test_claude_preserves_tracked_project_settings() {
  local rec id=tracked-cl-1 out before
  rec=$(make_spawn_case claude-tracked claude "$id")
  read_case_record "$rec"
  mkdir -p "$PROJ_DIR/.claude"
  printf '%s\n' '{"permissions":{"deny":["Read(private)"]},"env":{"PROJECT_SETTING":"retained"}}' > "$PROJ_DIR/.claude/settings.local.json"
  git -C "$PROJ_DIR" add -f .claude/settings.local.json
  git -C "$PROJ_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm project-settings
  git -C "$PROJ_DIR" push --quiet origin HEAD:main
  before="$CASE_DIR/project-settings.before.json"
  cp "$PROJ_DIR/.claude/settings.local.json" "$before"
  out=$(FM_FAKE_LAUNCH_LOG="$CASE_DIR/launch.log" run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "claude spawn with project settings failed: $out"
  cmp -s "$before" "$WT_DIR/.claude/settings.local.json" || fail "spawn overwrote tracked project settings"
  assert_present "$HOME_DIR/state/$id.claude-settings.json" "private session hooks were not created"
  perl -e 'exit((((stat($ARGV[0]))[2] & 0777) == 0600) ? 0 : 1)' "$HOME_DIR/state/$id.claude-settings.json" \
    || fail "private Claude settings are not mode 0600"
  assert_contains "$(cat "$CASE_DIR/launch.log")" "$id.claude-settings.json" "launch did not use the private settings file"
  git -C "$WT_DIR" add -A
  [ -z "$(git -C "$WT_DIR" diff --cached --name-only)" ] || fail "staging project changes captured private generated wiring"
  pass "Claude preserves tracked project settings and keeps generated wiring outside project staging"
}

test_raw_claude_preserves_existing_project_settings() {
  local rec id=tracked-raw-cl-1 out rc before
  rec=$(make_spawn_case claude-raw-tracked claude "$id")
  read_case_record "$rec"
  mkdir -p "$PROJ_DIR/.claude"
  printf '%s\n' '{"project":"keep"}' > "$PROJ_DIR/.claude/settings.local.json"
  git -C "$PROJ_DIR" add -f .claude/settings.local.json
  git -C "$PROJ_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm project-settings
  git -C "$PROJ_DIR" push --quiet origin HEAD:main
  before="$CASE_DIR/project-settings.before.json"
  cp "$PROJ_DIR/.claude/settings.local.json" "$before"
  rc=0
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR" 'claude --model sonnet') || rc=$?
  [ "$rc" -ne 0 ] || fail "raw Claude launch replaced an existing project settings file"
  cmp -s "$before" "$WT_DIR/.claude/settings.local.json" || fail "raw refusal changed project settings"
  assert_contains "$out" "cannot replace existing project settings" "raw refusal did not explain the preserved settings"
  pass "custom Claude commands preserve existing project settings and name the canonical alternative"
}

test_claude_hooks_semantic_lifecycle() {
  local rec id=busy-cl-1 out state settings
  rec=$(make_spawn_case claude-lifecycle claude "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "claude spawn should succeed: $out"
  state="$HOME_DIR/state"
  settings="$HOME_DIR/state/$id.claude-settings.json"
  assert_present "$settings" "claude spawn did not write hook settings"
  jq -e . "$settings" >/dev/null || fail "claude hook settings are not valid JSON"
  for ev in UserPromptSubmit Stop StopFailure SessionEnd; do
    jq -e ".hooks[\"$ev\"]" "$settings" >/dev/null || fail "claude hook settings lack $ev"
  done

  out=$(classify claude "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "seed after spawn must be 'busy fm-spawn', got '$out'"

  rm -f "$state/$id.turn-ended"
  run_claude_hook "$settings" Stop || fail "Stop hook command failed"
  [ -f "$state/$id.turn-ended" ] || fail "Stop no longer touches the notification marker"
  out=$(classify claude "$id" "$state")
  [ "$out" = "idle claude-hook" ] || fail "Stop must classify 'idle claude-hook', got '$out'"

  run_claude_hook "$settings" UserPromptSubmit || fail "UserPromptSubmit hook command failed"
  out=$(classify claude "$id" "$state")
  [ "$out" = "busy claude-hook" ] || fail "UserPromptSubmit must classify 'busy claude-hook', got '$out'"

  run_claude_hook "$settings" StopFailure || fail "StopFailure hook command failed"
  out=$(classify claude "$id" "$state")
  [ "$out" = "idle claude-hook" ] || fail "StopFailure must classify idle so an API error cannot strand busy, got '$out'"

  run_claude_hook "$settings" UserPromptSubmit
  run_claude_hook "$settings" SessionEnd || fail "SessionEnd hook command failed"
  out=$(classify claude "$id" "$state")
  [ "$out" = "idle claude-hook" ] || fail "SessionEnd must classify idle, got '$out'"
  pass "claude hooks open on UserPromptSubmit and close on Stop, StopFailure, and SessionEnd"
}

test_claude_hooks_stale_incarnation_harmless() {
  local rec id=busy-cl-2 out state settings
  rec=$(make_spawn_case claude-stale claude "$id")
  read_case_record "$rec"
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "claude spawn should succeed: $out"
  state="$HOME_DIR/state"
  settings="$HOME_DIR/state/$id.claude-settings.json"
  "$ROOT/bin/fm-busy-event.sh" arm "$state" "$id" >/dev/null
  run_claude_hook "$settings" UserPromptSubmit \
    || fail "a stale-gen hook must still exit 0 so Claude's lifecycle is never broken"
  run_claude_hook "$settings" Stop || fail "a retired Stop hook must still exit 0"
  [ ! -e "$state/$id.turn-ended" ] || fail "a retired Stop hook wrote a turn-ended notification"
  out=$(classify claude "$id" "$state")
  [ "$out" = "busy fm-spawn" ] || fail "a stale-gen hook event must not change state, got '$out'"
  pass "claude hook events from a superseded incarnation are rejected without breaking the hook"
}

test_codex_unverified_until_a_semantic_source_exists() {
  local rec id=busy-cx-1 out state launch gen marker
  rec=$(make_spawn_case codex-unverified codex "$id")
  read_case_record "$rec"
  out=$(FM_FAKE_LAUNCH_LOG="$CASE_DIR/codex-launch.log" run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" "$PROJ_DIR")
  expect_code 0 $? "codex spawn should succeed: $out"
  state="$HOME_DIR/state"
  assert_absent "$state/$id.busy-gen" "codex must not arm a busy contract with no verified semantic source"
  assert_absent "$WT_DIR/.codex/hooks.json" "codex must not install unverified busy hooks"
  assert_contains "$out" 'spawned '"$id"' harness=codex' "codex spawn did not complete normally"
  out=$(classify codex "$id" "$state")
  [ "$out" = "unknown codex-unverified" ] || fail "codex must classify 'unknown codex-unverified', got '$out'"
  out=$(fm_busy_classify herdr fake:w1:p1 codex "$id" "$state" '• Working (6s • esc to interrupt)')
  [ "$out" = "unknown codex-unverified" ] || fail "codex must not fall back to footer text, got '$out'"
  cat > "$FAKEBIN_DIR/codex" <<'SH'
#!/usr/bin/env bash
for arg; do
  case "$arg" in notify=*) config=${arg#notify=} ;; esac
done
[ -n "${config:-}" ] || exit 2
args=()
while IFS= read -r value; do args+=("$value"); done < <(jq -r '.[]' <<< "$config")
"${args[@]}" '{"type":"agent-turn-complete"}'
SH
  launch=$(grep -F 'notify=' "$CASE_DIR/codex-launch.log" | tail -1)
  [ -n "$launch" ] || fail "spawn did not emit a Codex launch with a notification command"
  PATH="$FAKEBIN_DIR:$PATH" sh -c "$launch" || fail "the generated Codex notification command failed"
  gen=$(sed -n 's/^spawn_gen=//p' "$state/$id.meta")
  marker=$(cat "$state/$id.turn-ended")
  case "$marker" in "turn-end:$gen:"*) ;; *) fail "Codex notification lacked its launch generation" ;; esac
  printf 'spawn_gen=s1.2.3\n' >> "$state/$id.meta"
  if PATH="$FAKEBIN_DIR:$PATH" sh -c "$launch" 2>/dev/null; then
    fail "a stale Codex notification was accepted"
  fi
  [ "$(cat "$state/$id.turn-ended")" = "$marker" ] || fail "a stale Codex notification rewrote the marker"
  pass "Codex reports generation-bound turn ends without arming an unverified busy-state source"
}

test_pi_extension_semantic_lifecycle
test_pi_extension_serializes_settle_before_next_start
test_pi_extension_stale_incarnation_rejected
test_omp_turn_end_keeps_busy_state_and_rejects_stale_writers
test_raw_claude_preserves_existing_project_settings
test_claude_preserves_tracked_project_settings
test_claude_hooks_semantic_lifecycle
test_claude_hooks_stale_incarnation_harmless
test_codex_unverified_until_a_semantic_source_exists

echo "all fm-busy-adapter-wiring tests passed"
