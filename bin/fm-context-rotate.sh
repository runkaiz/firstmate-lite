#!/usr/bin/env bash
# fm-context-rotate.sh - the watcher's automatic context-rotation handoff.
# Usage:
#   fm-context-rotate.sh start <task-id> <percent> [<generation> [<report-epoch>]]
#   fm-context-rotate.sh ready <task-id> <report-epoch> [<generation>]
#   fm-context-rotate.sh sweep [<poll-epoch>]
#
# bin/fm-watch.sh runs this synchronously so a healthy worker's routine context
# refresh takes no supervisor turn. stdout is empty when handled silently,
# and each escalation emits one `stale:` wake reason for the watcher to
# queue, naming the concrete failure and pointing at the manual Context
# rotation procedure in stuck-crewmate-recovery. Exit 2 is a usage error and
# exit 1 an internal failure the watcher reports itself. Every action taken (a
# new deferral, a sent handoff, a relaunch, an escalation) adds one line to the
# watcher's triage log; a step that changes nothing logs nothing.
# Use the caller's home layout for lifecycle helpers. Pass only inherited
# overrides so a stock marked lab stays eligible for the lifecycle guard.
#
# State: state/<task-id>.rotation-handoff holds one line per task:
#   v1 gen=<spawn-gen> state=<sent|deferred|ready|escalated> percent=<N|?> first=<N> seq=<N> msg=<NNN.msg|-> at=<epoch>
# first is the reading that opened the handoff. percent is the latest crossing
# until the handoff is sent, then the screen reading taken at send time, or `?`
# when that read gave none.
# A record belongs to one spawn generation; a record for any other generation
# is dropped, because a newer session replaced the one it described.
#
# start   A worker reached the rotation threshold (bin/fm-classify-lib.sh owns
#         it): a screen reading or its own `context rotation at <N>%` report.
#         Silent for a finished worker and for a generation whose handoff is
#         already sent, ready, or escalated, so a repeated trigger never re-sends.
#         Defers, retried by sweep, while the worker has a declared wait or open
#         decision or bin/fm-crew-state.sh shows a no-mistakes step executing, a
#         parked gate, or a blocked, paused, or failed state. Escalates once
#         when the adapter's relaunch would resume the bound conversation
#         (fm_control_relaunch_resume_binding), since only a fresh session rotates.
#         Otherwise sends the standard handoff steer through bin/fm-send.sh and
#         records the exact inbox message it created. The steer gives a
#         six-field checkpoint template with a 2 KB cap for
#         data/<task-id>/rotation-notes-<seq>.md (the next unused seq); earlier
#         notes stay on disk for lookup, never as required reading.
# ready   The worker reported `context rotation ready`. A report stamped before
#         the current session started is ignored. Otherwise verifies the sent
#         handoff: non-empty notes, handled/<msg> and handled/<msg>.read
#         present, <msg> gone from the inbox root. Retains verified readiness while
#         rotation is deferred. Then relaunches through
#         `bin/fm-control.sh <task-id> relaunch --note`, pointing the
#         replacement at the notes, and removes the record. A report with no
#         handoff in flight, a failed check, or a failed relaunch escalates
#         with the available notes and inbox evidence left for recovery.
# sweep   Drops records for retired tasks and replaced generations, retries
#         deferred starts and ready relaunches every 300 seconds, and escalates
#         once a sent handoff has waited 2700 seconds for readiness and pending
#         status has been classified. A raised threshold, or rotation turned
#         off, can retire a deferred crossing and let the current worker be
#         sampled again.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
SEND_BIN="${FM_CONTEXT_ROTATE_SEND_BIN:-$SCRIPT_DIR/fm-send.sh}"
CONTROL_BIN="${FM_CONTEXT_ROTATE_CONTROL_BIN:-$SCRIPT_DIR/fm-control.sh}"
USE_BIN="${FM_CONTEXT_ROTATE_USE_BIN:-$SCRIPT_DIR/fm-context-use.sh}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-push-transition-lib.sh
. "$SCRIPT_DIR/fm-push-transition-lib.sh"

RETRY_SECS=300
HANDOFF_SECS=2700

usage() {
  sed -n '2,6{s/^# \{0,1\}//;p;}' "$0"
}

record_path() { printf '%s/%s.rotation-handoff' "$STATE" "$1"; }

# Read <task>'s record into the r_* globals; 1 when absent or malformed.
record_read() {  # <task>
  local line field
  r_gen='' r_state='' r_percent='' r_first='' r_seq='' r_msg='' r_at=''
  { IFS= read -r line < "$(record_path "$1")"; } 2>/dev/null || return 1
  case "$line" in 'v1 '*) ;; *) return 1 ;; esac
  for field in $line; do
    case "$field" in
      gen=*) r_gen=${field#gen=} ;;
      state=*) r_state=${field#state=} ;;
      percent=*) r_percent=${field#percent=} ;;
      first=*) r_first=${field#first=} ;;
      seq=*) r_seq=${field#seq=} ;;
      msg=*) r_msg=${field#msg=} ;;
      at=*) r_at=${field#at=} ;;
    esac
  done
  case "$r_state" in sent|deferred|ready|escalated) ;; *) return 1 ;; esac
  r_first=${r_first:-$r_percent}
  case "${r_percent#\?}$r_first$r_seq$r_at" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$r_gen" ] && [ -n "$r_msg" ] && [ -n "$r_percent" ]
}

record_write() {  # <task> <gen> <state> <percent> <first> <seq> <msg> <at>
  local path tmp
  path=$(record_path "$1")
  tmp="$path.tmp.$$"
  if printf 'v1 gen=%s state=%s percent=%s first=%s seq=%s msg=%s at=%s\n' \
    "$2" "$3" "$4" "$5" "$6" "$7" "$8" > "$tmp" \
    && mv -f "$tmp" "$path"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

now_epoch() { date +%s; }

task_generation() {  # <meta>
  local gen
  _fm_meta_get_to gen "$1" spawn_gen
  printf '%s' "${gen:-legacy}"
}

notes_path() { printf '%s/%s/rotation-notes-%s.md' "$DATA" "$1" "$2"; }

next_seq() {  # <task> <floor>
  local f n max=$2
  for f in "$DATA/$1"/rotation-notes-*.md; do
    [ -e "$f" ] || continue
    n=${f##*/rotation-notes-}
    n=${n%.md}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "${#n}" -le 9 ] || continue
    [ "$n" -le "$max" ] || max=$n
  done
  printf '%s' "$((max + 1))"
}

escalate() {  # <task> <percent> <detail>
  local meta="$STATE/$1.meta" win
  win=$(fm_backend_target_of_meta "$meta" 2>/dev/null) || win=
  printf 'stale: %s (context rotation for %s at %s%%: %s; follow references/context-rotation.md in stuck-crewmate-recovery)\n' \
    "${win:-$1}" "$1" "$2" "$3"
  triage_log "context rotation escalated for $1 at $2%: $3"
}

report_is_current() {  # <generation> <report-epoch>
  local generation_re='^s([0-9]{1,12})\.[0-9]+\.[0-9]+$'
  [ "$2" -gt 0 ] || return 1
  if [[ "$1" =~ $generation_re ]]; then
    [ "$2" -ge "${BASH_REMATCH[1]}" ]
  fi
}

cmd_start() {  # <task> <percent> [generation] [report-epoch]
  local task=$1 percent=$2 meta="$STATE/$1.meta" statusf="$STATE/$1.status" gen harness backend target
  local seq floor=0 notes msg out rc now expected_gen sampled first=$percent deferred=0 threshold sent_at reading
  [ -f "$meta" ] && fm_meta_is_worker "$meta" || return 0
  fm_control_rotation_terminal "$statusf" && return 0
  gen=$(task_generation "$meta")
  [ -z "${3-}" ] || [ "$3" = "$gen" ] || return 0
  [ "$#" -lt 4 ] || report_is_current "$gen" "$4" || return 0
  if record_read "$task" && [ "$r_gen" = "$gen" ]; then
    case "$r_state" in sent|ready|escalated) return 0 ;; esac
    floor=$r_seq
    first=$r_first
    deferred=1
  fi
  harness=$(fm_meta_get "$meta" harness)
  threshold=$(fm_context_rotation_percent "$harness")
  if [ "$threshold" = "$FM_CONTEXT_ROTATION_OFF" ] || [ "$percent" -lt "$threshold" ]; then
    if [ "$deferred" = 1 ] &&
      { [ "$threshold" = "$FM_CONTEXT_ROTATION_OFF" ] || [ "$r_percent" -lt "$threshold" ]; }; then
      rm -f "$(record_path "$task")" || return 1
      if { read -r sampled _ < "$STATE/$task.context-rotation"; } 2>/dev/null && [ "$sampled" = "$gen" ]; then
        rm -f "$STATE/$task.context-rotation" || return 1
      fi
    fi
    return 0
  fi
  now=$(now_epoch)
  if FM_HOME="$FM_HOME" fm_control_rotation_deferred "$task" "$statusf"; then
    record_write "$task" "$gen" deferred "$percent" "$first" "$floor" - "$now" || return 1
    [ "$deferred" -eq 1 ] || triage_log "context rotation deferred for $task at $percent%"
    return 0
  fi
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  if fm_control_relaunch_resume_binding "$harness" "$backend" "$target" >/dev/null; then
    record_write "$task" "$gen" escalated "$percent" "$first" "$floor" - "$now" || return 1
    escalate "$task" "$percent" "the worker's relaunch resumes its bound $harness conversation, so it needs a fresh session arranged by hand"
    return 0
  fi
  sent_at=$(FM_HOME="$FM_HOME" fm_run_timed "$FM_CONTEXT_READ_TIMEOUT" "$USE_BIN" "$task" 2>/dev/null)
  sent_at=${sent_at%\%}
  reading="$sent_at% context"
  case "$sent_at" in ''|*[!0-9]*) sent_at='?' reading="$first% context when first seen" ;; esac
  seq=$(next_seq "$task" "$floor")
  notes=$(notes_path "$task" "$seq")
  mkdir -p "${notes%/*}" 2>/dev/null || true
  [ "$(task_generation "$meta")" = "$gen" ] || return 0
  expected_gen=$gen
  [ "$gen" != legacy ] || expected_gen=''
  out=$(FM_HOME="$FM_HOME" FM_SEND_EXPECTED_SPAWN_GEN="$expected_gen" FM_SEND_IDEMPOTENT=0 FM_SEND_PRINT_INBOX_RECORD=1 \
    "$SEND_BIN" "$task" \
    "Context rotation handoff ($reading): create the .read receipt for this message on opening it, finish only your current step, commit any clean progress on your branch, and write a self-contained resume checkpoint at $notes with exactly these six fields: (1) Branch/HEAD; (2) Dirty - uncommitted files; (3) Active constraints/decisions - critical decisions, mid-task instructions still in force, open decisions or gates; (4) Tests run - commands and results; (5) Owned resources/run - including any active validation run; (6) Exact next step. Hard cap <= 2 KB (under ~35 lines, bullet points only, no prose paragraphs or command logs); exceed it only for detail that would be unsafe to lose. Restate what still matters from earlier rotation notes instead of telling your replacement to read them; they stay on disk, so cite one by path only for optional detail. If you are driving a no-mistakes run, stop at its next gate or outcome; your replacement reattaches to the same run. Then move this message into handled/, append 'working [at=<epoch>]: $FM_CONTEXT_ROTATION_READY' to $statusf, and end your turn." 2>&1)
  rc=$?
  [ -f "$meta" ] && [ "$(task_generation "$meta")" = "$gen" ] || return 0
  if [ "$rc" -ne 0 ]; then
    record_write "$task" "$gen" escalated "$percent" "$first" "$seq" - "$now" || return 1
    escalate "$task" "$percent" "the handoff steer could not be sent ($(printf '%s' "$out" | tail -1))"
    return 0
  fi
  local receipt_re='^inbox-record: ([0-9]+\.msg)$'
  if [[ "${out##*$'\n'}" =~ $receipt_re ]]; then
    msg=${BASH_REMATCH[1]}
  else
    record_write "$task" "$gen" escalated "$percent" "$first" "$seq" - "$now" || return 1
    escalate "$task" "$percent" "the handoff steer reported success without its inbox record"
    return 0
  fi
  record_write "$task" "$gen" sent "$sent_at" "$first" "$seq" "$msg" "$now" || return 1
  triage_log "context rotation handoff sent to $task at $sent_at% (first seen at $first%)"
}

cmd_ready() {  # <task> <report-epoch> [generation]
  local task=$1 reported=$2 meta="$STATE/$1.meta" gen
  [ -f "$meta" ] && fm_meta_is_worker "$meta" || return 0
  gen=$(task_generation "$meta")
  [ -z "${3-}" ] || [ "$3" = "$gen" ] || return 0
  report_is_current "$gen" "$reported" || return 0
  if record_read "$task" && [ "$r_gen" = "$gen" ]; then
    case "$r_state" in
      sent|ready) relaunch_ready "$task" "$gen"; return $? ;;
    esac
  fi
  FM_HOME="$FM_HOME" fm_control_rotation_relaunch_allowed "$STATE" "$task" "$gen" || return 0
  if [ "$r_gen" = "$gen" ] && [ "$r_state" = escalated ]; then
    escalate "$task" "$r_percent" "the worker reported ready after its automatic handoff was escalated; verify the handoff and relaunch it by hand"
  else
    escalate "$task" "${r_percent:-?}" "the worker reported ready but no automatic handoff is in flight"
  fi
}

relaunch_ready() {  # <task> <generation>
  local task=$1 gen=$2 meta="$STATE/$1.meta" notes inbox out rc guard=0 harness busy_gen replacement tmp
  FM_HOME="$FM_HOME" fm_control_rotation_relaunch_allowed "$STATE" "$task" "$gen" || guard=$?
  if [ "$guard" -eq 2 ]; then
    rm -f "$(record_path "$task")"
    return $?
  fi
  notes=$(notes_path "$task" "$r_seq")
  inbox="$STATE/$task.inbox"
  out=
  if [ ! -s "$notes" ]; then
    out="its resume notes $notes are missing or empty"
  elif [ -e "$inbox/$r_msg" ]; then
    out="its handoff instruction $inbox/$r_msg is still in the inbox root"
  elif [ ! -f "$inbox/handled/$r_msg" ] || [ ! -f "$inbox/handled/$r_msg.read" ]; then
    out="its handoff instruction or read receipt is missing from $inbox/handled"
  fi
  if [ -n "$out" ]; then
    record_write "$task" "$gen" escalated "$r_percent" "$r_first" "$r_seq" "$r_msg" "$r_at" || return 1
    escalate "$task" "$r_percent" "the worker reported ready but $out"
    return 0
  fi
  record_write "$task" "$gen" ready "$r_percent" "$r_first" "$r_seq" "$r_msg" "$(now_epoch)" || return 1
  [ "$guard" -eq 0 ] || return 0
  harness=$(fm_meta_get "$meta" harness)
  busy_gen=$(fm_busy_current_gen "$STATE" "$task") || busy_gen=-
  out=$(FM_HOME="$FM_HOME" FM_CONTROL_ROTATION_GENERATION="$gen" \
    "$CONTROL_BIN" "$task" relaunch \
    --note "Context rotation $r_seq: read $notes first and continue from its next action. Open earlier rotation notes only for a detail it points to." 2>&1)
  rc=$?
  [ "$rc" -ne "$FM_CONTROL_ROTATION_DEFERRED_EXIT" ] || return 0
  if [ "$rc" -ne 0 ]; then
    record_write "$task" "$gen" escalated "$r_percent" "$r_first" "$r_seq" "$r_msg" "$r_at" || return 1
    escalate "$task" "$r_percent" "the automatic relaunch failed with exit $rc ($(printf '%s' "$out" | tail -1)); the notes at $notes and every local change are preserved"
    return 0
  fi
  case "$harness" in
    claude*|codex*|pi|omp)
      replacement=$(task_generation "$meta")
      tmp="$STATE/$task.rotation-stop.tmp.$$"
      if ! printf '%s %s %s\n' "$gen" "$replacement" "$busy_gen" > "$tmp" ||
        ! mv -f "$tmp" "$STATE/$task.rotation-stop"; then
        rm -f "$tmp"
        return 1
      fi
      ;;
  esac
  triage_log "context rotation relaunched $task (handoff sent at $r_percent%, first seen at $r_first%)"
  rm -f "$(record_path "$task")"
}

cmd_sweep() {
  local rec task meta gen now statusf size classified span threshold
  now=${1:-$(now_epoch)}
  for rec in "$STATE"/*.rotation-handoff; do
    [ -f "$rec" ] || continue
    task=${rec##*/}; task=${task%.rotation-handoff}
    meta="$STATE/$task.meta"
    if [ ! -f "$meta" ] || ! fm_meta_is_worker "$meta" || ! record_read "$task"; then
      rm -f "$rec"
      continue
    fi
    gen=$(task_generation "$meta")
    statusf="$STATE/$task.status"
    if [ "$r_gen" != "$gen" ] || fm_control_rotation_terminal "$statusf"; then
      rm -f "$rec"
      continue
    fi
    size=0
    classified=0
    if [ -f "$statusf" ]; then
      size=$(_fm_status_file_size "$statusf") || continue
      classified=$(fm_wake_signal_seen_size "$STATE" "$statusf")
      if [ "$size" -gt "$classified" ]; then
        span=0
        fm_control_rotation_span_allowed "$statusf" "$classified" || span=$?
        if [ "$span" -eq 2 ]; then
          rm -f "$rec"
          continue
        fi
      fi
    fi
    case "$r_state" in
      deferred)
        threshold=$(fm_context_rotation_percent "$(fm_meta_get "$meta" harness)")
        if [ "$threshold" = "$FM_CONTEXT_ROTATION_OFF" ] || [ "$r_percent" -lt "$threshold" ] ||
          [ "$((now - r_at))" -ge "$RETRY_SECS" ]; then
          cmd_start "$task" "$r_percent" "$gen" || return 1
        fi
        ;;
      ready)
        if [ "$((now - r_at))" -ge "$RETRY_SECS" ]; then
          relaunch_ready "$task" "$gen" || return 1
        fi
        ;;
      sent)
        if [ "$((now - r_at))" -ge "$HANDOFF_SECS" ]; then
          [ "$size" -le "$classified" ] || continue
          if [ -f "$statusf" ]; then
            size=$(_fm_status_file_size "$statusf") || continue
            [ "$size" -le "$classified" ] || continue
          fi
          record_write "$task" "$gen" escalated "$r_percent" "$r_first" "$r_seq" "$r_msg" "$r_at" || return 1
          escalate "$task" "$r_percent" "no readiness report $((now - r_at))s after the handoff steer $STATE/$task.inbox/$r_msg"
        fi
        ;;
    esac
  done
  return 0
}

case "${1-}" in
  -h|--help) usage ;;
  start)
    [ "$#" -ge 3 ] && [ "$#" -le 5 ] || { usage >&2; exit 2; }
    case "$2$3" in *[!A-Za-z0-9._-]*|'') usage >&2; exit 2 ;; esac
    case "$3" in *[!0-9]*) usage >&2; exit 2 ;; esac
    if [ "$#" -eq 5 ]; then
      case "$5" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac
    fi
    shift
    cmd_start "$@"
    ;;
  ready)
    [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || { usage >&2; exit 2; }
    case "$2" in *[!A-Za-z0-9._-]*|'') usage >&2; exit 2 ;; esac
    case "$3" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac
    shift
    cmd_ready "$@"
    ;;
  sweep)
    [ "$#" -le 2 ] || { usage >&2; exit 2; }
    case "${2:-0}" in *[!0-9]*) usage >&2; exit 2 ;; esac
    cmd_sweep "${2-}"
    ;;
  *) usage >&2; exit 2 ;;
esac
