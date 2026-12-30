#!/usr/bin/env bash
# fm-report.sh - read a worker report summary-first instead of loading all of it.
#
# Usage:
#   fm-report.sh <task-id> [--full]
#
# Reads data/<task-id>/report.md of the home FM_HOME names. FM_HOME must be
# explicit so a read cannot silently come from another home; FM_DATA_OVERRIDE
# relocates the data directory as it does for fm-queue.sh. Read-only.
#
# (default)   Prints up to 15 lines from the first `## Summary`, including the
#             heading, stopping before the next level 1-2 heading. A report
#             with no `## Summary` heading prints its first 25 lines instead.
# --full      Prints the complete report verbatim.
#
# Headings are ATX headings outside fenced code blocks, so a `## Summary` line
# inside a ``` or ~~~ fence neither starts nor ends a section. Trailing blank
# lines of a printed section are dropped.
#
# When the default omits content, it appends one line:
#   [report: <printed>/<total> lines, <bytes> bytes; use --full for more]
#
# Refusals: a task id that is empty, starts with `.` or `-`, or holds anything
# outside A-Z a-z 0-9 . _ - (so it cannot name another directory); a missing or
# empty report; and a report file or task directory that is a symlink or not a
# regular file or directory.
#
# Exit status: 0 printed, 1 refused or not found, 2 usage error.
set -eu

usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "$0"
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

usage_error() {
  printf 'error: %s (see --help)\n' "$*" >&2
  exit 2
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

ID=
FULL=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --full)
      [ "$FULL" -eq 0 ] || usage_error "duplicate --full"
      FULL=1
      ;;
    -*)
      usage_error "unknown option '$1'"
      ;;
    *)
      [ -z "$ID" ] || usage_error "expected one task id"
      ID=$1
      ;;
  esac
  shift
done

[ -n "$ID" ] || usage_error "expected a task id"
fm_task_id_path_safe "$ID" || die "invalid task id '$ID'"

[ -n "${FM_HOME:-}" ] || die "FM_HOME is not set; fm-report refuses to choose a firstmate home"
[ -d "$FM_HOME" ] || die "FM_HOME '$FM_HOME' is not a directory"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
TASK_DIR="$DATA/$ID"
REPORT="$TASK_DIR/report.md"

[ ! -L "$TASK_DIR" ] || die "task directory for '$ID' is a symlink; refusing to follow it"
[ ! -L "$REPORT" ] || die "report for '$ID' is a symlink; refusing to follow it"
[ -e "$REPORT" ] || die "no report for '$ID' at $REPORT"
[ -f "$REPORT" ] || die "report for '$ID' is not a regular file"
[ -r "$REPORT" ] || die "report for '$ID' is not readable"
[ -s "$REPORT" ] || die "report for '$ID' is empty"

if [ "$FULL" -eq 1 ]; then
  cat -- "$REPORT"
  exit 0
fi

BYTES=$(wc -c < "$REPORT")
BYTES=${BYTES//[!0-9]/}

awk -v bytes="$BYTES" '
  # Strips the up-to-three spaces Markdown allows before a fence or heading.
  function unindent(s,   n) {
    n = 0
    while (n < 3 && substr(s, 1, 1) == " ") {
      s = substr(s, 2)
      n++
    }
    return s
  }
  function run_length(s, c,   n) {
    n = 0
    while (substr(s, n + 1, 1) == c) n++
    return n
  }
  # Returns 1 when the line opens, closes, or sits inside a fenced block.
  function fenced(s,   c, n, rest) {
    c = substr(s, 1, 1)
    n = (c == "`" || c == "~") ? run_length(s, c) : 0
    rest = substr(s, n + 1)
    if (!in_fence) {
      if (n < 3 || (c == "`" && index(rest, "`"))) return 0
      in_fence = 1
      fence_char = c
      fence_len = n
      return 1
    }
    if (n >= fence_len && c == fence_char && rest ~ /^[ \t]*$/) in_fence = 0
    return 1
  }
  BEGIN {
    first = 1
    limit = 25
  }
  {
    line = $0
    sub(/\r$/, "", line)
    if (line !~ /^[ \t]*$/) last_content = NR
    if (finished) next
    s = unindent(line)
    if (!fenced(s)) {
      if (summary && s ~ /^##?([ \t]|$)/) {
        finished = 1
        next
      }
      if (s ~ /^##[ \t]+Summary([ \t]+#+)?[ \t]*$/) {
        summary = 1
        first = NR
        count = 0
        limit = 15
      }
    }
    if (count < limit) lines[++count] = $0
    if (summary && count == limit) finished = 1
  }
  END {
    while (count > 1 && lines[count] ~ /^[ \t\r]*$/) count--
    for (i = 1; i <= count; i++) print lines[i]
    if (first > 1 || first + count - 1 < last_content)
      printf "[report: %d/%d lines, %d bytes; use --full for more]\n", count, NR, bytes
  }
' "$REPORT"
