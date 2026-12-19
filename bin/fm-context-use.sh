#!/usr/bin/env bash
# Print how much of its context window a live worker has used.
# Usage:
#   fm-context-use.sh <task-id>     `<N>%` (rounded down) or `unknown`
#   fm-context-use.sh --threshold   this home's rotation threshold, a bare integer
#
# Read-only: it reads the recorded endpoint's screen or the runtime's own
# session file and never types into a worker, starts a session server, or
# writes anything.
# `unknown` with exit 0 means no reliable reading: the endpoint is gone, the
# runtime is unrecognized, or its reading is absent. It is never a guess.
#
# This file owns the per-runtime parsing. docs/verification/runtime-backends.md
# ("Worker context use") owns the dated evidence behind each shape:
#   claude   `ctx N%` cell in the row below the composer, which the user's own
#            Claude status line must print; without such a status line, unknown
#   agy      `ctx N%` label on the composer's closing rule
#   pi, omp  `N%/<window>` cell in the status row
#   codex    last token_count event in the session file of the newest
#            interactive session started in the task's worktree since its launch
#
# The threshold is config/context-rotation-percent, one integer from 1 to 99.
# An absent file means 50; an invalid one warns and also means 50.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DEFAULT_THRESHOLD=50

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

usage() {
  sed -n '2,5{s/^# \{0,1\}//;p;}' "$0"
}

threshold() {
  local file="$CONFIG/context-rotation-percent" value
  if [ -e "$file" ]; then
    value=$(cat "$file" 2>/dev/null)
    case "$value" in
      [1-9]|[1-9][0-9]) printf '%s\n' "$value"; return 0 ;;
    esac
    echo "fm-context-use: $file must hold one integer from 1 to 99; using $DEFAULT_THRESHOLD" >&2
  fi
  printf '%s\n' "$DEFAULT_THRESHOLD"
}

# Only the last rows hold a footer; anything higher is transcript text that may
# merely quote one.
footer_rows() {
  grep -v '^[[:space:]]*$' | tail -n 6
}

# Each screen parser reads a capture on stdin and prints an integer or nothing.
parse_claude() {
  awk '/^[[:space:]]*────────/ { rows=""; seen=1; next } { rows=rows $0 "\n" } END { if (seen) printf "%s", rows }' \
    | sed -nE 's/^(.*[|])?[[:space:]]*ctx ([0-9]+)%[[:space:]]*([|].*)?$/\2/p' | tail -n 1
}

parse_agy() {
  footer_rows | sed -nE 's/^[[:space:]]*────────(─)* ctx ([0-9]+)% (─)+[[:space:]]*$/\2/p' | tail -n 1
}

parse_pi_omp() {
  footer_rows | sed -nE 's/^(.*[[:space:]])?([0-9]+)(\.[0-9]+)?%\/[0-9.]+[kKM]([[:space:]].*)?$/\2/p' | tail -n 1
}

# Session files sort by start time, so the first match walking backwards is the
# newest. Requiring a start no earlier than the recorded launch keeps a
# relaunched worker from reporting its predecessor's session.
read_codex() {  # <meta-file>
  local worktree physical launched sessions file
  command -v jq >/dev/null 2>&1 || return 0
  worktree=$(fm_meta_get "$1" worktree)
  [ -n "$worktree" ] || return 0
  physical=$(cd "$worktree" 2>/dev/null && pwd -P) || physical=$worktree
  launched=$(fm_meta_get "$1" spawn_gen)
  launched=${launched#s}
  launched=${launched%%.*}
  case "$launched" in ''|*[!0-9]*) return 0 ;; esac
  sessions="${CODEX_HOME:-${HOME:-}/.codex}/sessions"
  [ -d "$sessions" ] || return 0
  file=$(find "$sessions" -type f -name 'rollout-*.jsonl' | sort -r | while IFS= read -r file; do
    head -n 1 "$file" | jq -e --arg a "$worktree" --arg b "$physical" --argjson launched "$launched" '
      .payload | .source == "cli" and (.cwd == $a or .cwd == $b)
        and ((.timestamp | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) >= $launched)' \
      >/dev/null 2>&1 && { printf '%s' "$file"; break; }
  done)
  [ -n "$file" ] || return 0
  grep '"type":"token_count"' "$file" | jq -rR 'fromjson? | .payload.info
    | select((.model_context_window // 0) > 0 and .last_token_usage.total_tokens != null)
    | 100 * .last_token_usage.total_tokens / .model_context_window | floor' 2>/dev/null | tail -n 1
}

context_use() {  # <task-id>
  local meta="$STATE/$1.meta" harness backend target screen value=''
  harness=$(fm_meta_get "$meta" harness)
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  # Prove the endpoint first: a capture of a stopped session would start it.
  if [ -n "$target" ] && fm_backend_target_exists "$backend" "$target" >/dev/null 2>&1; then
    case "$harness" in
      codex) value=$(read_codex "$meta") ;;
      claude|agy|pi|omp)
        screen=$(fm_backend_capture "$backend" "$target" 40 "fm-$1" 2>/dev/null) || screen=''
        case "$harness" in
          claude) value=$(printf '%s\n' "$screen" | parse_claude) ;;
          agy) value=$(printf '%s\n' "$screen" | parse_agy) ;;
          *) value=$(printf '%s\n' "$screen" | parse_pi_omp) ;;
        esac
        ;;
    esac
  fi
  if [ -n "$value" ]; then printf '%s%%\n' "$value"; else printf 'unknown\n'; fi
}

[ "$#" -eq 1 ] || { usage >&2; exit 2; }
case "$1" in
  -h|--help) usage ;;
  --threshold) threshold ;;
  ''|-*|*/*) usage >&2; exit 2 ;;
  *)
    if [ ! -f "$STATE/$1.meta" ] || ! fm_meta_is_worker "$STATE/$1.meta"; then
      echo "fm-context-use: no ship or scout task record for $1" >&2
      exit 1
    fi
    context_use "$1"
    ;;
esac
