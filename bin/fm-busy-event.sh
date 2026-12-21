#!/usr/bin/env bash
# fm-busy-event.sh - the ONLY writer of the semantic busy-state contract
# owned by bin/fm-busy-lib.sh (record format, gen binding, and classification
# live there; this script owns mutation mechanics only).
#
# Subcommands:
#
#   arm <state-dir> <id> [--state busy|idle|unknown] [--source S] [--event E]
#       Mint a fresh incarnation gen token, write the gen sidecar, and seed
#       the record at seq=1 (default: busy, source fm-spawn, event
#       launch-brief - the launch prompt IS a submitted turn). Prints the
#       minted gen on stdout so the caller can embed it into adapter wiring.
#       Arming again replaces the previous incarnation: late events carrying
#       the old gen are rejected as stale from then on.
#
#   apply <state-dir> <id> <busy|idle|unknown> (--gen G | --current-gen)
#         --source S --event E [--notify-turn-end]
#       Append one lifecycle event: validate the gen against the armed
#       sidecar, advance seq under the lock, atomically replace the record.
#       Adapter wiring passes the exact --gen embedded at arm time, so a
#       hook that outlives its incarnation fails closed here. The legacy
#       Claude fm-send --key Escape path (fm-interrupt) and firstmate recovery
#       paths (fm-recovery) may pass --current-gen to bind to the incarnation
#       armed right now.
#       For an idle Claude Stop event, --notify-turn-end publishes
#       claude-stop:<busy-gen>:<seq> after the idle record under the same lock.
#
#   notify <state-dir> <id> --gen G
#       Publish a turn-end notification without changing busy state.
#       Pi and Oh My Pi supply the armed busy generation; Codex supplies
#       spawn_gen from task metadata. The writer checks it under the lock
#       before replacing the marker so the watcher can attribute the turn.
#
#   progress <state-dir> <id> --gen G
#       Refresh state/<id>.progress for observed native-harness activity under
#       the incarnation lock. This neither changes busy state nor emits a
#       turn-ended notification. Arm and retire clear the marker, and an old
#       incarnation can never refresh its replacement's progress.
#
#   retire <state-dir> <id> (--gen G | --current-gen)
#       Remove one incarnation's sidecar and record while holding the same
#       writer lock used by arm and apply. An exact gen prevents teardown for
#       an old task from retiring a newly armed incarnation. A missing sidecar
#       is already retired, so any orphan record is removed idempotently.
#
# Exit codes: 0 applied; 1 refused (stale gen, unarmed task, lock timeout,
# invalid input); 2 usage. Adapter hook command lines append `|| true` so a
# refusal never breaks the harness's own lifecycle.
set -u

usage() {
  cat >&2 <<'EOF'
usage:
  fm-busy-event.sh arm <state-dir> <id> [--state busy|idle|unknown] [--source S] [--event E]
  fm-busy-event.sh apply <state-dir> <id> <busy|idle|unknown> (--gen G | --current-gen) --source S --event E [--notify-turn-end]
  fm-busy-event.sh notify <state-dir> <id> --gen G
  fm-busy-event.sh progress <state-dir> <id> --gen G
  fm-busy-event.sh retire <state-dir> <id> (--gen G | --current-gen)
See the header comment for the full contract.
EOF
  exit 2
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"

CMD=${1:-}
case "$CMD" in
  arm|apply|notify|progress|retire) shift ;;
  *) usage ;;
esac

STATE=${1:-}
ID=${2:-}
[ -n "$STATE" ] && [ -n "$ID" ] || usage
shift 2
case "$ID" in *[!A-Za-z0-9._-]*) echo "error: invalid task id" >&2; exit 1 ;; esac
[ -d "$STATE" ] || { echo "error: state dir not found: $STATE" >&2; exit 1; }

NEW_STATE=
GEN=
USE_CURRENT_GEN=0
SOURCE=
EVENT=
STARTED=0
JOBS=-1
NOTIFY_TURN_END=0
if [ "$CMD" = apply ]; then
  NEW_STATE=${1:-}
  case "$NEW_STATE" in busy|idle|unknown) shift ;; *) usage ;; esac
elif [ "$CMD" = arm ]; then
  NEW_STATE=busy
  SOURCE=fm-spawn
  EVENT=launch-brief
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --state) NEW_STATE=${2:-}; shift 2 || usage ;;
    --gen) GEN=${2:-}; shift 2 || usage ;;
    --current-gen) USE_CURRENT_GEN=1; shift ;;
    --source) SOURCE=${2:-}; shift 2 || usage ;;
    --event) EVENT=${2:-}; shift 2 || usage ;;
    --notify-turn-end) NOTIFY_TURN_END=1; shift ;;
    *) usage ;;
  esac
done
if [ "$CMD" = apply ] || [ "$CMD" = arm ]; then
  case "$NEW_STATE" in busy|idle|unknown) : ;; *) usage ;; esac
  fm_busy_token_valid "$SOURCE" || { echo "error: invalid --source" >&2; exit 1; }
  fm_busy_token_valid "$EVENT" || { echo "error: invalid --event" >&2; exit 1; }
fi

case "$CMD" in progress|notify) [ "$USE_CURRENT_GEN" = 0 ] || usage ;; esac
if [ "$CMD" = notify ]; then
  [[ "$GEN" =~ ^[gs][0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
fi
if [ "$NOTIFY_TURN_END" -eq 1 ]; then
  [ "$CMD:$NEW_STATE:$SOURCE:$EVENT" = apply:idle:claude-hook:stop ] || usage
fi

if [ "$CMD:$NEW_STATE:$SOURCE:$EVENT" = apply:busy:claude-hook:user-prompt-submit ]; then
  # shellcheck source=bin/fm-agent-process-lib.sh
  . "$SCRIPT_DIR/fm-agent-process-lib.sh"
  JOBS=$(fm_agent_process_claude_hook_baseline "$$") || JOBS=-1
fi

REC=$(fm_busy_record_path "$STATE" "$ID")
GEN_FILE=$(fm_busy_gen_path "$STATE" "$ID")
LOCK="$REC.lock"

# Portable mtime in epoch seconds. macOS (BSD) stat uses `-f <fmt>`; Linux (GNU)
# stat uses `-c <fmt>`. Do NOT collapse this into `stat -f <fmt> ... || stat -c
# <fmt> ...`: on GNU `-f` is *filesystem* stat, so it reads the format string as
# a path, reports that on stderr, prints a partial filesystem dump ("  File:
# ...") on stdout, and still exits 0 - the fallback never runs and the caller
# gets a non-numeric token. Detect the platform once and pick the right form,
# exactly as bin/fm-watch.sh does.
if [ "$(uname)" = Darwin ]; then
  lock_mtime() { /usr/bin/stat -f %m "$1" 2>/dev/null; }
else
  lock_mtime() { stat -c %Y "$1" 2>/dev/null; }
fi

# Serialize writers. The lock protects seq advancement and the sidecar/record
# pair; a holder that died mid-write is broken after FM_BUSY_LOCK_STALE_SECS.
lock_acquire() {
  local tries=0 now mtime age
  while ! mkdir "$LOCK" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -ge 40 ]; then
      now=$(date +%s)
      mtime=$(lock_mtime "$LOCK" || true)
      # Anything unreadable or non-numeric reads as "just created", so an
      # unforeseen stat surprise degrades to a lock-timeout refusal instead of
      # aborting the writer - and its caller, fm-teardown.sh - under `set -u`.
      case "$mtime" in ''|*[!0-9]*) mtime=$now ;; esac
      age=$((now - mtime))
      if [ "$age" -ge "${FM_BUSY_LOCK_STALE_SECS:-5}" ]; then
        rmdir "$LOCK" 2>/dev/null || rm -rf "$LOCK" 2>/dev/null || true
        mkdir "$LOCK" 2>/dev/null && break
      fi
      echo "error: busy-state lock timeout for $ID" >&2
      return 1
    fi
    sleep 0.05
  done
  return 0
}
lock_release() { rmdir "$LOCK" 2>/dev/null || true; }

write_record() {  # <gen> <seq>
  local tmp now
  tmp="$REC.tmp.$$"
  # shellcheck disable=SC2119 # No path selects the current clock.
  now=$(fm_busy_time_us) || return 1
  if [ "$NEW_STATE" = busy ]; then
    STARTED=$now
  fi
  printf 'v1 gen=%s seq=%s state=%s source=%s event=%s ts=%d.%06d started=%d.%06d jobs=%s\n' \
    "$1" "$2" "$NEW_STATE" "$SOURCE" "$EVENT" \
    "$((now / 1000000))" "$((now % 1000000))" \
    "$((STARTED / 1000000))" "$((STARTED % 1000000))" "$JOBS" > "$tmp" || return 1
  mv -f "$tmp" "$REC"
}

write_turn_end() {  # <signature>
  local turn_end="$STATE/$ID.turn-ended"
  if printf '%s\n' "$1" > "$turn_end.tmp.$$" &&
    mv -f "$turn_end.tmp.$$" "$turn_end"; then
    return 0
  fi
  rm -f "$turn_end.tmp.$$"
  return 1
}

old_umask=$(umask)
umask 077

if [ "$CMD" = arm ]; then
  GEN="g$(date +%s).$$.$RANDOM"
  lock_acquire || exit 1
  {
    printf '%s\n' "$GEN" > "$GEN_FILE.tmp.$$" && mv -f "$GEN_FILE.tmp.$$" "$GEN_FILE" \
      && write_record "$GEN" 1 && rm -f "$STATE/$ID.progress"
  } || { lock_release; umask "$old_umask"; echo "error: arm failed for $ID" >&2; exit 1; }
  lock_release
  umask "$old_umask"
  printf '%s\n' "$GEN"
  exit 0
fi

# apply / notify / progress / retire
if [ "$USE_CURRENT_GEN" = 1 ] && [ "$CMD" != retire ]; then
  GEN=$(fm_busy_current_gen "$STATE" "$ID") || {
    umask "$old_umask"
    echo "error: no armed busy-state gen for $ID" >&2
    exit 1
  }
fi
if [ "$USE_CURRENT_GEN" != 1 ] || [ "$CMD" != retire ]; then
  fm_busy_token_valid "$GEN" || { umask "$old_umask"; echo "error: invalid --gen" >&2; exit 1; }
fi

lock_acquire || { umask "$old_umask"; exit 1; }
if [ "$CMD" = notify ] && [[ "$GEN" == s* ]]; then
  # shellcheck source=bin/fm-backend.sh
  . "$SCRIPT_DIR/fm-backend.sh"
  CURRENT=$(fm_meta_get "$STATE/$ID.meta" spawn_gen)
else
  CURRENT=$(fm_busy_current_gen "$STATE" "$ID") || {
    if [ "$CMD" = retire ] && [ ! -e "$GEN_FILE" ] && [ ! -L "$GEN_FILE" ]; then
      rm -f "$REC" "$STATE/$ID.progress" || {
        lock_release
        umask "$old_umask"
        echo "error: busy-state retirement failed for $ID" >&2
        exit 1
      }
      lock_release
      umask "$old_umask"
      exit 0
    fi
    lock_release
    umask "$old_umask"
    echo "error: no armed busy-state gen for $ID" >&2
    exit 1
  }
fi
if [ "$CMD" = retire ] && [ "$USE_CURRENT_GEN" = 1 ]; then
  GEN=$CURRENT
fi
if [ "$GEN" != "$CURRENT" ]; then
  lock_release
  umask "$old_umask"
  echo "error: stale busy-state gen for $ID (event rejected)" >&2
  exit 1
fi
if [ "$CMD" = retire ]; then
  rm -f "$GEN_FILE" "$REC" "$STATE/$ID.progress" || {
    lock_release
    umask "$old_umask"
    echo "error: busy-state retirement failed for $ID" >&2
    exit 1
  }
  lock_release
  umask "$old_umask"
  exit 0
fi
if [ "$CMD" = notify ]; then
  write_turn_end "turn-end:$GEN:$$.$RANDOM" || { lock_release; exit 1; }
  lock_release
  exit 0
fi
if [ "$CMD" = progress ]; then
  touch "$STATE/$ID.progress" || { lock_release; umask "$old_umask"; exit 1; }
  lock_release
  umask "$old_umask"
  exit 0
fi
OLD_SEQ=0
if previous=$(fm_busy_record_read "$STATE" "$ID"); then
  read -r old_state old_source _ OLD_SEQ _ old_started old_jobs <<< "$previous"
  if [ "$NEW_STATE:$old_state" = idle:busy ]; then
    case "$old_source:$SOURCE" in
      claude-hook:claude-hook|fm-spawn:claude-hook)
        STARTED=$old_started
        JOBS=$old_jobs ;;
    esac
  fi
else
  if [ -f "$REC" ]; then
    old_line=$(head -n 1 "$REC" 2>/dev/null || true)
    case "$old_line" in
      *" gen=$GEN "*)
        old_seq_field=${old_line##* seq=}
        old_seq_field=${old_seq_field%% *}
        case "$old_seq_field" in ''|*[!0-9]*) ;; *) OLD_SEQ=$old_seq_field ;; esac
        ;;
    esac
  fi
fi
SEQ=$((OLD_SEQ + 1))
write_record "$GEN" "$SEQ" || {
  lock_release
  umask "$old_umask"
  echo "error: record write failed for $ID" >&2
  exit 1
}
if [ "$NOTIFY_TURN_END" -eq 1 ]; then
  write_turn_end "claude-stop:$GEN:$SEQ" || { lock_release; exit 1; }
fi
lock_release
umask "$old_umask"
exit 0
