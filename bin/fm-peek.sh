#!/usr/bin/env bash
# Print the tail of a crewmate endpoint (bounded, for cheap diagnosis).
# Usage: fm-peek.sh <target> [lines=40]
#   <target> may be an exact task id, a legacy fm-<id> task label resolved
#   through this home's state/<id>.meta, or an explicit backend target.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

"$SCRIPT_DIR/fm-guard.sh" || true

RAW_TARGET=$1
N=${2:-40}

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

fm_backend_capture "$BACKEND" "$T" "$N" "$EXPECTED_LABEL"
