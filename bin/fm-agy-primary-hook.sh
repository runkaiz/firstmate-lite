#!/usr/bin/env bash
# Antigravity CLI workspace hook transport for native SessionStart, PreToolUse,
# and Stop. The existing Firstmate scripts own startup, watcher policy and
# turn-end decisions. Every eligible primary hook also records the per-process
# hook proof that bin/fm-lock.sh requires before a fresh agy process may take
# the lock. agy consumes JSON on stdout with exit status 0.
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT=${FM_ROOT_OVERRIDE:-${SCRIPT_DIR%/bin}}
HOME_DIR=${FM_HOME:-$ROOT}
STATE=${FM_STATE_OVERRIDE:-$HOME_DIR/state}

# shellcheck source=bin/fm-gate-refuse-lib.sh
. "$SCRIPT_DIR/fm-gate-refuse-lib.sh"
# shellcheck source=bin/fm-primary-scope-lib.sh
. "$SCRIPT_DIR/fm-primary-scope-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"

payload=$(cat)
event=$(jq -er '.hookEventName | strings' <<< "$payload" 2>/dev/null) || exit 0
workspace=$(jq -er '.cwd | strings | select(startswith("/"))' <<< "$payload" 2>/dev/null) || workspace=
if [ -z "$workspace" ] || ! [ "$workspace" -ef "$HOME_DIR" ] ||
   fm_is_gate_agent "$ROOT" || ! fm_primary_root_matches "$ROOT"; then
  [ "$event" != PreToolUse ] || printf '%s\n' '{"decision":"allow"}'
  exit 0
fi

# Prove to bin/fm-lock.sh that this agy process runs the workspace hooks, so a
# session refused at SessionStart, or resumed in a new process, can still take
# a free lock later. The shared lock lib owns the proof contract.
case "$event" in
  SessionStart|PreToolUse|Stop) fm_agy_hook_proof_record "$STATE" >/dev/null 2>&1 || : ;;
esac

case "$event" in
  SessionStart)
    # agy does not identify the session-open source. Re-emit for a process
    # that already completed startup; a new lock owner runs the full digest.
    [ "$("$SCRIPT_DIR/fm-harness.sh")" = agy ] || exit 0
    FM_AGY_SESSION_START_HOOK=1 "$SCRIPT_DIR/fm-sessionstart-run.sh" --source clear </dev/null |
      jq -Rs 'if length == 0 then {} else {injectSteps: [{systemMessage: {systemMessage: .}}]} end'
    ;;
  PreToolUse)
    tool=$(jq -er '.toolCall.name | strings' <<< "$payload" 2>/dev/null) || tool=
    case "$tool" in
      invoke_subagent|define_subagent)
        if [ "${FM_ALLOW_SUBAGENT:-}" != 1 ]; then
          printf '%s\n' '{"decision":"deny","reason":"Use Firstmate dispatch for project work so it has a durable task record."}'
          exit 0
        fi
        ;;
      run_command)
        cmd=$(jq -er '.toolCall.args.CommandLine | strings' <<< "$payload" 2>/dev/null) || cmd=
        set -- --command "$cmd"
        if jq -e '.toolCall.args.IsDaemon == true' <<< "$payload" >/dev/null 2>&1; then
          set -- "$@" --daemon
        fi
        decision=$("$SCRIPT_DIR/fm-arm-pretool-check.sh" "$@" 2>/dev/null)
        if [ "$?" -eq 2 ] && [ -n "$decision" ]; then
          printf '%s\n' "$decision"
          exit 0
        fi
        ;;
    esac
    printf '%s\n' '{"decision":"allow"}'
    ;;
  Stop)
    # One forced continuation per turn. Cancellation belongs to the operator.
    if jq -e '.continuationActive == false and .terminationReason == "NO_TOOL_CALL"' <<< "$payload" >/dev/null 2>&1 &&
       fm_session_lock_owned_by_self "$STATE"; then
      # The shared guard only writes the block reason to stderr.
      reason=$("$SCRIPT_DIR/fm-turnend-guard.sh" 2>&1 >/dev/null <<< '{}')
      if [ "$?" -eq 2 ]; then
        jq -n --arg reason "$reason" '{decision: "continue", reason: $reason}'
        exit 0
      fi
    fi
    printf '%s\n' '{}'
    ;;
esac
