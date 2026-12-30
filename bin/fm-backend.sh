#!/usr/bin/env bash
# fm-backend.sh - runtime-backend selection, meta helpers, selector resolution,
# and dispatch for firstmate's session-provider abstraction.
#
# Design: data/fm-backend-design-d7/report.md ("Backend Interface") and
# data/fm-backend-design-d7/herdr-addendum.md ("Events as the core
# abstraction"). Herdr is the default session provider:
# bin/backends/herdr.sh (docs/herdr-backend.md). fm_backend_name owns the
# selection precedence. The tmux, zellij, cmux, and orca backends were removed;
# fm_backend_validate names them so a home still configured for one gets a
# plain switch-to-herdr message instead of an unknown-name error.
#
# Legacy-record contract: every task this code spawns carries an explicit
# `backend=` line. A meta with no `backend=` line predates Herdr-only
# Firstmate and was written for a tmux task, so fm_backend_of_meta reports it as
# `tmux` and every consumer refuses it loudly through the removed-backend
# message instead of guessing a Herdr endpoint from it.
#
# Event-source framing (herdr-addendum "Events as the core abstraction"): a
# backend's supervision surface is conceptually an EVENT SOURCE - it produces
# task events (status-changed, went-stale, exited) that map onto firstmate's
# existing signal/stale/check/heartbeat wake vocabulary. fm-watch.sh's poll loop
# over the pull primitives below (capture, list-live, busy-state) remains the
# fail-closed backstop beside Herdr's native push. The pull primitives also stay
# available on their own for on-demand reads (fm-peek.sh, fm-crew-state.sh).

FM_BACKEND_SCRIPT=${BASH_SOURCE[0]:-$0}
FM_BACKEND_LIB_DIR="$(cd "$(dirname "$FM_BACKEND_SCRIPT")" && pwd)"
unset FM_BACKEND_SCRIPT
FM_BACKEND_DEFAULT_ROOT="$(cd "$FM_BACKEND_LIB_DIR/.." && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-${FM_ROOT:-$FM_BACKEND_DEFAULT_ROOT}}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
FM_BACKEND_CONFIG_DIR="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# Verified backend adapters. Extend only after a backend gets its own
# bin/backends/<name>.sh and empirical verification, mirroring AGENTS.md
# section 4's harness-verification discipline. herdr has its own required CI
# lane, with current coverage in docs/herdr-backend.md and
# docs/verification/runtime-backends.md.
FM_BACKEND_KNOWN="herdr herdr-core"
FM_BACKEND_SPAWN="herdr herdr-core"
# Backends Firstmate-lite once shipped and removed. fm_backend_validate and the
# endpoint validator read this list, to turn a stale selection or a legacy task
# record into a plain switch message.
FM_BACKEND_REMOVED="tmux zellij cmux orca"

# fm_backend_list_contains: whitespace-delimited membership without relying on
# shell word splitting. fm-backend.sh is normally sourced by bash scripts, but
# zsh diagnostics can source it too, so backend-name matching must stay portable.
fm_backend_list_contains() {  # <list> <name>
  local list=$1 name=$2
  case "$name" in
    *[[:space:]]*) return 1 ;;
  esac
  case " $list " in
    *" $name "*) return 0 ;;
  esac
  return 1
}

fm_backend_is_known() {  # <name>
  fm_backend_list_contains "$FM_BACKEND_KNOWN" "$1"
}

# fm_backend_detect: detect whether firstmate itself is CURRENTLY executing
# inside a Herdr pane, from its verified environment marker (mirrors
# bin/fm-harness.sh's env-marker detection layer for harnesses). Prints
# `herdr` and returns 0, or returns 1 when nothing is detected. herdr injects
# HERDR_ENV=1 (plus HERDR_SOCKET_PATH/HERDR_PANE_ID) into every process it
# manages a pane for.
fm_backend_detect() {
  if [ "${HERDR_ENV:-}" = "1" ]; then
    printf 'herdr'
    return 0
  fi
  return 1
}

# fm_backend_name: resolve the ACTIVE backend for a NEW spawn, absent an
# explicit per-task override. Precedence: FM_BACKEND env, then config/backend
# (a single word on its first non-empty line, mirroring config/crew-harness),
# then herdr. A per-task `--backend` flag is parsed by the caller (fm-spawn.sh)
# and takes precedence over this resolution entirely; it is not read here. An
# explicit value is returned verbatim so fm_backend_validate can refuse a removed
# or unknown name loudly instead of silently resolving it to herdr.
fm_backend_name() {
  local line v
  if [ -n "${FM_BACKEND:-}" ]; then
    printf '%s' "$FM_BACKEND"
    return 0
  fi
  if [ -f "$FM_BACKEND_CONFIG_DIR/backend" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      v=$(printf '%s' "$line" | tr -d '[:space:]')
      if [ -n "$v" ]; then
        printf '%s' "$v"
        return 0
      fi
    done < "$FM_BACKEND_CONFIG_DIR/backend"
  fi
  printf 'herdr'
}

# fm_backend_validate: refuse an unknown backend LOUDLY. Silent on success.
fm_backend_validate() {  # <name>
  local name=$1
  if fm_backend_list_contains "$FM_BACKEND_REMOVED" "$name"; then
    echo "error: the '$name' runtime backend was removed from Firstmate; switch to herdr in config/backend or FM_BACKEND (or remove the setting)" >&2
    return 1
  fi
  if ! fm_backend_is_known "$name"; then
    echo "error: unknown backend '$name' (known: $FM_BACKEND_KNOWN)" >&2
    return 1
  fi
  return 0
}

fm_backend_validate_spawn() {  # <name>
  local name=$1
  fm_backend_validate "$name" || return 1
  fm_backend_list_contains "$FM_BACKEND_SPAWN" "$name" && return 0
  echo "error: backend '$name' does not support task spawning yet (spawn-supported: $FM_BACKEND_SPAWN)" >&2
  return 1
}

# fm_backend_required_tools: the backend-SPECIFIC CLI tools a firstmate home on
# <backend> genuinely requires, beyond firstmate's universal toolchain (owned by
# docs/configuration.md "Toolchain" and bootstrap's COMMON list). This is the
# single owner of the per-backend dependency delta, so bootstrap follows the
# RESOLVED backend instead of demanding an inactive backend's tools. Each set is
# the session-provider CLI itself and jq for herdr's JSON-parsing adapter.
# Prints a single space-separated line and returns 0 for a known backend; returns
# 1 and prints nothing for an unknown backend.
fm_backend_required_tools() {  # <backend>
  case "$1" in
    herdr-core) printf '%s' 'herdr-core jq python3' ;;
    herdr)  printf '%s' 'herdr jq' ;;
    *) return 1 ;;
  esac
}

fm_backend_required_tool_available() {  # <backend> <tool>
  local backend=$1 tool=$2 required
  required=$(fm_backend_required_tools "$backend") || return 1
  fm_backend_list_contains "$required" "$tool" || return 1
  command -v "$tool" >/dev/null 2>&1
}

# The ONE derivation of a window's per-window marker key: `:`, `/` and `.` become
# `_` so a window name is usable as a filename suffix. Every per-window file the
# watcher keeps is named by it, and live homes hold those markers on disk under
# the current format, so the format lives here alone: a second copy is how a
# future change to it silently orphans a window's markers instead of clearing
# them. bin/fm-herdr-session-cleanup.sh sweeps the markers of dead endpoints.
window_key() {  # <window>
  local key=${1//:/_}
  key=${key//\//_}
  printf '%s' "${key//./_}"
}

# fm_meta_get: the LAST value of `key=` in <meta-file>, or empty (never
# errors) if the file or key is absent. Mirrors the ad hoc `grep '^key=' |
# tail -1 | cut -d= -f2-` snippet every fm-*.sh script used to repeat inline.
fm_meta_get() {  # <meta-file> <key>
  local value
  _fm_meta_get_to value "$1" "$2"
  printf '%s' "$value"
}

_fm_meta_get_to() {  # <output-variable> <meta-file> <key>
  local fm_meta_line fm_meta_value=''
  if [ -f "$2" ]; then
    while IFS= read -r fm_meta_line || [ -n "$fm_meta_line" ]; do
      case "$fm_meta_line" in
        "$3="*) fm_meta_value=${fm_meta_line#*=} ;;
      esac
    done < "$2" 2>/dev/null || true
  fi
  printf -v "$1" '%s' "$fm_meta_value"
}

fm_meta_is_worker() {  # <meta-file>
  local kind
  _fm_meta_get_to kind "$1" kind
  case "$kind" in
    ''|ship|scout) return 0 ;;
    *) return 1 ;;
  esac
}

fm_meta_room_eligible() {
  [ -f "$1" ] && fm_meta_is_worker "$1" && awk -v room="${2:-}" '
    /^worker_stopped=/ { stopped = 1 }
    $0 == "room=" room { member = 1 }
    END { exit (stopped || (room != "" && !member)) }
  ' "$1"
}

# fm_backend_of_meta: the backend recorded in <meta-file>. An absent field names
# a legacy tmux task (the legacy-record contract in this file's header), which
# every consumer then refuses as a removed backend.
fm_backend_of_meta() {  # <meta-file>
  local v
  v=$(fm_meta_get "$1" backend)
  printf '%s' "${v:-tmux}"
}

fm_backend_target_of_meta() {  # <meta-file>
  local meta=$1 window
  window=$(fm_meta_get "$meta" window)
  [ -n "$window" ] && printf '%s' "$window"
}

# fm_backend_validate_task_endpoint: validate a task cleanup record entirely
# from its durable metadata before any runtime command or cleanup mutation.
# The validation binds the exact task id, selected backend, target, project,
# and worktree. Herdr records carry endpoint_task_id because their opaque
# runtime ids do not encode the task label. A legacy tmux record (explicit
# `backend=tmux` or no backend line) is refused as a removed backend.
# On success, sets FM_BACKEND_VALIDATED_BACKEND and
# FM_BACKEND_VALIDATED_TARGET. On failure, prints one refusal and returns 1.
fm_backend_meta_exact_value() {  # <meta-file> <key>
  local meta=$1 key=$2 count value
  count=$(grep -c "^$key=" "$meta" 2>/dev/null || true)
  [ "$count" -eq 1 ] || return 1
  value=$(grep "^$key=" "$meta" | cut -d= -f2-)
  [ -n "$value" ] || return 1
  printf '%s' "$value"
}

fm_backend_endpoint_atom_valid() {  # <value>
  case "$1" in
    ''|*[!A-Za-z0-9._@%+-]*) return 1 ;;
  esac
}

fm_backend_validate_task_endpoint() {  # <meta-file> <task-id>
  local meta=$1 id=$2 backend_count backend window worktree project binding_count binding
  local pane recorded_session workspace tab
  FM_BACKEND_VALIDATED_BACKEND=
  FM_BACKEND_VALIDATED_TARGET=
  [ -f "$meta" ] && [ ! -L "$meta" ] || {
    echo "REFUSED: task $id has no regular endpoint metadata at $meta; preserving task state." >&2
    return 1
  }
  case "$id" in ''|*[!A-Za-z0-9._-]*)
    echo "REFUSED: task endpoint identity has an invalid task id; preserving task state." >&2
    return 1
  esac
  window=$(fm_backend_meta_exact_value "$meta" window) || {
    echo "REFUSED: task $id has a missing, empty, or ambiguous window endpoint; preserving task state." >&2
    return 1
  }
  worktree=$(fm_backend_meta_exact_value "$meta" worktree) || {
    echo "REFUSED: task $id has a missing, empty, or ambiguous worktree identity; preserving task state." >&2
    return 1
  }
  project=$(fm_backend_meta_exact_value "$meta" project) || {
    echo "REFUSED: task $id has a missing, empty, or ambiguous project identity; preserving task state." >&2
    return 1
  }
  case "$worktree$project$window" in *$'\n'*|*$'\r'*|*$'\t'*)
    echo "REFUSED: task $id has malformed endpoint metadata; preserving task state." >&2
    return 1
  esac
  backend_count=$(grep -c '^backend=' "$meta" 2>/dev/null || true)
  case "$backend_count" in
    0) backend=tmux ;;
    1) backend=$(fm_backend_meta_exact_value "$meta" backend) || backend= ;;
    *) backend= ;;
  esac
  if [ -n "$backend" ] && fm_backend_list_contains "$FM_BACKEND_REMOVED" "$backend"; then
    echo "REFUSED: task $id ran on the removed '$backend' backend; close its endpoint by hand, then clean the task up after switching to herdr; preserving task state." >&2
    return 1
  fi
  if [ -z "$backend" ] || ! fm_backend_is_known "$backend"; then
    echo "REFUSED: task $id has a missing, ambiguous, or unknown backend identity; preserving task state." >&2
    return 1
  fi
  binding_count=$(grep -c '^endpoint_task_id=' "$meta" 2>/dev/null || true)
  case "$binding_count" in
    0) binding= ;;
    1)
      binding=$(fm_backend_meta_exact_value "$meta" endpoint_task_id) || {
        echo "REFUSED: task $id has an empty endpoint task binding; preserving task state." >&2
        return 1
      }
      ;;
    *)
      echo "REFUSED: task $id has an ambiguous endpoint task binding; preserving task state." >&2
      return 1
      ;;
  esac
  if [ -n "$binding" ] && [ "$binding" != "$id" ]; then
    echo "REFUSED: endpoint metadata belongs to task $binding, not $id; preserving task state." >&2
    return 1
  fi

  case "$backend" in
    herdr-core)
      if [ "$binding" != "$id" ] || ! fm_backend_source herdr-core ||
        ! fm_hc validate "$window" "fm-$id"; then
          echo "REFUSED: invalid or unbound Core endpoint for $id" >&2
          return 1
      fi
      ;;
    herdr)
      [ "$binding" = "$id" ] || {
        echo "REFUSED: legacy Herdr endpoint metadata for task $id lacks an exact task binding; preserving task state." >&2
        return 1
      }
      recorded_session=$(fm_backend_meta_exact_value "$meta" herdr_session) || recorded_session=
      workspace=$(fm_backend_meta_exact_value "$meta" herdr_workspace_id) || workspace=
      tab=$(fm_backend_meta_exact_value "$meta" herdr_tab_id) || tab=
      pane=$(fm_backend_meta_exact_value "$meta" herdr_pane_id) || pane=
      if [ -z "$recorded_session" ] || [ -z "$workspace" ] || [ -z "$tab" ] || [ -z "$pane" ] \
        || [ "$window" != "$recorded_session:$pane" ] \
        || ! fm_backend_endpoint_atom_valid "$recorded_session" \
        || ! fm_backend_endpoint_atom_valid "$workspace" \
        || ! fm_backend_endpoint_atom_valid "${tab//:/_}" \
        || ! fm_backend_endpoint_atom_valid "${pane//:/_}"; then
        echo "REFUSED: Herdr endpoint metadata for task $id is malformed or inconsistent; preserving task state." >&2
        return 1
      fi
      ;;
  esac
  # shellcheck disable=SC2034 # Output globals are consumed by sourcing callers.
  FM_BACKEND_VALIDATED_BACKEND=$backend
  # shellcheck disable=SC2034 # Output globals are consumed by sourcing callers.
  FM_BACKEND_VALIDATED_TARGET=$window
  return 0
}

fm_backend_meta_for_window() {  # <target> <state-dir>
  local target=$1 state=$2 meta window
  for meta in "$state"/*.meta; do
    [ -e "$meta" ] || continue
    window=$(fm_meta_get "$meta" window)
    [ -n "$window" ] && [ "$window" = "$target" ] || continue
    printf '%s' "$meta"
    return 0
  done
  return 1
}

fm_backend_task_id_for_selector() {  # <raw-target> <state-dir>
  local raw=$1 state=$2 id
  case "$raw" in
    *:*) return 1 ;;
  esac
  if [ -f "$state/$raw.meta" ]; then
    printf '%s' "$raw"
    return 0
  fi
  case "$raw" in
    fm-*)
      id=${raw#fm-}
      [ -f "$state/$id.meta" ] || return 1
      printf '%s' "$id"
      return 0
      ;;
  esac
  return 1
}

fm_backend_meta_for_selector() {  # <raw-target> <state-dir>
  local raw=$1 state=$2 id
  id=$(fm_backend_task_id_for_selector "$raw" "$state") || return 1
  printf '%s/%s.meta' "$state" "$id"
}

fm_backend_of_selector() {  # <raw-target> <resolved-target> <state-dir>
  local raw=$1 resolved=$2 state=$3 meta
  meta=$(fm_backend_meta_for_selector "$raw" "$state" 2>/dev/null || true)
  [ -n "$meta" ] && { fm_backend_of_meta "$meta"; return 0; }
  if [ -n "$resolved" ]; then
    meta=$(fm_backend_meta_for_window "$resolved" "$state" 2>/dev/null || true)
    [ -n "$meta" ] && { fm_backend_of_meta "$meta"; return 0; }
  fi
  printf 'herdr'
}

fm_backend_expected_label_of_selector() {  # <raw-target> <state-dir>
  local raw=$1 state=$2 id
  id=$(fm_backend_task_id_for_selector "$raw" "$state" 2>/dev/null || true)
  [ -n "$id" ] && printf 'fm-%s' "$id"
  return 0
}

# fm_backend_source: source the named backend's adapter file, once per shell.
# The adapter is an independently linted canonical root. The /dev/null source
# boundary keeps runtime dispatch from importing the adapter AST into every
# dispatcher consumer while preserving the runtime source operation.
# Bash 3.2 can enter an EXIT trap with status 0 after `set -e` aborts on a
# missing or unreadable dot-sourced file, and a newer Bash can print that
# diagnostic and keep going. Both report a successful teardown. Prove the
# adapter and the siblings it sources are readable regular files before `.`.
fm_backend_source_readable() {  # <path>
  [ -f "$1" ] && [ -r "$1" ]
}

fm_backend_source() {  # <name>
  local name=$1 adapter rel sibling
  fm_backend_validate "$name" || return 1
  adapter="$FM_BACKEND_LIB_DIR/backends/$name.sh"
  # The sibling list rides in the positional parameters: zsh does not
  # word-split an unquoted expansion, so a space-separated string is one path.
  case "$name" in
    herdr-core|herdr)
      set -- fm-composer-lib.sh fm-transition-lib.sh fm-agent-process-lib.sh fm-session-lock-lib.sh
      ;;
    *)
      return 1
      ;;
  esac
  fm_backend_source_readable "$adapter" || return 1
  for rel in "$@"; do
    sibling="$FM_BACKEND_LIB_DIR/$rel"
    fm_backend_source_readable "$sibling" || return 1
  done
  case "$name" in
    herdr-core)
      fm_backend_source_readable "$FM_BACKEND_LIB_DIR/backends/herdr_core.py" || return 1
      if [ -z "${_FM_BACKEND_HC_SOURCED:-}" ]; then
        # shellcheck source=/dev/null
        . "$adapter" || return 1
        _FM_BACKEND_HC_SOURCED=1
      fi
      ;;
    herdr)
      if [ -z "${_FM_BACKEND_HERDR_SOURCED:-}" ]; then
        # shellcheck source=/dev/null
        . "$adapter" || return 1
        _FM_BACKEND_HERDR_SOURCED=1
      fi
      ;;
  esac
}

# fm_backend_resolve_selector: resolve a raw fm-send.sh/fm-peek.sh style
# selector to a live session-provider target. Four forms, in order:
#   target with ":"   used as-is (the escape hatch for a window/pane outside
#                      this firstmate home) - backend-independent, a literal string.
#   exact task id      routed through <state-dir>/<id>.meta's `window=` -
#                      backend-independent, a stored value, NOT re-verified
#                      against a live backend inventory.
#   "fm-<id>"          legacy task window label fallback routed through
#                      <state-dir>/<id>.meta when no exact
#                      <state-dir>/fm-<id>.meta exists.
#   anything else      first matched against recorded `window=` metadata,
#                      then treated as an ad hoc bare tab label and resolved by searching the running Herdr sessions.
fm_backend_resolve_selector() {  # <raw-target> <state-dir>
  local raw=$1 state=$2 meta window
  case "$raw" in
    hc:*:t*)
      fm_backend_source herdr-core && fm_hc validate "$raw" || return 1
      printf '%s' "$raw"
      return 0 ;;
    *:*)
      printf '%s' "$raw"
      return 0
      ;;
  esac
  meta=$(fm_backend_meta_for_selector "$raw" "$state" 2>/dev/null || true)
  if [ -n "$meta" ]; then
    window=$(fm_backend_target_of_meta "$meta")
    [ -n "$window" ] || { echo "error: no backend target recorded in $meta" >&2; return 1; }
    if [ "$(fm_backend_of_meta "$meta")" = herdr-core ]; then
      fm_backend_source herdr-core && fm_hc validate "$window" "$(fm_backend_expected_label_of_selector "$raw" "$state")" || return 1
    fi
    printf '%s' "$window"
    return 0
  fi
  case "$raw" in
    fm-*)
      echo "error: no metadata for $raw in $state; pass session:window to target a window outside this firstmate home" >&2
      return 1
      ;;
    *)
      meta=$(fm_backend_meta_for_window "$raw" "$state" 2>/dev/null || true)
      if [ -n "$meta" ]; then
        window=$(fm_backend_target_of_meta "$meta")
        [ -n "$window" ] || { echo "error: no backend target recorded in $meta" >&2; return 1; }
        printf '%s' "$window"
        return 0
      fi
      fm_backend_source herdr || return 1
      fm_backend_herdr_resolve_bare_selector "$raw"
      ;;
  esac
}

# --- generic per-op dispatch -------------------------------------------------
#
# Thin case-dispatch wrappers so a caller names an operation and a backend
# rather than hand-writing `case "$backend" in herdr) fm_backend_herdr_x ;; esac`
# at every call site. Each verified backend adds its own arm here, without
# changing call sites.

# fm_backend_capture: bounded plain-text session capture.
fm_backend_capture() {  # <backend> <target> <lines> [expected-label]
  local backend=$1
  shift
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core) fm_hc_capture "$@" ;;
    herdr) fm_backend_herdr_capture "$@" ;;
    *) echo "error: no capture implementation for backend '$backend'" >&2; return 1 ;;
  esac
}

# FM_BACKEND_VISIBLE_CAPTURE: backends with a verified viewport-only read, each
# implementing fm_backend_<name>_visible_capture. This one list answers both the
# capability question and the dispatch, so they cannot disagree.
FM_BACKEND_VISIBLE_CAPTURE="herdr herdr-core"

# fm_backend_visible_capture_supported: whether <backend> can read the visible
# viewport WITHOUT scrollback. Callers that must not mistake a scrolled-away
# frame for the live screen ask this first and fail closed on a no.
fm_backend_visible_capture_supported() {  # <backend>
  fm_backend_list_contains "$FM_BACKEND_VISIBLE_CAPTURE" "$1"
}

# fm_backend_visible_capture: the visible viewport, never scrollback. A backend
# outside FM_BACKEND_VISIBLE_CAPTURE declines here rather than answering with a
# history-backed capture the caller would read as the live screen.
fm_backend_visible_capture() {  # <backend> <target> [expected-label]
  local backend=$1
  shift
  fm_backend_visible_capture_supported "$backend" || {
    echo "error: backend '$backend' has no verified viewport-bounded capture primitive" >&2
    return 1
  }
  fm_backend_source "$backend" || return 1
  "fm_backend_${backend//-/_}_visible_capture" "$@"
}

# fm_backend_send_key: one backend-supported named special key.
# A failing before-key command vetoes the key and returns 4.
fm_backend_send_key() {  # <backend> <target> <key> [expected-label] [before-key-command...]
  local backend=$1
  shift
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core) fm_hc_key "$@" ;;
    herdr) fm_backend_herdr_send_key "$1" "$2" "${@:4}" ;;
    *) echo "error: no send-key implementation for backend '$backend'" >&2; return 1 ;;
  esac
}

# fm_backend_send_text_submit: type text once, then submit and verify,
# retrying only the submission (never retyping). Echoes the backend's
# proof-carrying verdict; callers require exact empty for confirmed delivery.
# A pane that already shows the recognised dialog is refused before any
# adapter types, so that submit neither types the text nor sends Enter.
# A failing before-type command vetoes the initial text send and returns 4.
# The command applies only to typing. Enter retries use the backend's submit checks.
fm_backend_send_text_submit() {  # <backend> <target> <text> <retries> <enter-sleep> <settle> [expected-label] [before-type-command...]
  local backend=$1 rc=0 target label dialog
  shift
  target=$1
  label=${6:-}
  fm_backend_source "$backend" || return 1
  # Every Enter loop below reads the dialog sink, so it must exist before
  # any adapter types: a sink that fails here leaves the composer untouched.
  fm_composer_dialog_sink_prepare || {
    echo "error: the dialog check for a $backend submit could not be recorded" >&2
    return 1
  }
  # One composer read after the sink exists and before the adapter types.
  # The classify writes the sink; a named dialog means the next Enter would
  # answer it.
  if [ -n "$label" ]; then
    fm_backend_composer_state "$backend" "$target" "$label" >/dev/null || true
  else
    fm_backend_composer_state "$backend" "$target" >/dev/null || true
  fi
  if dialog=$(fm_composer_blocking_dialog_noted); then
    fm_composer_dialog_sink_release
    echo "error: blocked on a prompt: $dialog" >&2
    return 1
  fi
  case "$backend" in
    herdr-core) fm_hc_submit "$@" || rc=$? ;;
    herdr) fm_backend_herdr_send_text_submit "$@" || rc=$? ;;
    *) echo "error: no send-text implementation for backend '$backend'" >&2; rc=1 ;;
  esac
  fm_composer_dialog_sink_release
  return "$rc"
}

# fm_backend_kill: remove the task's session endpoint. An already-gone target
# is NOT an error and returns 0 silently, so ordinary cleanup of an
# already-exited session stays quiet. A nonzero return means the close could
# not do its job and the endpoint may still be live: the caller owns that
# refusal and must not delete the durable records that are the only thing
# naming the endpoint (bin/fm-teardown.sh's retain-and-stop path).
# The herdr arm never guesses, but it still reports 0 for a close command that
# failed after being accepted.
# docs/verification/runtime-backends.md "Endpoint close" is the per-backend
# record.
fm_backend_kill() {  # <backend> <target>
  local backend=$1
  shift
  [ -n "${1:-}" ] || { echo "error: refusing empty backend kill target" >&2; return 1; }
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr) fm_backend_herdr_kill "$@" ;;
    *) echo "error: no kill implementation for backend '$backend'" >&2; return 1 ;;
  esac
}

fm_backend_activity() {  # <backend> <target>
  fm_backend_source "$1" || return 1
  case "$1" in
    herdr) fm_backend_herdr_agent_state "$2" activity ;;
    herdr-core) fm_hc activity "$2" "" || printf unreadable ;;
  esac
}

# fm_backend_busy_state: busy/idle/unknown for delivery guards.
# A backend without a native busy primitive reports unknown.
fm_backend_busy_state() {  # <backend> <target>
  local backend=$1
  shift
  fm_backend_source "$backend" || { printf 'unknown'; return 0; }
  case "$backend" in
    herdr-core) if [ "$(fm_hc activity "$1" "")" = working ]; then printf busy; else printf unknown; fi ;;
    herdr) fm_backend_herdr_busy_state "$@" ;;
    *) printf 'unknown' ;;
  esac
}

fm_backend_background_evidence() {
  local backend=$1 pid=$2 target=$3 harness=$4 started=$5 ended=$6 prior=$7 now count tail margin=2
  if [ "$prior" -ge 0 ] \
    && tail=$(fm_backend_visible_capture "$backend" "$target" 2>/dev/null) \
    && count=$(printf '%s\n' "$tail" | fm_harness_background_footer_count "$harness") \
    && [ "$count" -gt "$prior" ]; then
    printf 'footer'
    return 0
  fi
  now=$(date +%s)
  if count=$(fm_agent_process_detached_jobs "$pid" "$((now - ended / 1000000 + margin))" "$((now - (started + 999999) / 1000000 - 1))") \
    && [ "$count" -gt 0 ]; then
    printf 'process-group'
    return 0
  fi
  return 1
}

# fm_backend_background_wait: print process-group or footer for evidence of
# work left by the caller's verified idle turn. A detached child must have
# started inside that turn, at least two seconds before its end. A verified
# Claude footer proves new work when its count exceeds the count at turn entry.
fm_backend_background_wait() {  # <backend> <target> <harness> <started-us> <ended-us> <prior-jobs>
  local backend=$1
  shift
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core)
      local pid
      pid=$(fm_hc pid "$1" "") || return 1
      fm_backend_background_evidence "$backend" "$pid" "$@" ;;
    herdr) fm_backend_herdr_background_wait "$@" ;;
    *) return 1 ;;
  esac
}

# fm_backend_composer_state: classify the composer/input area of <target> as
# empty|pending|pending-unproven|unknown for callers that need a pre-submit
# input guard, a submit acknowledgement, or a launch-readiness check. It is
# exposed so callers outside the send path can ask
# the same question without duplicating per-backend composer reading. Every
# adapter's named classifier is a THIN wrapper - capture plus a capability
# descriptor fed to
# the one shared shape owner (bin/fm-composer-lib.sh,
# fm_composer_classify_screen) - so no backend can hold a private shape
# assumption.
fm_backend_composer_state() {  # <backend> <target> [expected-label] -> empty|pending|pending-unproven|unknown
  local backend=$1
  shift
  fm_backend_source "$backend" || { printf 'unknown'; return 0; }
  case "$backend" in
    herdr-core) fm_hc_composer "$@" ;;
    herdr) fm_backend_herdr_composer_state "$@" ;;
    *) printf 'unknown' ;;
  esac
}

# fm_backend_target_exists: cheap, READ-ONLY existence check - does the
# recorded TARGET endpoint still exist on BACKEND? Never starts a server or
# session: for herdr this deliberately queries the pane directly instead of
# going through fm_backend_herdr_target_ready (which auto-starts the herdr
# server as a side effect via fm_backend_herdr_server_ensure - fine for an
# operation that is about to use the pane, wrong for a passive liveness
# probe). An unqueryable herdr pane (server down, pane closed) simply fails, which IS "does not exist" for this purpose.
# Mirrors fm-crew-state.sh's pane_readable check; exists here as one shared
# primitive so callers that only need a fast alive/dead read (recovery
# digests, the session-start fleet digest) do not re-derive it inline.
fm_backend_target_exists() {  # <backend> <target>
  local backend=$1 target=$2 session pane
  case "$backend" in
    herdr-core) fm_backend_source herdr-core && fm_hc exists "$target" "${3:-}" ;;
    herdr)
      fm_backend_source herdr || return 1
      session=${target%%:*}
      pane=${target#*:}
      [ -n "$session" ] && [ -n "$pane" ] && [ "$pane" != "$target" ] || return 1
      # fm_backend_herdr_cli (not a raw HERDR_SESSION-only call): verified
      # empirically (docs/herdr-backend.md "Session targeting") that the bare
      # env var alone is NOT reliably honored once another herdr server is
      # already bound on the machine - it silently queries whatever server IS
      # running instead. fm_backend_herdr_cli appends the required --session
      # flag on top, so this check is correctly scoped even when the caller's
      # own ambient session (e.g. the primary firstmate's default session) is
      # a DIFFERENT one than the target's.
      fm_backend_herdr_cli "$session" pane get "$pane" >/dev/null 2>&1
      ;;
    *)
      return 1
      ;;
  esac
}

# fm_backend_agent_state: the single recovery-grade agent/endpoint state
# contract. It is deliberately richer than fm_backend_target_exists's cheap
# pane-presence read and prints exactly one of:
#   alive      - a verified harness agent is running.
#   dead       - the endpoint exists but confidently has no agent.
#   missing    - the recorded endpoint is authoritatively absent.
#   ambiguous  - the endpoint exists but its process cannot be attributed.
#   unreadable - a target or inventory read failed or contradicted itself.
#   unverified - this backend has no recovery classifier.
# Only `dead` and `missing` license recovery. Every `alive` is proven at
# process level through the shared classifier in bin/fm-agent-process-lib.sh,
# never from a registration or a rendered title alone. The Herdr adapter reuses
# its strict husk classifier -
# which verifies a registered agent against `pane process-info` and the real
# process table, so a registration Herdr kept over a shell-only pane reads
# `dead` here (issue #4115) - then maps a positively stopped session server to
# `missing` only in this recovery-grade view.
fm_backend_agent_state() {  # <backend> <target>
  local backend=$1 target=$2
  fm_backend_source "$backend" || { printf 'unverified'; return 0; }
  case "$backend" in
    herdr-core) fm_hc state "$target" "" || printf unreadable ;;
    herdr) fm_backend_herdr_agent_state "$target" ;;
    *) printf 'unverified' ;;
  esac
}

# Backward-compatible three-state view for existing callers. An
# authoritatively missing endpoint is confidently not a live agent, while every
# ambiguous, unreadable, or unverified result stays unknown.
fm_backend_agent_alive() {  # <backend> <target>
  case "$(fm_backend_agent_state "$1" "$2")" in
    alive) printf 'alive' ;;
    dead|missing) printf 'dead' ;;
    *) printf 'unknown' ;;
  esac
}

# --- native event push (backend-extensible) ---------------------------------
#
# The watcher's event-wait splice (bin/fm-watch.sh) is backend-agnostic: it asks
# fm_backend_has_push whether a window's backend can push semantic state changes,
# and for those backends replaces its blind `sleep POLL` with a bounded wait on
# fm_backend_wait_transition. Every push-capable backend reuses the shared
# normalized-transition shape and policy table (bin/fm-transition-lib.sh); today
# the legacy Herdr implementation is in docs/herdr-backend.md ("Native
# pane.agent_status_changed push escalation"). A backend with no native push
# reports has-push false and returns 2 from the dispatchers below, so the
# watcher falls back to its poll loop - the permanent fail-closed backstop.

# fm_backend_has_push: 0 if <backend> exposes a native transition push stream.
fm_backend_has_push() {  # <backend>
  case "$1" in
    herdr|herdr-core) return 0 ;;
    *) return 1 ;;
  esac
}

# fm_backend_events_capable: 0 if <backend>'s push path is usable for <session>
# right now (version/schema/reader gate). Non-push backends are never capable.
# The watcher memoizes this per session so the potentially heavy capability
# probe is not repeated every poll.
fm_backend_events_capable() {  # <backend> <session>
  local backend=$1
  shift
  fm_backend_has_push "$backend" || return 1
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core) command -v python3 >/dev/null ;;
    herdr) fm_backend_herdr_events_capable "$@" ;;
    *) return 1 ;;
  esac
}

# fm_backend_wait_transition: bounded wait for a fresh actionable (blocked)
# transition on one of <pane_window...> in <session>, up to <timeout_secs>.
# Prints the normalized transition record and returns 0 on a fresh actionable
# edge; returns 1 on a clean timeout (the caller has effectively already slept);
# returns 2 when the event path is unusable (the caller sleeps the budget
# itself). Non-push backends always return 2.
fm_backend_wait_transition() {  # <backend> <session> <timeout_secs> <state_dir> <pane_window...>
  local backend=$1
  shift
  fm_backend_has_push "$backend" || return 2
  fm_backend_source "$backend" || return 2
  case "$backend" in
    herdr-core)
      local changed rc=0
      changed=$(fm_hc events "$2" "${@:4}") || return 2
      # Events shorten the poll. A fresh, bound level authorizes a wake.
      [ -n "$changed" ] || return 1
      fm_hc_transition "$3" "$changed" || rc=$?
      [ "$rc" -ne 3 ] || return 1
      return "$rc" ;;
    herdr) fm_backend_herdr_wait_transition "$@" ;;
    *) return 2 ;;
  esac
}

fm_backend_commit_transition() {  # <backend> <state_dir> <session> <record>
  local backend=$1
  shift
  fm_backend_has_push "$backend" || return 1
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core)
      local marker
      marker="$1/.hc-blocked-$(window_key "$2:$(fm_transition_pane_id "$3")")"
      fm_transition_workspace_id "$3" > "$marker" ;;
    herdr) fm_backend_herdr_commit_transition "$@" ;;
    *) return 1 ;;
  esac
}

fm_backend_clear_transition() {  # <backend> <state_dir> <window> [Core meta]
  local backend=$1
  shift
  fm_backend_has_push "$backend" || return 0
  fm_backend_source "$backend" || return 1
  case "$backend" in
    herdr-core)
      local key blocked dead gen busy meta=${3:-}
      [ ! -L "$meta" ] && [ "$(fm_meta_get "$meta" window)" = "$2" ] || return 1
      gen=$(fm_meta_get "$meta" spawn_gen)
      [ -n "$gen" ] || return 1
      key=$(window_key "$2")
      blocked="$1/.hc-blocked-$key"
      dead="$1/.dead-reported-$key"
      if [ ! -L "$blocked" ] && [ -f "$blocked" ] && [ "$(cat "$blocked")" = "$gen" ]; then
        rm -f -- "$blocked" || return 1
      fi
      rm -f -- "$1/.paused-$key" "$1/.paused-resurfaced-$key" || return 1
      if [ -e "$dead" ] || [ -L "$dead" ]; then
        [ ! -L "$dead" ] && [ -f "$dead" ] || return 1
        busy=$(fm_meta_get "$meta" busy_gen)
        case "$(cat "$dead")" in
          "dead $2"|"missing $2"|"dead ${busy:-$2}"|"missing ${busy:-$2}") ;;
          *) return 1 ;;
        esac
      fi
      rm -f -- "$dead" "$1/.stale-since-$key" ;;
    herdr) fm_backend_herdr_clear_transition "$@" ;;
    *) return 0 ;;
  esac
}
