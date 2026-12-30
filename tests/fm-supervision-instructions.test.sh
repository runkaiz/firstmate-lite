#!/usr/bin/env bash
# Tests for harness-aware supervision instruction rendering.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-supervision-instructions)
RENDER="$ROOT/bin/fm-supervision-instructions.sh"

test_selected_harness_block_only() {
  local out
  out=$("$RENDER" --harness codex)
  assert_contains "$out" "SUPERVISION OPERATING INSTRUCTIONS - primary harness: codex" "codex heading missing"
  assert_contains "$out" "Mode: Codex foreground checkpoint." "codex snippet missing"
  assert_contains "$out" "bin/fm-watch-checkpoint.sh" "codex checkpoint helper missing"
  assert_not_contains "$out" "Mode: Claude Stop-hook-owned supervision." "renderer printed the claude snippet too"
  assert_not_contains "$out" "Mode: omp (Oh My Pi) extension background wake." "renderer printed the omp snippet too"
  pass "renderer prints exactly the selected harness block"
}

test_unknown_fallback() {
  local out
  out=$("$RENDER" --harness not-real)
  assert_contains "$out" "primary harness: unknown" "unknown heading missing"
  assert_contains "$out" "Mode: Unknown harness fallback." "unknown fallback snippet missing"
  pass "renderer falls back to unknown.md for unverified harness names"
}

test_tracked_arm_acknowledgement_choices() {
  local harness out
  for harness in agy unknown; do
    out=$("$RENDER" --harness "$harness") || fail "could not render $harness wake instructions"
    assert_contains "$out" "If the drain prints \`WAKE_ACK_REQUIRED\`, acknowledge once after handling." \
      "$harness must condition acknowledgement on a handled wake"
    assert_contains "$out" "use \`bin/fm-watch-arm.sh --ack-through <sequence> --recovery-generation <generation>\`" \
      "$harness lost the generation-bound combined arm"
    assert_contains "$out" "Otherwise, run the printed \`bin/fm-wake-drain.sh\` command directly" \
      "$harness must reserve standalone acknowledgement for the alternative to a tracked arm"
    assert_not_contains "$out" "run the exact \`--ack-through\` command printed as \`WAKE_ACK_REQUIRED\`" \
      "$harness also required a standalone acknowledgement before the combined arm"
  done
  pass "agy and fallback instructions offer mutually exclusive acknowledgement commands"
}

test_conditional_stanzas() {
  local home config out
  home="$TMP_ROOT/conditional-home"
  config="$TMP_ROOT/conditional-config"
  mkdir -p "$home/state" "$home/config" "$config"
  out=$(FM_HOME="$home" FM_CONFIG_OVERRIDE="$config" "$RENDER" --harness codex --read-only 1)
  assert_contains "$out" "- Lock: read-only" "read-only stanza missing"
  assert_contains "$out" 'Mode: Codex foreground checkpoint.' "codex snippet missing"
  assert_not_contains "$out" "Source \`config/x-mode.env\`" "snippet kept the repo-relative x-mode config path"
  pass "renderer includes read-only current-state stanza"
}

test_repair_lines() {
  local home out
  home="$TMP_ROOT/repair-home"
  mkdir -p "$home/state" "$home/config"
  out=$(FM_HOME="$home" FM_CODEX_WATCH_CHECKPOINT=7 "$RENDER" --harness codex --repair-line)
  assert_contains "$out" "bin/fm-watch-checkpoint.sh --seconds 7" "codex repair line did not use checkpoint helper and env override"

  out=$(FM_HOME="$home" "$RENDER" --harness claude --queue-pending 1 --repair-line)
  assert_contains "$out" "After draining queued wakes" "queue-pending prefix missing"
  assert_contains "$out" "watcher supervision needs Stop-owned automatic recovery" "claude pre-verification repair line is not neutral"
  assert_not_contains "$out" "is broken" "claude pre-verification repair line claimed a verified mechanism failure"
  assert_not_contains "$out" "FAILED" "claude pre-verification repair line emitted a verified failure notice"
  assert_not_contains "$out" "manual background" "claude pre-verification repair line directed a manual background arm"
  assert_not_contains "$out" "bin/fm-watch-arm.sh" "claude pre-verification repair line directed an arm command"

  : > "$home/config/x-mode.env"
  out=$(FM_HOME="$home" FM_CODEX_WATCH_CHECKPOINT=7 "$RENDER" --harness codex --repair-line)
  assert_contains "$out" "bin/fm-watch-checkpoint.sh --seconds 7" "x-mode codex repair line lost the checkpoint helper"

  out=$(FM_HOME="$home" "$RENDER" --harness omp --read-only 1 --repair-line)
  assert_contains "$out" "session holding the fleet lock" "read-only repair line missing"

  out=$(FM_HOME="$home" "$RENDER" --harness omp --repair-line)
  assert_contains "$out" "omp tool fm_watch_arm_omp" "omp repair line does not direct the model to the extension-owned tool"
  assert_contains "$out" ".omp/extensions/fm-primary-turnend-guard.ts" "omp repair line does not name its own turn-end extension"
  pass "renderer repair-line mode is harness-aware and honors conditional state"
}

test_cross_harness_ordinary_continuation_and_repair_matrix() {
  local ordinary out

  out=$("$RENDER" --harness omp)
  assert_contains "$out" "primary harness: omp" "omp heading missing"
  assert_contains "$out" "Mode: omp (Oh My Pi) extension background wake." "omp snippet missing"
  assert_contains "$out" "the omp extension already owns watcher continuity" "omp ordinary-wake line does not leave continuity to the extension"
  assert_contains "$out" ".omp/extensions/fm-primary-omp-watch.ts" "omp snippet did not substitute its watch extension path"
  assert_not_contains "$out" "__FM_OMP_EXT__" "omp snippet left a placeholder unsubstituted"
  assert_not_contains "$out" "__FM_OMP_TURNEND_EXT__" "omp snippet left the turn-end placeholder unsubstituted"
  assert_not_contains "$out" "project trust" "omp snippet must not carry Pi's trust prerequisite"
  out=$("$RENDER" --harness omp --repair-line)
  assert_contains "$out" "fm_watch_arm_omp" "omp recovery line lost the extension-owned repair tool"

  out=$("$RENDER" --harness claude)
  ordinary=$(printf '%s\n' "$out" | grep -F -- '- Ordinary wake:')
  assert_contains "$ordinary" "Stop-owned auto-arm" "claude ordinary-wake line does not leave continuity to the Stop hook"
  assert_contains "$ordinary" "bin/fm-claude-stop-autoarm.sh" "claude ordinary-wake line lost the auto-arm script name"
  assert_contains "$ordinary" "do not arm another cycle" "claude ordinary-wake line does not forbid a model re-arm"
  assert_not_contains "$ordinary" "bin/fm-watch-arm.sh" "claude ordinary-wake line incorrectly calls the manual arm"
  out=$("$RENDER" --harness claude --repair-line)
  assert_contains "$out" "watcher supervision needs Stop-owned automatic recovery" "claude recovery line lost its neutral automatic-recovery guidance"
  assert_not_contains "$out" "is broken" "claude recovery line claimed failure before verification"
  assert_not_contains "$out" "bin/fm-watch-arm.sh" "claude recovery line must not create a repeatable manual arm loop"

  out=$("$RENDER" --harness codex)
  ordinary=$(printf '%s\n' "$out" | grep -F -- '- Ordinary wake:')
  assert_contains "$ordinary" "next foreground" "codex ordinary-wake line lost its foreground checkpoint"
  assert_contains "$ordinary" "bin/fm-watch-checkpoint.sh" "codex ordinary-wake line lost the checkpoint command"
  assert_not_contains "$ordinary" "bin/fm-watch-arm.sh" "codex ordinary-wake line incorrectly uses a background arm"
  out=$("$RENDER" --harness codex --repair-line)
  assert_contains "$out" "foreground checkpoint" "codex recovery line lost its checkpoint repair"
  assert_contains "$out" "bin/fm-watch-checkpoint.sh" "codex recovery line lost the checkpoint command"

  out=$("$RENDER" --harness agy)
  assert_contains "$out" "primary harness: agy" "agy heading missing"
  assert_contains "$out" "Mode: Antigravity CLI continuous background supervision." "agy snippet missing"
  assert_contains "$out" "\`bin/fm-watch-arm.sh\` as its own agy \`run_command\`" "agy standalone arm missing"
  assert_contains "$out" "Omit \`NotificationTimeoutSeconds\`" "agy timeout omission missing"
  assert_contains "$out" 'WaitMsBeforeAsync: 1000' "agy background threshold missing"
  assert_contains "$out" 'IsDaemon: false' "agy tracked task setting missing"
  assert_not_contains "$out" "bin/fm-watch-checkpoint.sh" "agy still prescribes a bounded wait"
  ordinary=$(printf '%s\n' "$out" | grep -F -- '- Ordinary wake:')
  assert_contains "$ordinary" "re-arm with bin/fm-watch-arm.sh" "agy ordinary wake lost its arm command"
  assert_not_contains "$out" "Mode: Unknown harness fallback." "agy rendered the unknown protocol"
  out=$("$RENDER" --harness agy --repair-line)
  assert_contains "$out" "bin/fm-watch-arm.sh as one tracked agy run_command" "agy recovery line lost its tracked arm"
  assert_not_contains "$out" "bin/fm-watch-checkpoint.sh" "agy recovery still prescribes a bounded wait"

  pass "renderer preserves every harness ordinary-continuation and missing-cycle repair path"
}

test_proactive_preference_and_instruction_delivery() {
  local home config command out harness baseline
  home="$TMP_ROOT/proactive-home"
  config="$TMP_ROOT/proactive-config"
  command="$ROOT/bin/fm-proactive.sh"
  mkdir -p "$home/state" "$config"
  export FM_HOME="$home" FM_CONFIG_OVERRIDE="$config"
  assert_equals "$(bash "$command" status)" 'PROACTIVE MODE: off' 'absent preference must be off'
  [ ! -e "$config/proactive" ] || fail 'status wrote a preference'
  baseline=$(bash "$RENDER" --harness codex)
  assert_equals "$(bash "$command")" 'PROACTIVE MODE: on' 'bare command must toggle on'
  assert_equals "$(cat "$config/proactive")" on 'toggle did not persist'
  for harness in claude codex omp agy unknown; do
    out=$(bash "$RENDER" --harness "$harness")
    assert_contains "$out" 'PROACTIVE MODE: on' "$harness lost persisted mode"
    assert_contains "$out" 'an unambiguous bounded reversible defect repair is authorized' "$harness lost repair policy"
    assert_contains "$out" 'already-approved next steps without a fresh permission question' "$harness lost continuation policy"
    assert_contains "$out" 'independent approved work continues' "$harness lost ambiguity handling"
    assert_contains "$out" 'Honor explicit stops, holds' "$harness lost explicit stop policy"
    assert_contains "$out" 'It authorizes no unrelated project' "$harness lost scope limits"
    assert_contains "$out" 'GPU/resource spending grants' "$harness lost resource boundary"
  done
  out=$(bash "$ROOT/bin/fm-wake-drain.sh" 2> "$home/drain.err")
  assert_equals "$out" '' 'empty wake presentation was not silent'
  assert_not_contains "$(cat "$home/drain.err")" 'PROACTIVE MODE:' 'empty drain emitted mode context'
  bash -c 'source "$1"; fm_wake_append heartbeat proactive-test "heartbeat: proactive-test"' _ \
    "$ROOT/bin/fm-wake-lib.sh" || fail 'could not queue wake'
  out=$(bash "$ROOT/bin/fm-wake-drain.sh" 2> "$home/drain.err")
  assert_equals "$out" "$(cat "$home/state/.wake-queue")" 'first presentation altered structured wake records'
  assert_not_contains "$(cat "$home/drain.err")" 'PROACTIVE MODE:' 'first presentation emitted mode context'
  assert_not_contains "$(cat "$home/drain.err")" 'queued wakes pending' 'first presentation repeated the queue warning'
  assert_contains "$(cat "$home/drain.err")" 'WAKE_ACK_REQUIRED:' 'first presentation lost acknowledgement instructions'
  out=$(bash "$ROOT/bin/fm-wake-drain.sh" 2> "$home/drain.err")
  assert_equals "$out" "$(cat "$home/state/.wake-queue")" 'retry lost the unacknowledged wake'
  assert_not_contains "$(cat "$home/drain.err")" 'PROACTIVE MODE:' 'retry repeated unchanged mode context'
  assert_contains "$(cat "$home/drain.err")" 'WAKE_ACK_REQUIRED:' 'retry lost acknowledgement instructions'
  assert_equals "$(bash "$command" off)" 'PROACTIVE MODE: off' 'explicit off failed'
  out=$(bash "$ROOT/bin/fm-wake-drain.sh" 2> "$home/drain.err")
  assert_equals "$out" "$(cat "$home/state/.wake-queue")" 'off context altered structured wake records'
  assert_not_contains "$(cat "$home/drain.err")" 'PROACTIVE MODE:' 'preference change emitted mode context'
  local sequence generation
  read -r sequence generation < <(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9]*\) --recovery-generation \(.*\)$/\1 \2/p' "$home/drain.err")
  bash "$ROOT/bin/fm-wake-drain.sh" --ack-through "$sequence" --recovery-generation "$generation"
  bash -c 'source "$1"; fm_wake_append heartbeat proactive-next "heartbeat: proactive-next"' _ \
    "$ROOT/bin/fm-wake-lib.sh" || fail 'could not queue second wake'
  out=$(bash "$ROOT/bin/fm-wake-drain.sh" 2> "$home/drain.err")
  assert_contains "$out" 'heartbeat: proactive-next' 'new generation lost its wake'
  assert_not_contains "$(cat "$home/drain.err")" 'PROACTIVE MODE:' 'new generation emitted mode context'
  assert_equals "$(bash "$RENDER" --harness codex)" "$baseline" 'off did not restore baseline instructions'
  assert_contains "$(bash "$command" instructions)" 'any earlier proactive instruction is inactive' 'off failed to revoke old context'
  assert_equals "$(bash "$command")" 'PROACTIVE MODE: on' 'toggle after off failed'
  assert_equals "$(bash "$command")" 'PROACTIVE MODE: off' 'second toggle failed'
  printf 'ON\n' > "$config/proactive"
  out=$(bash "$command" instructions 2>&1)
  assert_contains "$out" 'invalid or unreadable preference' 'malformed preference lacks diagnostic'
  assert_contains "$out" 'PROACTIVE MODE: off' 'malformed preference enabled mode'
  if bash "$command" > /dev/null 2>&1; then fail 'toggle silently overwrote malformed preference'; fi
  assert_equals "$(cat "$config/proactive")" ON 'toggle damaged malformed preference'
  bash "$command" off >/dev/null || fail 'explicit off could not repair malformed preference'
  printf 'on\n\n' > "$config/proactive"
  assert_equals "$(bash "$command" status 2>/dev/null)" 'PROACTIVE MODE: off' 'extra lines enabled mode'
  printf 'on\000\n' > "$config/proactive"
  assert_equals "$(bash "$command" status 2>/dev/null)" 'PROACTIVE MODE: off' 'NUL bytes enabled mode'
  rm "$config/proactive"
  mkdir "$config/proactive"
  if bash "$command" on >/dev/null 2>&1; then fail 'directory preference falsely reported a saved choice'; fi
  rmdir "$config/proactive"
  unset FM_CONFIG_OVERRIDE
  bash "$command" on >/dev/null
  assert_equals "$(cat "$home/config/proactive")" on 'FM_HOME did not select home'
  unset FM_HOME
  FM_ROOT_OVERRIDE="$home" bash "$command" off >/dev/null
  assert_equals "$(cat "$home/config/proactive")" off 'legacy root override did not select home'
  pass 'proactive preference persists, restores baseline, rejects malformed state, and reaches every supervision renderer'
}

test_selected_harness_block_only
test_unknown_fallback
test_tracked_arm_acknowledgement_choices
test_conditional_stanzas
test_repair_lines
test_cross_harness_ordinary_continuation_and_repair_matrix
test_proactive_preference_and_instruction_delivery
