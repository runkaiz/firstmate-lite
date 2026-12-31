#!/usr/bin/env bash
# Present durable watcher wake records, retire unusable rows and replay rows of
# already-handled process-event results, optionally acknowledge handled records,
# annotate every unread line for validated signal status keys, surface unread
# informational status lines, latest unpresented captain-relevant task events
# (STATUS OUTCOME BACKSTOP), OPEN DECISIONS, and captain-call record divergence,
# then assert liveness.
#
# Usage: fm-wake-drain.sh [--verbose] [--ack-through SEQUENCE --recovery-generation GENERATION]
# Presentation is compact by default and changes no durable record:
# - row keys, signal files and check script paths under the state directory
#   print relative to it. Check results are preserved verbatim;
# - a signal row's payload keeps its `signal:` or `needs-decision:` verb and
#   lists only batch files that have no presented row of their own;
# - `wake-EVENT latest:` marks the newest unread status line of a signalled task
#   and `wake-EVENT unread:` an earlier unread one; both are wake events
#   observed at drain, not current state, and `(historical, maybe not the
#   trigger)` marks one shown for a turn-end row;
# - the watcher-down alarm is bin/fm-guard.sh's two-line form.
# --verbose (or FM_VERBOSE=1) prints the stored rows unchanged and the guard's
# full banner.
#
# Stderr names the exact `handled` command for each presented captured process-event result.
# Never acknowledge during the drain: an interrupted handling turn must remain
# durable for re-handling.
# .main.status-wake-presented stores tab-separated wake binding, task,
# status byte endpoint, and file identity after successful presentation.
# Acknowledgement records terminal receipts only for snapshots bound to its
# consumed rows or empty-queue recovery generation; annotations bind to their
# signal and backstops to the cutoff or recovery:<generation> when no row exists.
#
# Keep sequence-bound row consumption independent from generation-bound episode
# retirement; docs/watcher-continuity.md owns the recovery contract.
# Every scratch file this script mints (.wake-presented-rows.tmp.*,
# .wake-rows.consume.*, .wake-queue.retire.*, .wake-queue.ack.*) is created and
# removed under the queue lock, so one found while taking that lock was left by
# a drain that died mid-write; each locked drain rotates such leftovers away
# before doing anything else.
# FM_STATUS_PRESENTATION_LOCK_TIMEOUT sets the positive whole-second wait for
# presentation-path locks (default 10); queue mutation locks remain blocking.
set -u

SCRIPT_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-line-cap-lib.sh
. "$SCRIPT_DIR/fm-line-cap-lib.sh"
# shellcheck source=bin/fm-house-decisions-lib.sh
. "$SCRIPT_DIR/fm-house-decisions-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-procevent-lib.sh
. "$SCRIPT_DIR/fm-procevent-lib.sh"

DRAIN_TMP=
DRAIN_LOCK_HELD=false
RAW_ROWS=
RECOVERY_MARKER="$STATE/.watcher-down"
RECOVERY_MARKER_TOKEN=
RECOVERY_ACK_REQUIRED=false
RECOVERY_ACK_MOVED=false
ACK_THROUGH=
ACK_GENERATION=
ACK_REMOVED=0
PRESENTED_MAX=0
ACK_FINGERPRINTS=
ACK_NOTICE_FINGERPRINTS=
PRESENTATION_LOCK_TIMEOUT=${FM_STATUS_PRESENTATION_LOCK_TIMEOUT:-10}
case "$PRESENTATION_LOCK_TIMEOUT" in ''|*[!0-9]*|0) PRESENTATION_LOCK_TIMEOUT=10 ;; esac

PRESENTED_ROWS_FILE="$STATE/.wake-presented-rows"
STATUS_WAKE_SNAPSHOTS="$STATE/.main.status-wake-presented"

rows_file_valid() {  # <rows-file>
  [ -s "$1" ] && awk 'BEGIN { ok=1 } !/^[0-9]+$/ || seen[$0]++ { ok=0 } END { exit !ok }' "$1"
}

# rotate_scratch_locked: remove scratch a dead drain left behind (header).
rotate_scratch_locked() {
  local scratch
  for scratch in "$STATE"/.wake-presented-rows.tmp.* "$STATE"/.wake-rows.consume.* \
    "$STATE"/.wake-queue.retire.* "$STATE"/.wake-queue.ack.*; do
    [ -e "$scratch" ] || [ -L "$scratch" ] || continue
    rm -f -- "$scratch"
  done
}

# Retire rows that cannot be consumed. A presentation and an acknowledgement
# require the five appended fields and a numeric sequence, so a truncated or
# corrupted row is counted as queued while it can never be presented and can
# never be named by an --ack-through cutoff: left alone it wedges the queue for
# good. Runs under the queue lock, so no concurrent append is observed
# half-written. A repair that cannot be written (state/ full, unwritable,
# unreadable) is reported and never fatal: the usable rows are still presentable
# and acknowledgeable, and failing the whole drain would strand them too.
retire_unconsumable_rows_locked() {
  local retired unusable queued kept
  [ -f "$FM_WAKE_QUEUE" ] || return 0
  if DRAIN_TMP=$(mktemp "$STATE/.wake-queue.retire.XXXXXX") \
    && chmod 0600 "$DRAIN_TMP" \
    && unusable=$(awk -F '\t' -v keep="$DRAIN_TMP" '
      NF >= 5 && $2 ~ /^[0-9]+$/ { print > keep; next }
      { shown++; if (shown <= 20) printf "wake drain:   %s\n", $0 }
      END { if (shown > 20) printf "wake drain:   ... %d further unusable row(s) not shown\n", shown - 20 }
    ' "$FM_WAKE_QUEUE"); then
    queued=$(awk 'END { print NR }' "$FM_WAKE_QUEUE")
    kept=$(awk 'END { print NR }' "$DRAIN_TMP")
    retired=$(( queued - kept ))
    if [ "$retired" -eq 0 ]; then
      rm -f -- "$DRAIN_TMP"
      DRAIN_TMP=
      return 0
    fi
    if _fm_atomic_replace "$DRAIN_TMP" "$FM_WAKE_QUEUE"; then
      DRAIN_TMP=
      printf 'wake drain: retired %s unusable queue row(s) that carried no sequence to present or acknowledge:\n%s\n' \
        "$retired" "$unusable" >&2
      return 0
    fi
  fi
  printf 'wake drain: unusable queue row(s) could not be retired (check that %s is readable and %s is writable); continuing with the rows that remain usable\n' \
    "$FM_WAKE_QUEUE" "$STATE" >&2
}

# A captured result re-published before its owner ran `handled` leaves a replay
# row behind. Once the durable handled marker exists, presenting it again only
# invites a repeat of the report already delivered, so it is retired unpresented.
retire_handled_procevent_rows_locked() {
  local epoch seq kind key rest id handled=''
  [ -s "$FM_WAKE_QUEUE" ] || return 0
  while IFS=$(printf '\t') read -r epoch seq kind key rest; do
    case "$key" in procevent:*:*) ;; *) continue ;; esac
    id=${key#procevent:}
    id=${id%:*}
    case "$id" in ''|*/*|.|..) continue ;; esac
    case "${key##*:}" in ''|*[!0-9]*) continue ;; esac
    fm_procevent_is_handled "$STATE" "$id" "${key##*:}" && handled="$handled $seq"
  done < "$FM_WAKE_QUEUE"
  [ -n "$handled" ] || return 0
  if DRAIN_TMP=$(mktemp "$STATE/.wake-queue.retire.XXXXXX") \
    && chmod 0600 "$DRAIN_TMP" \
    && awk -F '\t' -v seqs="$handled" '
      BEGIN { n = split(seqs, s, " "); for (i = 1; i <= n; i++) drop[s[i]] = 1 }
      NF >= 5 && ($2 in drop) { next }
      { print }
    ' "$FM_WAKE_QUEUE" > "$DRAIN_TMP" \
    && _fm_atomic_replace "$DRAIN_TMP" "$FM_WAKE_QUEUE"; then
    DRAIN_TMP=
    return 0
  fi
  [ -z "$DRAIN_TMP" ] || rm -f -- "$DRAIN_TMP"
  DRAIN_TMP=
  printf 'wake drain: already-handled process-event replay row(s) could not be retired; continuing\n' >&2
}

write_rows_file_locked() { # <target> <source>
  local target=$1 source=$2
  if [ ! -s "$source" ]; then
    rm -f -- "$target" "$source"
    return
  fi
  chmod 0600 "$source" || return 1
  _fm_atomic_replace "$source" "$target"
}

record_presented_rows_locked() {
  DRAIN_TMP=$(mktemp "$STATE/.wake-presented-rows.tmp.XXXXXX") || return 1
  awk -F '\t' 'NF >= 5 && $2 ~ /^[0-9]+$/ { print $2 }' "$FM_WAKE_QUEUE" \
    | LC_ALL=C sort -nu > "$DRAIN_TMP" || return 1
  write_rows_file_locked "$PRESENTED_ROWS_FILE" "$DRAIN_TMP" || return 1
  DRAIN_TMP=
}

consume_presented_rows_locked() { # <cutoff>
  local cutoff=$1
  if [ ! -e "$PRESENTED_ROWS_FILE" ] && [ ! -L "$PRESENTED_ROWS_FILE" ]; then
    return 0
  fi
  DRAIN_TMP=$(mktemp "$STATE/.wake-rows.consume.XXXXXX") || return 1
  awk -v cutoff="$cutoff" '$1 ~ /^[0-9]+$/ && $1 > cutoff { print $1 }' "$PRESENTED_ROWS_FILE" > "$DRAIN_TMP" || return 1
  write_rows_file_locked "$PRESENTED_ROWS_FILE" "$DRAIN_TMP" || return 1
  DRAIN_TMP=
}

# The highest sequence already presented on the last drain. Read BEFORE an ack
# consumes rows, so a row that arrived since presentation is never named as
# "the current wake" the caller may acknowledge unseen. 0 when nothing is on
# record.
presented_max_row() { # <rows-file>
  if rows_file_valid "$1" 2>/dev/null; then
    awk '$1 ~ /^[0-9]+$/ && $1 > max { max=$1 } END { print max + 0 }' "$1"
  else
    printf '0\n'
  fi
}

VERBOSE=0
[ "${FM_VERBOSE:-0}" != 1 ] || VERBOSE=1
if [ "${1:-}" = --verbose ]; then
  VERBOSE=1
  shift
fi

case "${1:-}" in
  '') ;;
  --help-full) sed -n '2,${/^#/!q;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
  -h|--help)
    cat <<'HELP'
Usage: fm-wake-drain.sh [--verbose] [--ack-through SEQUENCE --recovery-generation GENERATION]
Flags:
  --verbose   Show raw stored rows and full guard diagnostics.
  --ack-through SEQUENCE --recovery-generation GENERATION
      Acknowledge a previously handled presentation.

Drain before handling. Wake events describe observations at drain time.
Use fm-crew-state.sh for current state.
Review unread status, outstanding outcomes, decisions and divergences
even when there are no wake records.
Handle captured process results with the commands printed on stderr.
Run the printed WAKE_ACK_REQUIRED command once after handling completes.
Never acknowledge an interrupted turn.
  -h, --help   Quick reference
  --help-full  Full contract
HELP
    exit 0 ;;
  --ack-through)
    ACK_THROUGH=${2:-}
    case "$ACK_THROUGH" in ''|*[!0-9]*) echo "wake drain: invalid acknowledgement sequence" >&2; exit 2 ;; esac
    [ "${3:-}" = --recovery-generation ] \
      || { echo "wake drain: acknowledgement requires its recovery generation" >&2; exit 2; }
    ACK_GENERATION=${4:-}
    case "$ACK_GENERATION" in ''|*[!A-Za-z0-9._-]*) echo "wake drain: invalid recovery generation" >&2; exit 2 ;; esac
    [ "$#" -eq 4 ] || { echo "wake drain: unexpected acknowledgement arguments" >&2; exit 2; }
    ;;
  *) echo "usage: fm-wake-drain.sh [--verbose] [--ack-through SEQUENCE --recovery-generation GENERATION]" >&2; exit 2 ;;
esac

# Compact presentation of the deduplicated rows (header); the queue is untouched.
print_rows() {  # <deduped-raw-rows>
  if [ "$VERBOSE" = 1 ]; then
    printf '%s\n' "$1"
    return
  fi
  printf '%s\n' "$1" | LC_ALL=C FM_STATE_PREFIX="$STATE/" awk -F '\t' '
    BEGIN { state = ENVIRON["FM_STATE_PREFIX"] }
    function path_start(text, pos) {
      return substr(text, pos, length(state)) == state ? pos + length(state) : pos
    }
    function relative(path) {
      return substr(path, path_start(path, 1))
    }
    {
      rows[++count] = $0
      if ($3 == "signal") own[relative($4)] = 1
    }
    END {
      for (i = 1; i <= count; i++) {
        fields = split(rows[i], cell, "\t")
        printf "%s\t%s\t%s\t%s\t", cell[1], cell[2], cell[3], relative(cell[4])
        payload = cell[5]
        if (cell[3] == "check" && index(payload, "check: " cell[4] ": ") == 1) {
          payload = "check: " relative(substr(payload, length("check: ") + 1))
        } else if (cell[3] == "signal" && match(payload, /^(signal|needs-decision):/)) {
          printf "%s", substr(payload, 1, RLENGTH)
          pos = RLENGTH + 1
          while (substr(payload, pos, 1) == " ") {
            start = path_start(payload, pos + 1)
            pos = start
            while (pos <= length(payload) && substr(payload, pos, 1) != " ") pos++
            file = substr(payload, start, pos - start)
            if (!(file in own)) printf " %s", file
          }
          payload = substr(payload, pos)
        }
        printf "%s", payload
        for (j = 6; j <= fields; j++) printf "\t%s", cell[j]
        print ""
      }
    }
  '
}

# Defense in depth for the supervision chain: this script runs at the top of
# every wake-handling and recovery turn, so assert supervision health here too. A
# lapsed supervision chain then surfaces on a plain drain-and-handle turn, not
# only when a guarded supervision script (fm-peek/fm-send/...) happens to run.
# Reuse fm-guard.sh's model-aware alarm and FM_GUARD_GRACE instead of duplicating
# its supervision verdict. Under Claude's between-turns auto-arm model, a normal
# fire leaves a recent beacon well inside grace and stays silent mid-turn. Under
# the omp extension model, a fresh beacon also stays silent during a genuinely
# unheld-lock hand-off only while the live session proves extension ownership.
# Persistent-watcher models still require the live identity-matched watcher.
# Never let a guard hiccup change the drain's exit status.
assert_watcher_liveness() {
  FM_VERBOSE=$VERBOSE FM_GUARD_SUPPRESS_QUEUE_WARNING=1 "$SCRIPT_DIR/fm-guard.sh" || true
}

# Mark presentation-stage inactive terminal outcomes only after the handling
# turn has completed and before this acknowledgement consumes its queue rows.
# The helper ignores non-presentation and legacy keys, so this is a narrow
# receipt path rather than a second interpretation of general check wakes.
inactive_outcome_fingerprints() { # <sequence> <key-prefix>
  local cutoff=$1 prefix=$2 epoch seq kind key payload
  while IFS=$(printf '\t') read -r epoch seq kind key payload; do
    [ "$kind" = check ] || continue
    case "$seq" in ''|*[!0-9]*) continue ;; esac
    [ "$seq" -le "$cutoff" ] || continue
    case "$key" in
      "$prefix"*) printf '%s\n' "${key#"$prefix"}" ;;
    esac
  done < "$FM_WAKE_QUEUE"
}

acknowledge_inactive_outcomes() { # <mode> <newline-separated-fingerprints>
  local mode=$1 fingerprints=$2 fingerprint
  while IFS= read -r fingerprint; do
    [ -n "$fingerprint" ] || continue
    "$SCRIPT_DIR/fm-inactive-reconcile.sh" "$mode" "$fingerprint" || return 1
  done <<< "$fingerprints"
}

commit_status_wake_snapshots() {
  local rows=$1 tmp epoch seq kind key payload task endpoint ident binding=${ACK_THROUGH:-0}
  if [ "$binding" = 0 ]; then binding="recovery:${RECOVERY_MARKER_TOKEN##*:}"; fi
  [ -n "${FM_WAKE_PRESENTED_STATUS_SNAPSHOTS:-}${FM_WAKE_PRESENTED_BACKSTOP_SNAPSHOTS:-}" ] || return 0
  tmp=$(mktemp "$STATE/.status-wake-presented.XXXXXX") || return 1
  if [ -e "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ]; then
    if [ ! -f "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ] \
      || ! command cat "$STATUS_WAKE_SNAPSHOTS" > "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
  fi
  while IFS=$'\t' read -r epoch seq kind key payload; do
    [ "$kind" = signal ] || continue
    fm_wake_status_key_map "$key" || continue
    while IFS=$'\t' read -r task endpoint ident; do
      [ "$FM_WAKE_STATUS_KEY" = "$task.status" ] || continue
      printf '%s\t%s\t%s\t%s\n' "$seq" "$task" "$endpoint" "$ident" >> "$tmp" \
        || { rm -f "$tmp"; return 1; }
    done <<< "$FM_WAKE_PRESENTED_STATUS_SNAPSHOTS"
  done <<< "$rows"
  while IFS=$'\t' read -r task endpoint ident; do
    [ -n "$task" ] || continue
    printf '%s\t%s\t%s\t%s\n' "$binding" "$task" "$endpoint" "$ident" >> "$tmp" \
      || { rm -f "$tmp"; return 1; }
  done <<< "${FM_WAKE_PRESENTED_BACKSTOP_SNAPSHOTS:-}"
  if ! LC_ALL=C sort -u "$tmp" -o "$tmp" || ! _fm_atomic_replace "$tmp" "$STATUS_WAKE_SNAPSHOTS"; then
    rm -f "$tmp"
    return 1
  fi
}

# Capture under the presentation lock, then release it before taking scan or
# metadata locks: cleanup holds metadata while retiring presentation state.
# Retire only the captured entries afterward so concurrent presentations survive.
# tests/fm-inactive-reconcile.test.sh covers both interleavings.
acknowledge_status_wake_snapshots() {
  local sequences=$1 lock="$STATE/.status-presentation-lock" captured='' tmp _binding task endpoint ident rc=0
  fm_lock_acquire_wait "$lock" || return 1
  if [ -e "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ]; then
    if [ ! -f "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ]; then
      fm_lock_release "$lock"
      return 1
    fi
    captured=$(awk -F '\t' -v sequences="$sequences" '
      BEGIN { n = split(sequences, seqs, "\n"); for (i = 1; i <= n; i++) selected[seqs[i]]=1 }
      $1 in selected
    ' "$STATUS_WAKE_SNAPSHOTS") || rc=1
  fi
  fm_lock_release "$lock"
  [ "$rc" -eq 0 ] || return "$rc"
  [ -n "$captured" ] || return 0
  while IFS=$'\t' read -r _binding task endpoint ident; do
    "$SCRIPT_DIR/fm-inactive-reconcile.sh" presented-status "$task" "$endpoint" "$ident" || return 1
  done <<< "$captured"
  fm_lock_acquire_wait "$lock" || return 1
  if [ -e "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ]; then
    if [ ! -f "$STATUS_WAKE_SNAPSHOTS" ] || [ -L "$STATUS_WAKE_SNAPSHOTS" ]; then
      fm_lock_release "$lock"
      return 1
    fi
    tmp=$(mktemp "$STATE/.status-wake-presented.XXXXXX") || { fm_lock_release "$lock"; return 1; }
    awk -v captured="$captured" '
      BEGIN { n = split(captured, rows, "\n"); for (i = 1; i <= n; i++) retired[rows[i]]=1 }
      !($0 in retired)
    ' "$STATUS_WAKE_SNAPSHOTS" > "$tmp" \
      && _fm_atomic_replace "$tmp" "$STATUS_WAKE_SNAPSHOTS" || rc=1
    rm -f "$tmp"
  fi
  fm_lock_release "$lock"
  return "$rc"
}

print_status_outcome_backstop_section() {  # <task-and-endpoint-snapshot> <direct-tasks>
  local fully_presented=$2
  local snapshot=$1 task endpoint ident event event_endpoint line verb key receipt
  local output='' used=0 shown=0 omitted=0 bytes item_bytes=220 global_bytes=4000 rc=0
  STATUS_OUTCOME_BACKSTOP_ACKNOWLEDGED=
  while IFS=$(printf '\t') read -r task endpoint ident; do
    [ -n "$task" ] || continue
    receipt=$(status_outcome_backstop_cursor_offset "$STATE/$task.status") || { rc=1; break; }
    [ "$receipt" -lt "$endpoint" ] || continue
    status_snapshot_latest_event "$STATE/$task.status" "$endpoint" "$ident" || continue
    event=$FM_STATUS_SNAPSHOT_EVENT_LINE
    event_endpoint=$FM_STATUS_SNAPSHOT_EVENT_ENDPOINT
    [ "$receipt" -lt "$event_endpoint" ] || continue
    status_is_captain_relevant "$event" || continue
    verb=$(status_line_verb "$event")
    case "$verb" in
      done)
        # A direct signal already binds this same snapshot to its acknowledgement.
        if grep -Fxq -- "$task" <<< "${fully_presented:-}" &&
          grep -Fxq -- "$task"$'\t'"$event" <<< "${FM_WAKE_PRESENTED_LATEST:-}"; then
          continue
        fi
        ;;
      needs-decision|blocked)
        key=$(_fm_decision_key "$event") || key=
        [ -z "$key" ] || continue
        ;;
    esac
    line="$task $event"
    fm_cap_line_var "$line" $((item_bytes - 1))
    line=$FM_LINE_CAP_LINE
    bytes=$(( ${#line} + 1 ))
    if [ $((used + bytes)) -gt "$global_bytes" ]; then
      omitted=$((omitted + 1))
      continue
    fi
    output="$output$line
"
    STATUS_OUTCOME_BACKSTOP_ACKNOWLEDGED="$STATUS_OUTCOME_BACKSTOP_ACKNOWLEDGED$task$(printf '\t')$event_endpoint
"
    used=$((used + bytes))
    shown=$((shown + 1))
  done <<EOF
$snapshot
EOF

  [ "$rc" -eq 0 ] || return 1
  [ "$shown" -gt 0 ] || [ "$omitted" -gt 0 ] || return 0
  printf 'STATUS OUTCOME BACKSTOP (unpresented captain-facing events):\n' || return 1
  printf '%s' "$output" || return 1
  if [ "$omitted" -gt 0 ]; then
    printf 'STATUS OUTCOME BACKSTOP: %d more omitted (byte cap)\n' "$omitted" || return 1
  fi
}

# Print still-unread informational status lines (note: answers and pending-reply
# resolutions) that the OPEN DECISIONS fold never carries. Uses the same
# cursor-backed unread span as the annotation path, and runs on every drain -
# including the empty-queue fast path - so a buried answer cannot be swallowed
# when the fold later advances the cursor. Prints nothing when nothing is
# unread, which is the common case.
print_unread_status_section() {
  local snapshot=${1:-} unread task line shown=0

  if [ -n "$snapshot" ]; then
    unread=$(scan_unread_surface_snapshot "$STATE" "$snapshot") || return 1
  else
    unread=$(scan_unread_surface_lines "$STATE") || return 1
  fi
  [ -n "$unread" ] || return 0

  while IFS=$(printf '\t') read -r task line; do
    [ -n "$task" ] || continue
    [ -n "$line" ] || continue
    line="$task $line"
    if [ "$shown" -eq 0 ]; then
      printf 'UNREAD STATUS (shown once):\n' || return 1
    fi
    printf '%s\n' "$line" || return 1
    shown=$((shown + 1))
  done <<EOF
$unread
EOF

  [ "$shown" -gt 0 ] || return 0
}

# Print the consolidated OPEN DECISIONS section: every still-open
# needs-decision/blocked, fleet-wide, folded from the durable status logs by
# fm-classify-lib.sh's status_open_decisions fold (via its cursor-backed
# scan_open_decisions_incremental wrapper) rather than from the annotations
# above, so a decision buried under later unrelated appends cannot be silently
# missed. Informational `note:` lines and pending-reply resolutions are not
# decisions; print_unread_status_section owns their one-shot surface. Runs on
# every drain - including the empty-queue fast path - because the decision can
# still be open even when nothing new is queued for
# its task this turn. The incremental wrapper bounds this scan's cost to bytes
# appended to each task's status log since the LAST drain, not that log's whole
# lifetime, while still never dropping an old buried decision (see
# fm-classify-lib.sh's "incremental (cursor-backed) open-decisions fold").
# Silent: prints nothing when no decision is open, which is the
# common case. A needs-decision whose key the home registered as a house
# decision (bin/fm-house-decisions-lib.sh) also gets that rule, once per key.
print_open_decisions_section() {
  local snapshot=${1:-} open task key verb note line item_bytes=220 global_bytes=4000
  local output='' used=0 shown=0 omitted=0 bytes house_keys=' ' house_rule house_lines='' house_status

  if [ -n "$snapshot" ]; then
    open=$(scan_open_decisions_snapshot "$STATE" "$snapshot") || return 1
  else
    open=$(scan_open_decisions_incremental "$STATE") || return 1
  fi
  [ -n "$open" ] || return 0

  while IFS=$(printf '\t') read -r task key verb note; do
    [ -n "$task" ] || continue
    line="$task"
    [ "$key" = default ] || line="$line [key=$key]"
    line="$line $verb: $note"
    # The shared cut counts the item's own characters; the trailing newline this
    # section's global budget also pays for is this caller's, so the per-item
    # allowance passed down is one short of the cap.
    fm_cap_line_var "$line" $((item_bytes - 1))
    line=$FM_LINE_CAP_LINE
    bytes=$(( ${#line} + 1 ))
    if [ $((used + bytes)) -gt "$global_bytes" ]; then
      omitted=$((omitted + 1))
      continue
    fi
    output="$output$line
"
    used=$((used + bytes))
    shown=$((shown + 1))
    # A shown needs-decision whose key the home registered as a house decision
    # gets its rule printed once below, so the reader sees firstmate owns it.
    # A malformed record registers nothing; say so once instead of guessing.
    [ "$verb" = needs-decision ] || continue
    case "$house_keys" in *" $key "*) continue ;; esac
    house_keys="$house_keys$key "
    house_status=0
    house_rule=$(fm_house_decision_rule "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}" "$key" 2>/dev/null) || house_status=$?
    if [ "$house_status" -eq 2 ]; then
      house_lines='OPEN DECISIONS: the house-decision record (config/house-decisions) is malformed, so no key is treated as a house decision
'
      continue
    fi
    [ "$house_status" -eq 0 ] || continue
    house_lines="${house_lines}OPEN DECISIONS: [key=$key] is a house decision, firstmate's to answer under the home's rule: $house_rule
"
  done <<EOF
$open
EOF

  [ "$shown" -gt 0 ] || [ "$omitted" -gt 0 ] || return 0
  printf 'OPEN DECISIONS (still open):\n' || return 1
  printf '%s' "$output" || return 1
  if [ "$omitted" -gt 0 ]; then
    printf 'OPEN DECISIONS: %d more omitted (byte cap)\n' "$omitted" || return 1
  fi
  printf '%s' "$house_lines" || return 1
  # Answerer-closes hint, printed at exactly the moment an answer gets written:
  # the send that answers a listed decision also closes it, so closure never
  # depends on the busy worker writing a matching resolved line (contract:
  # bin/fm-send.sh header).
  printf "OPEN DECISIONS: close one by answering it: bin/fm-send.sh <task> --resolve-key <key> '<answer>'\n" || return 1
}

# Print the RECORD DIVERGENCE section: every captain call whose two records
# contradict each other - the status log says a key was resolved outright while
# the task held for the captain is still open. Nothing here closes anything; the
# section exists because posting the resolution alone reads as complete on the
# status side, so the durable record can keep saying the captain owes an answer
# with no warning at all. bin/fm-captain-hold.sh's `diverged` owns which pairs
# count and why; this prints what it reports.
#
# Bounded and silent like OPEN DECISIONS above: nothing prints when the two
# records agree, which is the common case. If the native queue is unavailable, the
# guard cannot read the structured record and stays silent. A guard failure
# never changes the drain's exit status - a supervision turn must still present
# its wakes when the backlog tool is having a bad day.
print_record_divergence_section() {
  local diverged task origin key title line shown=0 omitted=0 bound
  local output='' used=0 bytes item_bytes=220 global_bytes=2000

  # A non-positive bound is not a bound (bin/fm-timeout-lib.sh), so a bad
  # override falls back to the default rather than disabling the deadline.
  bound=${FM_DIVERGENCE_TIMEOUT:-20}
  case "$bound" in ''|*[!0-9]*|0) bound=20 ;; esac

  # Bounded, because this runs at the top of every supervision turn: a backlog
  # tool having a bad day must cost the drain a few seconds at worst, never the
  # presentation of the wakes it exists to deliver.
  diverged=$(fm_run_timed "$bound" "$SCRIPT_DIR/fm-captain-hold.sh" diverged 2>/dev/null) || return 0
  [ -n "$diverged" ] || return 0

  while IFS=$(printf '\t') read -r task origin key title; do
    [ -n "$task" ] || continue
    line="$task [key=$key] reads resolved in $origin's status log but is still held for the captain"
    [ -z "$title" ] || line="$line: $title"
    fm_cap_line_var "$line" $((item_bytes - 1))
    line=$FM_LINE_CAP_LINE
    bytes=$(( ${#line} + 1 ))
    if [ $((used + bytes)) -gt "$global_bytes" ]; then
      omitted=$((omitted + 1))
      continue
    fi
    output="$output$line
"
    used=$((used + bytes))
    shown=$((shown + 1))
  done <<EOF
$diverged
EOF

  [ "$shown" -gt 0 ] || [ "$omitted" -gt 0 ] || return 0
  printf 'RECORD DIVERGENCE (resolved in the status log, still held in the backlog; nothing was closed):\n' || return 1
  printf '%s' "$output" || return 1
  if [ "$omitted" -gt 0 ]; then
    printf 'RECORD DIVERGENCE: %d more omitted (byte cap)\n' "$omitted" || return 1
  fi
  # Both directions, deliberately. The status resolution is not proof the
  # captain ruled: a call can dissolve, or turn out to have been a question of
  # fact. Reconcile with what actually happened - never by closing on the
  # strength of this line.
  printf 'RECORD DIVERGENCE: reconcile each one - record the captain'"'"'s own words with bin/fm-captain-hold.sh answer <task> --decision-file <path>, or re-open the status decision when that resolution was not the captain'"'"'s word.\n' || return 1
}

print_wake_ack_required() {  # <sequence> <generation>
  printf 'WAKE_ACK_REQUIRED: after handling completes run bin/fm-wake-drain.sh --ack-through %s --recovery-generation %s\n' \
    "$1" "$2" >&2
}

print_status_sections() {
  local snapshot=${1:-} fully_presented=${2:-} acknowledged prepared task endpoint ident
  FM_WAKE_PRESENTED_BACKSTOP_SNAPSHOTS=
  if [ -z "$snapshot" ]; then snapshot=$(status_presentation_snapshot "$STATE") || return 1; fi
  [ -n "$snapshot" ] || return 0
  acknowledged=$(status_acknowledge_presented_snapshot "$STATE" "$snapshot" "$fully_presented") || return 1
  prepared=$(mktemp "$STATE/.status-presentation.prepared.XXXXXX") || return 1
  if ! {
    print_unread_status_section "$snapshot" \
      && print_status_outcome_backstop_section "$snapshot" "$fully_presented" \
      && print_open_decisions_section "$snapshot" \
      && print_record_divergence_section
  } > "$prepared"; then
    rm -f -- "$prepared"
    return 1
  fi
  # Prepare every section before presentation, but do not commit its receipt
  # until the prepared bytes reach stdout. If the consumer closes or fails,
  # leave the receipt behind so the next drain can recover the presentation.
  if ! command cat "$prepared"; then
    rm -f -- "$prepared"
    return 1
  fi
  if ! status_commit_presentation_snapshot "$STATE" "$acknowledged"; then
    rm -f -- "$prepared"
    return 1
  fi
  while IFS=$'\t' read -r task endpoint ident; do
    [ -n "$task" ] || continue
    if printf '%s' "$STATUS_OUTCOME_BACKSTOP_ACKNOWLEDGED" | cut -f1 | grep -Fxq -- "$task"; then
      FM_WAKE_PRESENTED_BACKSTOP_SNAPSHOTS="$FM_WAKE_PRESENTED_BACKSTOP_SNAPSHOTS$task$(printf '\t')$endpoint$(printf '\t')$ident
"
    fi
  done <<< "$snapshot"
  rm -f -- "$prepared"
}

print_status_presentation() {  # [<deduped-raw-rows>]
  local rows=${1:-} lock="$STATE/.status-presentation-lock" snapshot annotation_manifest fully_presented='' rc=0
  local lock_rc holder_pid
  if fm_lock_acquire_wait_bounded "$lock" "$PRESENTATION_LOCK_TIMEOUT"; then
    :
  else
    lock_rc=$?
    if [ "$lock_rc" -eq 124 ]; then
      holder_pid=${FM_LOCK_HELD_PID:-unknown}
      printf 'STATUS PRESENTATION SKIPPED: lock remains held by live pid %s after %ss; retry on the next drain.\n' \
        "$holder_pid" "$PRESENTATION_LOCK_TIMEOUT"
    else
      printf 'wake drain: status presentation lock could not be acquired safely\n' >&2
    fi
    return 1
  fi
  snapshot=$(status_presentation_snapshot "$STATE") || {
    printf 'STATUS PRESENTATION INCOMPLETE: status snapshot could not be read.\n'
    rc=1
  }
  if [ "$rc" -eq 0 ] && [ -n "$rows" ]; then
    fm_wake_print_annotations "$rows" "$snapshot" || rc=1
    if [ "$rc" -eq 0 ]; then
      annotation_manifest=$(fm_wake_annotation_manifest "$rows") || rc=1
      fully_presented=$(printf '%s\n' "$annotation_manifest" | awk -F '\t' '$2 == "direct" { sub(/\.status$/, "", $1); print $1 }') || rc=1
    fi
  fi
  if [ "$rc" -eq 0 ] && [ -n "$snapshot" ]; then print_status_sections "$snapshot" "$fully_presented" || rc=1; fi
  if [ "$rc" -eq 0 ] && { [ -n "$rows" ] || [ "$RECOVERY_ACK_REQUIRED" = true ]; }; then
    commit_status_wake_snapshots "$rows" || rc=1
  fi
  fm_lock_release "$lock"
  return "$rc"
}

# shellcheck disable=SC2317,SC2329 # Invoked by trap handlers below.
cleanup() {
  local status=$?
  [ -z "$DRAIN_TMP" ] || rm -f -- "$DRAIN_TMP" 2>/dev/null || true
  if [ "$DRAIN_LOCK_HELD" = true ]; then
    fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  fi
  exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -n "$ACK_THROUGH" ]; then
  fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK" || exit 1
elif fm_lock_acquire_wait_bounded "$FM_WAKE_QUEUE_LOCK" "$PRESENTATION_LOCK_TIMEOUT"; then
  :
else
  lock_rc=$?
  if [ "$lock_rc" -eq 124 ]; then
    printf 'WAKE DRAIN SKIPPED: queue lock remains held by live pid %s after %ss; retry on the next drain.\n' \
      "${FM_LOCK_HELD_PID:-unknown}" "$PRESENTATION_LOCK_TIMEOUT"
    exit 0
  fi
  printf 'wake drain: queue lock could not be acquired safely\n' >&2
  exit 1
fi
DRAIN_LOCK_HELD=true
rotate_scratch_locked
retire_unconsumable_rows_locked
retire_handled_procevent_rows_locked

if [ -n "$ACK_THROUGH" ]; then
  PRESENTED_MAX=$(presented_max_row "$PRESENTED_ROWS_FILE") || exit 1
  ACK_FINGERPRINTS=$(inactive_outcome_fingerprints "$ACK_THROUGH" 'inactive-outcome:') || exit 1
  ACK_NOTICE_FINGERPRINTS=$(inactive_outcome_fingerprints "$ACK_THROUGH" 'inactive-reconcile:') || exit 1
  ACK_STATUS_SEQUENCES=$(awk -F '\t' -v cutoff="$ACK_THROUGH" '
    NF >= 5 && $2 ~ /^[0-9]+$/ && $2 <= cutoff { print $2 }
  ' "$FM_WAKE_QUEUE") || exit 1
  if [ "$ACK_THROUGH" = 0 ]; then
    fm_recovery_marker_snapshot "$RECOVERY_MARKER" || exit 1
    case "$FM_RECOVERY_MARKER_TOKEN" in
      pending:*:"$ACK_GENERATION"|announced:*:"$ACK_GENERATION")
        ACK_STATUS_SEQUENCES="recovery:$ACK_GENERATION"
        ;;
    esac
  fi
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  DRAIN_LOCK_HELD=false
  if ! acknowledge_status_wake_snapshots "$ACK_STATUS_SEQUENCES" \
    || ! acknowledge_inactive_outcomes acknowledge "$ACK_FINGERPRINTS" \
    || ! acknowledge_inactive_outcomes acknowledge-notice "$ACK_NOTICE_FINGERPRINTS"; then
    echo "wake drain: inactive outcome receipt could not be recorded safely" >&2
    exit 1
  fi
  fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK" || exit 1
  DRAIN_LOCK_HELD=true
  DRAIN_TMP=$(mktemp "$STATE/.wake-queue.ack.XXXXXX") || exit 1
  chmod 0600 "$DRAIN_TMP" || exit 1
  awk -F '\t' -v cutoff="$ACK_THROUGH" '
    NF < 5 || $2 !~ /^[0-9]+$/ || $2 > cutoff { print }
  ' "$FM_WAKE_QUEUE" > "$DRAIN_TMP" || exit 1
  ACK_REMOVED=$(( $(awk 'END { print NR }' "$FM_WAKE_QUEUE") - $(awk 'END { print NR }' "$DRAIN_TMP") ))
  if [ ! -s "$DRAIN_TMP" ]; then
    fm_recovery_marker_ack "$RECOVERY_MARKER" "$ACK_GENERATION"
    RECOVERY_ACK_STATUS=$?
    case "$RECOVERY_ACK_STATUS" in
      0) ;;
      3) RECOVERY_ACK_MOVED=true ;;
      *)
        echo "wake drain: recovery episode could not be retired safely; re-run bin/fm-wake-drain.sh and use the new WAKE_ACK_REQUIRED command" >&2
        exit 1
        ;;
    esac
  else
    fm_recovery_marker_snapshot "$RECOVERY_MARKER" || exit 1
    RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN
    if [ "${RECOVERY_MARKER_TOKEN##*:}" != "$ACK_GENERATION" ]; then
      RECOVERY_ACK_MOVED=true
    fi
  fi
  if ! _fm_atomic_replace "$DRAIN_TMP" "$FM_WAKE_QUEUE"; then
    echo "wake drain: acknowledged wakes could not be consumed safely" >&2
    exit 1
  fi
  DRAIN_TMP=
  consume_presented_rows_locked "$ACK_THROUGH" || exit 1
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  DRAIN_LOCK_HELD=false
  if [ "$ACK_REMOVED" -eq 0 ] && [ "$PRESENTED_MAX" -gt "$ACK_THROUGH" ]; then
    # Nothing at or below the cutoff was consumed, while a presented row above
    # it is still waiting: the caller acknowledged an earlier wake, not the one
    # it is handling. Say so, and name the exact command for the current wake,
    # so the remedy is never "drain again" (which re-presents the same row and
    # invites the same stale acknowledgement). The generation is the marker's
    # current one; only a retired marker cannot be named because the next drain
    # opens a fresh generation for it.
    case "$RECOVERY_MARKER_TOKEN" in
      pending:*|announced:*)
        printf 'wake drain: nothing was acknowledged through %s (none of your presented wake rows is at or below it); the current wake is row %s: run bin/fm-wake-drain.sh --ack-through %s --recovery-generation %s after handling it\n' \
          "$ACK_THROUGH" "$PRESENTED_MAX" "$PRESENTED_MAX" "${RECOVERY_MARKER_TOKEN##*:}" >&2
        ;;
      *)
        printf 'wake drain: nothing was acknowledged through %s (none of your presented wake rows is at or below it); the current wake is row %s: re-run bin/fm-wake-drain.sh and use the WAKE_ACK_REQUIRED command it prints\n' \
          "$ACK_THROUGH" "$PRESENTED_MAX" >&2
        ;;
    esac
  elif [ "$RECOVERY_ACK_MOVED" = true ]; then
    printf 'wake drain: acknowledged wakes through %s (%s row(s) consumed), but a newer recovery episode is pending; re-run bin/fm-wake-drain.sh and use the new WAKE_ACK_REQUIRED command\n' \
      "$ACK_THROUGH" "$ACK_REMOVED" >&2
  fi
  exit 0
fi

if [ ! -s "$FM_WAKE_QUEUE" ]; then
  : > "$FM_WAKE_QUEUE"
  rm -f -- "$PRESENTED_ROWS_FILE"
  fm_recovery_marker_snapshot "$RECOVERY_MARKER" || true
  RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN
  case "$RECOVERY_MARKER_TOKEN" in
    pending:downtime:*|announced:downtime:*)
      fm_recovery_marker_begin_handling "$RECOVERY_MARKER" || {
        echo "wake drain: decision recovery could not begin handling safely" >&2
        exit 1
      }
      RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN
      RECOVERY_ACK_REQUIRED=true
      ;;
    pending:handling:*|announced:handling:*) RECOVERY_ACK_REQUIRED=true ;;
  esac
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  DRAIN_LOCK_HELD=false
  (print_status_presentation) || true
  if [ "$RECOVERY_ACK_REQUIRED" = true ]; then
    print_wake_ack_required 0 "${RECOVERY_MARKER_TOKEN##*:}"
  fi
  assert_watcher_liveness
  exit 0
fi

record_presented_rows_locked || exit 1

fm_recovery_marker_snapshot "$RECOVERY_MARKER" || true
RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN
if [ -z "$RECOVERY_MARKER_TOKEN" ]; then
  if [ -e "$RECOVERY_MARKER" ] || [ -L "$RECOVERY_MARKER" ]; then
    echo "wake drain: durable wakes have invalid recovery state" >&2
    exit 1
  fi
  fm_recovery_marker_publish "$RECOVERY_MARKER" downtime || {
    echo "wake drain: legacy durable wakes could not be adopted safely" >&2
    exit 1
  }
elif [ "${RECOVERY_MARKER_TOKEN%%:*}" = acked ]; then
  fm_recovery_marker_publish "$RECOVERY_MARKER" downtime || {
    echo "wake drain: durable wakes could not enter a fresh recovery generation" >&2
    exit 1
  }
fi
fm_recovery_marker_begin_handling "$RECOVERY_MARKER" || {
  echo "wake drain: durable wakes could not begin handling safely" >&2
  exit 1
}
RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN

RAW_ROWS=$(fm_wake_print_deduped "$FM_WAKE_QUEUE") || exit "$?"
ACK_THROUGH=$(printf '%s\n' "$RAW_ROWS" | awk -F '\t' '$2 ~ /^[0-9]+$/ && $2 > max { max=$2 } END { print max + 0 }') || exit 1
case "${FM_WAKE_DRAIN_TEST_DELAY_BEFORE_COMMIT:-0}" in
  0) ;;
  ''|*[!0-9]*) ;;
  *) sleep "$FM_WAKE_DRAIN_TEST_DELAY_BEFORE_COMMIT" ;;
esac
if [ -n "$RAW_ROWS" ]; then
  print_rows "$RAW_ROWS" || exit "$?"
fi
fm_recovery_marker_snapshot "$RECOVERY_MARKER" || exit 1
RECOVERY_MARKER_TOKEN=$FM_RECOVERY_MARKER_TOKEN
case "$RECOVERY_MARKER_TOKEN" in
  pending:*|announced:*|acked:*) ;;
  *) echo "wake drain: durable wakes have no recovery generation" >&2; exit 1 ;;
esac
fm_lock_release "$FM_WAKE_QUEUE_LOCK"
DRAIN_LOCK_HELD=false
# The ack below consumes rows, but only `handled` stops reconcile republishing a
# captured result. Stranded and launch-failed procevent keys have no result.
printf '%s\n' "$RAW_ROWS" | awk -F '\t' '$4 ~ /^procevent:[^:]+:[0-9]+$/ {
  split($4, key, ":")
  printf "PROCEVENT_HANDLED_REQUIRED: after fully handling this result, and before the acknowledgement below, run bin/fm-procevent.sh handled %s %s\n", key[2], key[3]
}' >&2

(print_status_presentation "$RAW_ROWS") || true
print_wake_ack_required "$ACK_THROUGH" "${RECOVERY_MARKER_TOKEN##*:}"
assert_watcher_liveness
exit 0
