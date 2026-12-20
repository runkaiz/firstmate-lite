#!/usr/bin/env bash
# Print how much of its context window a live worker has used.
# Usage:
#   fm-context-use.sh [--busy] <task-id>     `<N>%` (rounded down) or `unknown`
#
# Read-only: it reads the recorded endpoint's screen and never types into a
# worker, starts a session server, or writes anything.
# `unknown` with exit 0 means no reliable reading: the endpoint is gone, the
# runtime is unrecognized, or its reading is absent. It is never a guess.
# With --busy, return a reading only for a Herdr worker with positive busy evidence.
# Use the semantic busy record when present; when absent, use passive Herdr
# activity or, for agy, the already captured screen's busy or background-step
# signatures (bin/fm-busy-lib.sh). The probe never starts a stopped server.
#
# This file owns the per-runtime parsing. docs/verification/runtime-backends.md
# ("Worker context use") records the evidence behind each shape:
#   claude   whole-number `ctx N%` cell in the row below the composer
#            (setup: docs/configuration.md#worker-context-readings)
#   agy      `ctx N%` label on the composer's closing rule
#   pi, omp  `N%/<window>` cell in the status row
#   codex    context percentage in the worker's visible footer, excluding
#            default-footer `100% context left` because it can mean no reading
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"

usage() {
  sed -n '2,4{s/^# \{0,1\}//;p;}' "$0"
}

# Each screen parser reads a capture on stdin and prints an integer or nothing.
parse_claude() {
  awk '
    /^[[:blank:]]*────────(─)*[[:blank:]]*$/ { footer = ""; closing = composer; composer = 0; next }
    /^[[:blank:]]*❯([[:blank:]]|$)/ { composer = 1; footer = ""; closing = 0 }
    NF && closing { footer = $0; closing = 0 }
    END { print footer }' \
    | sed -nE 's/^(.*[|])?[[:space:]]*ctx ([0-9]+)%[[:space:]]*([|].*)?$/\2/p'
}

# A background-task panel (`● [HH:MM:SS] <command> running` rows closed by a
# plain rule) may sit between the closing rule and the status row.
parse_agy() {
  awk '
    /^[[:blank:]]*>([[:blank:]]|$)/ { composer = 1; rule = ""; tasks = 0; next }
    /^[[:blank:]]*────(─)* ctx [0-9]+% ─(─)*[[:blank:]]*$/ {
      rule = composer ? $0 : ""
      below = 0
      tasks = 0
      composer = 0
      next
    }
    rule != "" && !below && /^[[:blank:]]*[^[:blank:][:alnum:]]+[[:blank:]]+\[[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\][[:blank:]]/ {
      tasks = 1
      next
    }
    /^[[:blank:]]*────(─)*[[:blank:]]*$/ {
      if (tasks && rule != "" && !below) { tasks = 0; next }
      composer = 0; rule = ""; next
    }
    NF && rule != "" {
      if (below++ && status !~ /^[[:blank:]]*press esc again to browse or rewind[[:blank:]]*$/) rule = ""
      status = $0
    }
    END { if (status ~ /^[[:blank:]]*(\? for shortcuts|esc to cancel|[Pp]ress up to edit queued messages|auto ·)/) print rule }' \
    | sed -nE 's/^[[:blank:]]*────(─)* ctx ([0-9]+)% ─(─)*[[:blank:]]*$/\2/p'
}

parse_pi_omp() {
  awk 'NF { footer = $0 } END { print footer }' \
    | sed -nE 's/^(.*[[:space:]])?([0-9]+)(\.[0-9]+)?%\/[0-9.]+[kKM]([[:space:]].*)?$/\2/p'
}

parse_codex() {
  awk '
    /^[[:blank:]]*›([[:blank:]]|$)/ { composer = 1; previous = footer = ""; next }
    NF && composer { previous = footer; footer = $0 }
    END {
      if (footer ~ /^[[:blank:]]*(← for agents( · \? for shortcuts)?|\? for shortcuts)[[:blank:]]*$/)
        footer = previous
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
      }
      if (remaining == "" && match(footer, /(^|[[:blank:]])[1-9]?[0-9]% context left[[:blank:]]*$/))
        remaining = substr(footer, RSTART, RLENGTH) + 0
      if (remaining != "") print 100 - remaining
    }'
}

context_probe_busy() {  # <task-id> <backend> <target> <harness> <visible-screen>
  local record
  [ "$2" = herdr ] && [ -n "$5" ] || return 1
  if record=$(fm_busy_record_read "$STATE" "$1"); then
    fm_busy_is_busy '' "$3" "$4" "$1" "$STATE" "$5"
  elif [ "$record" = missing ]; then
    { fm_backend_source herdr && [ "$(fm_backend_herdr_agent_state "$3" activity)" = working ]; } \
      || { [ "$(fm_control_harness_family "$4")" = agy ] \
        && { printf '%s\n' "$5" | fm_busy_agy_tail_busy \
          || printf '%s\n' "$5" | fm_busy_agy_tail_background; }; }
  else
    return 1
  fi
}

context_use() {  # <task-id>
  local meta="$STATE/$1.meta" harness family backend target screen value=''
  harness=$(fm_meta_get "$meta" harness)
  family=$(fm_control_harness_family "$harness") || family=
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  if [ -n "$target" ]; then
    case "$family" in
      codex|claude|agy|pi|omp)
        if screen=$(fm_backend_visible_capture "$backend" "$target" "fm-$1" 2>/dev/null) \
          && { [ "$busy_only" -eq 0 ] || context_probe_busy "$1" "$backend" "$target" "$harness" "$screen"; }; then
          case "$family" in
            codex) value=$(printf '%s\n' "$screen" | parse_codex) ;;
            claude) value=$(printf '%s\n' "$screen" | parse_claude) ;;
            agy) value=$(printf '%s\n' "$screen" | parse_agy) ;;
            *) value=$(printf '%s\n' "$screen" | parse_pi_omp) ;;
          esac
        fi
        ;;
    esac
  fi
  if [ -n "$value" ]; then printf '%s%%\n' "$value"; else printf 'unknown\n'; fi
}

busy_only=0
if [ "${1-}" = --busy ]; then
  busy_only=1
  shift
fi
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
