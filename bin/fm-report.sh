#!/usr/bin/env bash
# fm-report.sh - read a worker report summary-first instead of loading all of it.
#
# Usage:
#   fm-report.sh <task-id> [--full | --section <heading> | --lines <N>]
#
# Reads data/<task-id>/report.md of the home FM_HOME names. FM_HOME must be
# explicit so a read cannot silently come from another home; FM_DATA_OVERRIDE
# relocates the data directory as it does for fm-queue.sh. Read-only.
#
# (default)   Prints the opening `## Summary` section: from that heading up to
#             the next level 1-2 heading or the end of the report. A report with
#             no `## Summary` heading prints its first 25 lines instead.
# --section   Prints one section: its heading through the line before the next
#             heading of the same or a higher level. <heading> is the heading
#             text, compared case-insensitively, and may carry its `#` marks
#             (`## Evidence`) to pin the level. A missing or repeated heading is
#             refused, and the refusal lists the report's headings.
# --lines     Prints the first <N> lines; <N> is a positive integer.
# --full      Prints the complete report verbatim.
#
# Headings are ATX headings outside fenced code blocks, so a `## Summary` line
# inside a ``` or ~~~ fence neither starts nor ends a section. Trailing blank
# lines of a printed section are dropped.
#
# Footer: the default and --lines forms append one line when the report has
# more content than was printed:
#   [report: <printed>/<total> lines, <bytes> bytes; use --section <heading> or --full for more]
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
MODE=
SECTION=
LINES_WANTED=

set_mode() {
  [ -z "$MODE" ] || usage_error "--full, --section, and --lines are mutually exclusive"
  MODE=$1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --full)
      set_mode full
      shift
      ;;
    --section)
      [ "$#" -ge 2 ] || usage_error "--section needs a heading"
      set_mode section
      SECTION=$2
      shift 2
      ;;
    --lines)
      [ "$#" -ge 2 ] || usage_error "--lines needs a count"
      set_mode lines
      LINES_WANTED=$2
      shift 2
      ;;
    -*)
      usage_error "unknown option '$1'"
      ;;
    *)
      [ -z "$ID" ] || usage_error "expected one task id"
      ID=$1
      shift
      ;;
  esac
done
[ -n "$MODE" ] || MODE=summary

[ -n "$ID" ] || usage_error "expected a task id"
fm_task_id_path_safe "$ID" || die "invalid task id '$ID'"

if [ "$MODE" = lines ]; then
  case "$LINES_WANTED" in
    '' | *[!0-9]*) usage_error "--lines needs a positive integer, got '$LINES_WANTED'" ;;
  esac
  # Leading zeros would otherwise read as octal.
  LINES_WANTED=$((10#$LINES_WANTED))
  [ "$LINES_WANTED" -ge 1 ] || usage_error "--lines needs a positive integer, got 0"
fi
if [ "$MODE" = section ]; then
  case "$SECTION" in
    *[![:space:]#]*) ;;
    *) usage_error "--section needs a heading" ;;
  esac
fi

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

if [ "$MODE" = full ]; then
  cat -- "$REPORT"
  exit 0
fi

BYTES=$(wc -c < "$REPORT")
BYTES=${BYTES//[!0-9]/}

# The heading travels through the environment because `awk -v` would rewrite
# its backslashes.
FM_REPORT_SECTION=$SECTION awk -v mode="$MODE" -v wanted="$LINES_WANTED" -v bytes="$BYTES" '
  function trim(s) {
    sub(/^[ \t]+/, "", s)
    sub(/[ \t]+$/, "", s)
    return s
  }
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
  function fenced(line,   s, c, n, rest) {
    s = unindent(line)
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
  # Sets h_level and h_text and returns 1 when the line is an ATX heading.
  function heading(line,   s, n) {
    s = unindent(line)
    n = run_length(s, "#")
    if (n < 1 || n > 6) return 0
    s = substr(s, n + 1)
    if (s != "" && s !~ /^[ \t]/) return 0
    s = trim(s)
    if (s ~ /^#+$/) s = ""
    else sub(/[ \t]+#+$/, "", s)
    h_level = n
    h_text = s
    return 1
  }
  function refuse(message,   i) {
    print "error: " message > "/dev/stderr"
    for (i = 1; i <= headings; i++)
      print "  line " head_line[i] ": " lines[head_line[i]] > "/dev/stderr"
    failed = 1
    exit 1
  }
  {
    line = $0
    sub(/\r$/, "", line)
    lines[NR] = $0
    if (line !~ /^[ \t]*$/) last_content = NR
    if (!fenced(line) && heading(line)) {
      headings++
      head_line[headings] = NR
      head_level[headings] = h_level
      head_text[headings] = h_text
    }
  }
  END {
    if (failed) exit 1
    first = 1
    last = NR
    if (mode == "lines") {
      if (wanted + 0 < NR) last = wanted + 0
    } else if (mode == "summary") {
      found = 0
      for (i = 1; i <= headings && !found; i++)
        if (head_level[i] == 2 && head_text[i] == "Summary") found = i
      if (found) {
        first = head_line[found]
        for (i = found + 1; i <= headings; i++)
          if (head_level[i] <= 2) {
            last = head_line[i] - 1
            break
          }
      } else if (NR > 25) {
        last = 25
      }
    } else {
      want = ENVIRON["FM_REPORT_SECTION"]
      want_level = 0
      if (heading(want) && h_text != "") {
        want_level = h_level
        want = h_text
      }
      want = tolower(trim(want))
      found = 0
      matches = 0
      for (i = 1; i <= headings; i++)
        if (tolower(head_text[i]) == want && (!want_level || head_level[i] == want_level)) {
          matches++
          if (!found) found = i
        }
      shown = ENVIRON["FM_REPORT_SECTION"]
      if (!matches) refuse("no section \"" shown "\" in the report; its headings are:")
      if (matches > 1) refuse("section \"" shown "\" matches " matches " headings; add its # marks or use --lines:")
      first = head_line[found]
      for (i = found + 1; i <= headings; i++)
        if (head_level[i] <= head_level[found]) {
          last = head_line[i] - 1
          break
        }
    }
    while (last > first && lines[last] ~ /^[ \t\r]*$/) last--
    for (i = first; i <= last; i++) print lines[i]
    if (mode != "section" && (first > 1 || last < last_content))
      printf "[report: %d/%d lines, %d bytes; use --section <heading> or --full for more]\n", \
        last - first + 1, NR, bytes
  }
' "$REPORT"
