#!/usr/bin/env bash
# Print how much of its context window a live worker has used.
# Usage:
#   fm-context-use.sh <task-id>     `<N>%` (rounded down) or `unknown`
#
# Read-only: it reads the recorded endpoint's screen and never types into a
# worker, starts a session server, or writes anything.
# `unknown` with exit 0 means no reliable reading: the endpoint is gone, the
# runtime is unrecognized, or its reading is absent. It is never a guess.
#
# This file owns the per-runtime parsing. docs/verification/runtime-backends.md
# ("Worker context use") records the evidence behind each shape:
#   claude   `ctx N%` cell in the row below the composer, which the user's own
#            Claude status line must print; without such a status line, unknown
#   agy      `ctx N%` label on the composer's closing rule
#   pi, omp  `N%/<window>` cell in the status row
#   codex    context percentage in the worker's visible footer
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

usage() {
  sed -n '2,4{s/^# \{0,1\}//;p;}' "$0"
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

parse_codex() {
  awk '
    NF { footer = $0 }
    END {
      count = split(footer, cells, /[[:blank:]]+·[[:blank:]]+|[[:blank:]][[:blank:]]+/)
      for (i = 1; i <= count; i++) {
        cell = cells[i]
        sub(/^[[:blank:]]+/, "", cell)
        sub(/[[:blank:]]+$/, "", cell)
        if (cell ~ /^Context (100|[1-9]?[0-9])% used$/) {
          print substr(cell, 9) + 0
          exit
        }
        if (cell ~ /^Context (100|[1-9]?[0-9])% left$/)
          remaining = substr(cell, 9) + 0
        if (cell ~ /^[1-9]?[0-9]% context left$/)
          remaining = cell + 0
      }
      if (remaining != "") print 100 - remaining
    }'
}

context_use() {  # <task-id>
  local meta="$STATE/$1.meta" harness backend target screen value=''
  harness=$(fm_meta_get "$meta" harness)
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  # Prove the endpoint first: a capture of a stopped session would start it.
  if [ -n "$target" ] && fm_backend_target_exists "$backend" "$target" >/dev/null 2>&1; then
    case "$harness" in
      codex)
        if screen=$(fm_backend_visible_capture "$backend" "$target" "fm-$1" 2>/dev/null); then
          value=$(printf '%s\n' "$screen" | parse_codex)
        fi
        ;;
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
  ''|-*|*/*) usage >&2; exit 2 ;;
  *)
    if [ ! -f "$STATE/$1.meta" ] || ! fm_meta_is_worker "$STATE/$1.meta"; then
      echo "fm-context-use: no ship or scout task record for $1" >&2
      exit 1
    fi
    context_use "$1"
    ;;
esac
