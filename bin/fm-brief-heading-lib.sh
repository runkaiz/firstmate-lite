# shellcheck shell=bash
# Brief heading reader.
# Usage: . bin/fm-brief-heading-lib.sh
#
# This file is the single owner of how a brief's sections are read: the
# `# Task` subsections bin/fm-brief.sh scaffolds feed the no-mistakes
# `--intent` contract in bin/fm-dod-lib.sh and spawn and promotion validation,
# so every consumer sees the same section bodies.

# shellcheck disable=SC2016 # AWK syntax and Markdown backticks are literal.
FM_BRIEF_FENCE_AWK='
  function scan_fence(line,    scan, spaces, marker, marker_len, rest, is_fence, was_fenced) {
      scan = line
      spaces = 0
      while (spaces < 3 && substr(scan, 1, 1) == " ") {
        scan = substr(scan, 2)
        spaces++
      }
      marker = substr(scan, 1, 1)
      marker_len = 0
      if (marker == "`" || marker == "~") {
        while (substr(scan, marker_len + 1, 1) == marker) marker_len++
      }
      rest = substr(scan, marker_len + 1)
      is_fence = marker_len >= 3 && (fenced || marker != "`" || !index(rest, "`"))
      was_fenced = fenced

      if (is_fence) {
        if (!fenced) {
          fenced = 1
          fence_marker = marker
          fence_len = marker_len
          fence_closer = spaces == 0 ? substr(line, 1, marker_len) : ""
        } else if (marker == fence_marker && marker_len >= fence_len && rest ~ /^[[:space:]]*$/) {
          fenced = 0
          fence_closer = ""
        }
      }

    return was_fenced || is_fence
  }
'

# Parse an exact ATX heading outside fenced blocks. Body mode prints through
# the next unfenced heading at the same or a higher level; present mode reports
# whether the heading exists. Unfenced mode prints only non-fenced lines, so
# verbatim source quotes cannot supply machine-readable delivery fields.
fm_brief_heading_parse() {  # <file|-> <heading> <body|present|unfenced|tagged>
  local file=$1 heading=$2 mode=$3 input=$1
  if [ "$file" = - ]; then
    input=/dev/stdin
  else
    [ -f "$file" ] || { [ "$mode" = body ]; return; }
  fi
  awk -v heading="$heading" -v mode="$mode" "$FM_BRIEF_FENCE_AWK"'
    BEGIN {
      target_level = 0
      while (substr(heading, target_level + 1, 1) == "#") target_level++
    }
    {
      line = $0
      in_fence = scan_fence(line)
      if (mode == "tagged") {
        print (in_fence ? "-" : "+") line
        next
      }
      if (mode == "unfenced") {
        if (!in_fence) print line
        next
      }
      if (!found && !in_fence && line == heading) {
        found = 1
        if (mode == "present") next
        grab = 1
        next
      }
      if (mode == "present" || !grab) next
      if (in_fence) {
        print line
        next
      }

      scan = line
      sub(/^ ? ? ?/, "", scan)
      level = 0
      while (substr(scan, level + 1, 1) == "#") level++
      if (level > 0 && level <= target_level && substr(scan, level + 1, 1) ~ /^[[:space:]]?$/) exit
      print line
    }
    END {
      if (mode == "present" && !found) exit 1
    }
  ' "$input"
}

fm_brief_heading_body() {  # <file> <heading>
  fm_brief_heading_parse "$1" "$2" body
}

fm_brief_heading_present() {  # <file> <heading>
  fm_brief_heading_parse "$1" "$2" present >/dev/null
}

fm_brief_task_heading_body() {  # <file> <heading>
  local task
  task=$(fm_brief_heading_body "$1" "# Task")
  fm_brief_heading_parse - "$2" body <<<"$task"
}

fm_brief_task_heading_present() {  # <file> <heading>
  local task
  task=$(fm_brief_heading_body "$1" "# Task")
  fm_brief_heading_parse - "$2" present >/dev/null <<<"$task"
}

