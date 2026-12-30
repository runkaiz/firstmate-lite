# shellcheck shell=bash
# Shared "supervision missing" predicate.
# Usage: . bin/fm-supervision-lib.sh
#
# Reports whether a firstmate home needs supervision (fm_supervision_status
# below is the single owner of that condition set), and whether its watcher has
# a fresh liveness beacon (state/.last-watcher-beat, touched every poll cycle,
# within the grace window).
# bin/fm-turnend-guard.sh uses the PID-strict fm_watcher_healthy from
# bin/fm-wake-lib.sh for its block decision. bin/fm-guard.sh uses the model-aware
# fm_watcher_supervision_verdict (also in bin/fm-wake-lib.sh), which owns what a
# live watcher process means per supervision model. The status fields here retain
# the beacon-age details used in their messages.

FM_SUP_LIB_DIR=${BASH_SOURCE[0]%/*}
# shellcheck disable=SC2034 # Read by fm-watch-arm.sh and fm-watch.sh after sourcing.
FM_SUP_IDLE_NOTICE='watcher: idle - no work needs supervision'

# Runs in a bounded subprocess. A hold is permission to preserve the task,
# while the endpoint and validation records decide whether work is still live.
fm_sup_task_parked() {
  local state=$1 meta=$2 id=$3 kind mode backend target branch worktree overview run before
  local control="$state/.control-$id.lock"
  [ ! -e "$control" ] && [ ! -L "$control" ] || return 1
  before=$(cat "$meta") || return 1
  # Canonical library roots are linted independently.
  # shellcheck source=/dev/null
  . "$FM_SUP_LIB_DIR/fm-backend.sh" || return 1
  kind=$(fm_backend_meta_exact_value "$meta" kind) || return 1
  case "$kind" in ship|scout) ;; *) return 1 ;; esac
  fm_backend_validate_task_endpoint "$meta" "$id" >/dev/null 2>&1 || return 1
  backend=$FM_BACKEND_VALIDATED_BACKEND
  target=$FM_BACKEND_VALIDATED_TARGET
  # Use only local runtime reads, even when a task carries a remote endpoint.
  case "$backend" in herdr|herdr-core) ;; *) return 1 ;; esac

  FM_BACKLOG_ROW_TIMEOUT_SECS=1 FM_STATE_OVERRIDE="$state" \
    "$FM_SUP_LIB_DIR/fm-captain-hold.sh" open "$id" || return 1
  case "$(fm_backend_agent_state "$backend" "$target")" in
    dead|missing) ;;
    *) return 1 ;;
  esac

  mode=$(fm_backend_meta_exact_value "$meta" mode) || mode=
  if [ "$kind" = ship ] && [ "$mode" != local-only ] && [ "$mode" != direct-PR ]; then
    # A ship's pipeline can outlive its worker. Ask the local run inventory,
    # which also resolves the repository identity for linked worktrees.
    # shellcheck source=/dev/null
    . "$FM_SUP_LIB_DIR/fm-nm-run-lib.sh" || return 1
    branch=$(fm_backend_meta_exact_value "$meta" branch) || return 1
    worktree=$(fm_backend_meta_exact_value "$meta" worktree) || return 1
    [ "$(git -C "$worktree" symbolic-ref --quiet --short HEAD)" = "$branch" ] || return 1
    overview=$(fm_nm_run_checked "$worktree" 1 axi) || return 1
    [ "$(fm_nm_strip_quotes "$(fm_nm_field "$overview" current_branch)")" = "$branch" ] || return 1
    case "$(fm_nm_strip_quotes "$(fm_nm_field "$overview" repo)")" in /*) ;; *) return 1 ;; esac
    run=$(fm_nm_select_run "$branch" "$overview" "$worktree" 1 require-inactive) || return 1
    case "$run" in
      absent) ;;
      selected\|*)
        run=${run#selected|*|}
        [ "$(fm_nm_run_status_class "${run%%|*}")" = terminal ] || return 1 ;;
      *) return 1 ;;
    esac
  fi

  # Control serializes relaunches and can replace the metadata atomically.
  [ "$(cat "$meta")" = "$before" ] && [ ! -e "$control" ] && [ ! -L "$control" ]
}

# Portable mtime; Linux stat lacks -f, macOS stat lacks -c.
fm_sup_stat_mtime() {
  if [ "$(uname)" = Darwin ]; then
    /usr/bin/stat -f %m "$1" 2>/dev/null
  else
    stat -c %Y "$1" 2>/dev/null
  fi
}

# fm_supervision_status <state-dir> [grace-seconds]
# Populates FM_SUP_IN_FLIGHT, FM_SUP_SOURCES and FM_SUP_CHECKS counts;
# FM_SUP_NEEDED is true for tasks other than provably stopped, durably held
# tasks, registered process-event sources, registered custom checks or queued
# wakes. PR polls belong to tasks and do not count separately.
# A check-trust binding proves registration; execution-time validation remains
# the check sweep's responsibility, so a rejected check still needs supervision.
# FM_SUP_WATCHER_FRESH and FM_SUP_BEACON_DESC describe beacon freshness;
# FM_SUP_QUEUE_PENDING describes unread durable wake records.
# Grace defaults to FM_GUARD_GRACE, then 300 seconds. Always returns zero.
fm_supervision_status() {
  local state=$1 grace=${2:-${FM_GUARD_GRACE:-300}} meta source check id beat m age
  local probe_timed_out=0
  local home=${FM_HOME:-${FM_ROOT_OVERRIDE:-${1%/*}}}
  local backlog=${FM_DATA_OVERRIDE:-$home/data}/backlog.md
  local queue=${FM_WAKE_QUEUE:-$state/.wake-queue}
  # shellcheck disable=SC2034 # Keep the sourced backend's configuration local to this call.
  local FM_HOME=$home FM_ROOT=${FM_ROOT:-} FM_BACKEND_CONFIG_DIR
  # shellcheck source=/dev/null
  . "$FM_SUP_LIB_DIR/fm-backend.sh"
  FM_SUP_IN_FLIGHT=0
  FM_SUP_NEEDED=false
  FM_SUP_WATCHER_FRESH=false
  FM_SUP_BEACON_DESC=never
  FM_SUP_QUEUE_PENDING=false

  for meta in "$state"/*.meta; do
    [ -e "$meta" ] || [ -L "$meta" ] || continue
    fm_meta_is_worker "$meta" || continue
    id=${meta##*/}
    id=${id%.meta}
    # Only proven parked tasks can be excluded. Once a proof stalls, retain all remaining tasks
    # for this read so a shared stalled dependency cannot delay every task.
    if [ "$probe_timed_out" -eq 0 ] \
      && [ -f "$meta" ] && [ -r "$meta" ] && [ ! -L "$meta" ] \
      && [ -f "$backlog" ] && [ -r "$backlog" ] && [ ! -L "$backlog" ] \
      && [ ! -e "$state/$id.pr-poll" ] && [ ! -L "$state/$id.pr-poll" ] \
      && [ ! -e "$state/$id.pr-poll-registration" ] && [ ! -L "$state/$id.pr-poll-registration" ] \
      && [ ! -e "$state/$id.pr-poll-retirement" ] && [ ! -L "$state/$id.pr-poll-retirement" ]; then
      # shellcheck source=bin/fm-timeout-lib.sh
      . "$FM_SUP_LIB_DIR/fm-timeout-lib.sh"
      # shellcheck disable=SC2016 # The child expands its own arguments.
      if FM_HOME="$home" fm_run_timed 2 bash -c \
          '. "$1/fm-supervision-lib.sh" && fm_sup_task_parked "$2" "$3" "$4"' \
          _ "$FM_SUP_LIB_DIR" "$state" "$meta" "$id" >/dev/null 2>&1; then
        continue
      elif fm_timed_out "$?"; then
        probe_timed_out=1
      fi
    fi
    FM_SUP_IN_FLIGHT=$((FM_SUP_IN_FLIGHT + 1))
  done
  FM_SUP_SOURCES=0
  for source in "$state"/procevent/*.source; do
    [ -e "$source" ] || continue
    FM_SUP_SOURCES=$((FM_SUP_SOURCES + 1))
  done
  FM_SUP_CHECKS=0
  for check in "$state"/*.check.sh; do
    [ -e "$check" ] || continue
    id=${check##*/}
    id=${id%.check.sh}
    if [ "$id" = x-watch ]; then
      continue
    fi
    [ -e "$state/$id.check-trust" ] || continue
    fm_meta_is_worker "$state/$id.meta" || continue
    FM_SUP_CHECKS=$((FM_SUP_CHECKS + 1))
  done
  # shellcheck disable=SC2034 # Also read by callers after sourcing.
  [ ! -s "$queue" ] || FM_SUP_QUEUE_PENDING=true
  if [ "$FM_SUP_IN_FLIGHT" -gt 0 ] \
    || [ "$FM_SUP_SOURCES" -gt 0 ] \
    || [ "$FM_SUP_CHECKS" -gt 0 ] \
    || [ "$FM_SUP_QUEUE_PENDING" = true ]; then
    FM_SUP_NEEDED=true
  fi

  beat="$state/.last-watcher-beat"
  if [ -e "$beat" ]; then
    m=$(fm_sup_stat_mtime "$beat")
    if [ -n "$m" ]; then
      age=$(( $(date +%s) - m ))
      FM_SUP_BEACON_DESC="${age}s ago"
      [ "$age" -lt "$grace" ] && FM_SUP_WATCHER_FRESH=true
    else
      # shellcheck disable=SC2034 # Read by callers (fm-guard.sh) after sourcing.
      FM_SUP_BEACON_DESC=unknown
    fi
  fi

  return 0
}

# fm_supervision_needed <state-dir> [grace-seconds]
# Exit 0 (true) exactly when the home needs a watcher.
fm_supervision_needed() {
  fm_supervision_status "$@"
  [ "$FM_SUP_NEEDED" = true ]
}

# fm_supervision_unhealthy <state-dir> [grace-seconds]
# Exit 0 (true) exactly when supervision is needed and no watcher has a fresh
# beacon. Exit 1 (false) otherwise.
fm_supervision_unhealthy() {
  fm_supervision_status "$@"
  [ "$FM_SUP_NEEDED" = true ] && [ "$FM_SUP_WATCHER_FRESH" = false ]
}
