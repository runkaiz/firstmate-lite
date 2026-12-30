#!/usr/bin/env bash
# Print the tail of a crewmate endpoint (bounded, for cheap diagnosis).
# Usage: fm-peek.sh [--raw] <target> [lines]
#   <target> may be an exact task id, a legacy fm-<id> task label resolved
#   through this home's state/<id>.meta, or an explicit backend target.
#   The default output is compact: trailing spaces and padding before a closing
#   box border are trimmed, lines holding only box-drawing or rule characters
#   are dropped, blank runs collapse to one line, and identical lines repeated
#   back to back or across blank lines print once with their repeat count.
#   Both modes capture the last 40 lines unless [lines] sets another bound.
#   --raw prints the capture untouched.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

usage() {
  sed -n '/^# Usage:/,/^[^#]/s/^# //p' "$0"
}

# Reads the capture on stdin; the header owns the compaction contract.
compact_capture() {
  perl -e '
    my $box = qr/\xE2[\x94-\x96][\x80-\xBF]/;
    my ($previous, $repeats, $blank) = (undef, 0, 0);
    sub flush_run {
      return unless defined $previous;
      print $previous, ($repeats > 1 ? "  (x$repeats)" : ""), "\n";
    }
    while (my $line = <STDIN>) {
      $line =~ s/[\r\n]+\z//;
      $line =~ s/[ \t]+\z//;
      $line =~ s/[ \t]{2,}($box)\z/ $1/;
      if ($line =~ /\A(?:[ \t]|$box|[-=_~]{4,})*\z/) {
        $blank = 1 if defined $previous;
        next;
      }
      if (defined $previous && $line eq $previous) { $repeats++; $blank = 0; next; }
      flush_run();
      print "\n" if $blank;
      $blank = 0;
      ($previous, $repeats) = ($line, 1);
    }
    flush_run();
  '
}

RAW=0
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --raw) RAW=1 ;;
    -h|--help) usage; exit 0 ;;
    --*) usage >&2; exit 2 ;;
    *) ARGS+=("$arg") ;;
  esac
done
if [ "${#ARGS[@]}" -lt 1 ] || [ "${#ARGS[@]}" -gt 2 ]; then
  usage >&2
  exit 2
fi
RAW_TARGET=${ARGS[0]}
N=${ARGS[1]:-40}

"$SCRIPT_DIR/fm-guard.sh" || true

TARGET_META=$(fm_backend_meta_for_selector "$RAW_TARGET" "$STATE" 2>/dev/null || true)
T=$(fm_backend_resolve_selector "$RAW_TARGET" "$STATE")
if [ -z "$TARGET_META" ]; then
  TARGET_META=$(fm_backend_meta_for_window "$T" "$STATE" 2>/dev/null || true)
fi
if [ -n "$TARGET_META" ]; then
  if ! fm_meta_is_worker "$TARGET_META"; then
    echo "error: $RAW_TARGET is not a ship or scout task record; its endpoint is not captured" >&2
    exit 1
  fi
  BACKEND=$(fm_backend_of_meta "$TARGET_META")
else
  BACKEND=herdr
fi

EXPECTED_LABEL=$(fm_backend_expected_label_of_selector "$RAW_TARGET" "$STATE")

if [ "$RAW" -eq 1 ]; then
  fm_backend_capture "$BACKEND" "$T" "$N" "$EXPECTED_LABEL"
  exit $?
fi
CAPTURE=$(fm_backend_capture "$BACKEND" "$T" "$N" "$EXPECTED_LABEL") || exit $?
COMPACT=$(printf '%s\n' "$CAPTURE" | compact_capture)
if [ -n "$COMPACT" ]; then
  printf '%s\n' "$COMPACT"
elif [ -n "$CAPTURE" ]; then
  echo '(the capture holds only blank and border lines; --raw prints it)'
fi
