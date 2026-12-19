#!/usr/bin/env bash
# Usage: fm-review-page.sh open <html-file> [lavish open flags]
#        fm-review-page.sh poll <html-file> [lavish poll flags]
# Open prints only the URL on success and refuses user-ended sessions unless reopened.
# Poll stays attached and preserves prompts, artifact failures and session
# status, including final feedback. Use raw lavish-axi when you need the DOM
# snapshot. Diagnostics go to stderr and Lavish errors keep their exit status.
set -u

usage() {
  sed -n '2,7s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
}

operation=${1:-}
case "$operation" in
  -h|--help) usage; exit 0 ;;
  open|poll) shift ;;
  *) usage >&2; exit 2 ;;
esac
[ "$#" -gt 0 ] || { usage >&2; exit 2; }

if [ "$operation" = poll ]; then
  # Keep real stderr diagnostics, including interrupted polls.
  output=$(lavish-axi poll "$@" 2> >(sed '/^\[lavish-axi\] Long-polling for user feedback /d; /^\[lavish-axi\] Still waiting for user feedback /d' >&2))
  rc=$?
else
  output=$(lavish-axi open "$@")
  rc=$?
fi

if [ "$rc" -ne 0 ]; then
  [ -z "$output" ] || printf '%s\n' "$output" >&2
  exit "$rc"
fi

if [ "$operation" = poll ]; then
  # TOON encodes these top-level strings on a single physical line.
  printf '%s\n' "$output" | sed '/^next_step: /d; /^dom_snapshot: /d'
  exit "$?"
fi

status=$(printf '%s\n' "$output" | sed -n 's/^  status: //p')
if [ "$status" = user-ended ]; then
  printf '%s\n' "$output" >&2
  exit 1
fi
url=$(printf '%s\n' "$output" | sed -n 's/^  url: //p')
# TOON quotes URLs because they contain a colon.
url=${url#\"}
url=${url%\"}
if [ -z "$status" ] || [ -z "$url" ]; then
  printf 'fm-review-page: Lavish returned an unexpected %s receipt\n%s\n' "$operation" "$output" >&2
  exit 1
fi
printf '%s\n' "$output" | sed -n '/^network_warning:/p; /^self_paint_warning:/p' >&2
printf '%s\n' "$url"
