#!/usr/bin/env bash
# Read-only historical parent-channel identity helpers.
# Retained so archived outbound status is not mistaken for ordinary task work.
# This library publishes no messages and starts no supervisor agents.

# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ID=
# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ROUTE=
# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_PARENT_ROUTE=
# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_PARENT_HOME=

# Parse a retained historical parent binding (.fm-secondmate-parent).
# The fm-secondmate-parent.v1 record contains exactly one schema and route.
# A local route contains exactly one absolute parent_home and no parent_host.
# A remote route contains no parent_home and may carry a diagnostic parent_host.
# Unknown fields are ignored.
# Duplicate schema or route fields, a malformed local binding, an unsupported
# route or schema, a NUL-bearing record, and a symlinked record fail closed.
# Sets FM_PARENT_CHANNEL_PARENT_ROUTE and, for a local route,
# FM_PARENT_CHANNEL_PARENT_HOME.
fm_parent_channel_record_parse() {  # <file>
  local file=$1 line schema='' route='' parent_home=''
  local schema_count=0 route_count=0 parent_home_count=0 parent_host_count=0

  FM_PARENT_CHANNEL_PARENT_ROUTE=
  FM_PARENT_CHANNEL_PARENT_HOME=

  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  # bash's read drops NUL bytes inconsistently across versions, so a
  # NUL-bearing record is rejected before any field parsing.
  [ "$(wc -c < "$file")" -eq "$(LC_ALL=C tr -d '\0' < "$file" | wc -c)" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      schema=*) schema_count=$((schema_count + 1)); schema=${line#schema=} ;;
      route=*) route_count=$((route_count + 1)); route=${line#route=} ;;
      parent_home=*) parent_home_count=$((parent_home_count + 1)); parent_home=${line#parent_home=} ;;
      parent_host=*) parent_host_count=$((parent_host_count + 1)) ;;
    esac
  done < "$file"

  [ "$schema_count" -eq 1 ] || return 1
  [ "$route_count" -eq 1 ] || return 1
  [ "$schema" = fm-secondmate-parent.v1 ] || return 1
  case "$route" in
    local)
      [ "$parent_home_count" -eq 1 ] || return 1
      [ "$parent_host_count" -eq 0 ] || return 1
      case "$parent_home" in /*) ;; *) return 1 ;; esac
      FM_PARENT_CHANNEL_PARENT_HOME=$parent_home
      ;;
    remote)
      [ "$parent_home_count" -eq 0 ] || return 1
      ;;
    *) return 1 ;;
  esac
  FM_PARENT_CHANNEL_PARENT_ROUTE=$route
}

# A mate id is used as a file-name component in the parent home, so it is
# accepted only when it is path-safe: no empty value, leading dot, slash, or
# character outside [A-Za-z0-9._-].
_fm_parent_channel_id_valid() {  # <id>
  local id=${1-}
  local LC_ALL=C
  case "$id" in
    ''|.*|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
}

# The secondmate identity of <home>, printed, or non-zero for a main home (1)
# or an unusable identity marker (2).
fm_parent_channel_home_id() {  # <home>
  local home=$1 marker id
  marker="$home/.fm-secondmate-home"
  if [ ! -e "$marker" ] && [ ! -L "$marker" ]; then
    return 1
  fi
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 2
  [ "$(wc -c < "$marker")" -eq "$(LC_ALL=C tr -d '\0' < "$marker" | wc -c)" ] || return 2
  id=$(cat "$marker" 2>/dev/null) || return 2
  _fm_parent_channel_id_valid "$id" || return 2
  printf '%s\n' "$id"
}

# Resolve the channel destination for <home> whose state dir is <state>.
# Prints the destination path and sets FM_PARENT_CHANNEL_ID and
# FM_PARENT_CHANNEL_ROUTE. Returns 1 for a main home, 2 for an unusable
# marker, 3 for a missing or unreadable parent binding.
fm_parent_channel_destination() {  # <home> <state>
  local home=$1 state=$2 id rc=0
  FM_PARENT_CHANNEL_ID=
  FM_PARENT_CHANNEL_ROUTE=
  id=$(fm_parent_channel_home_id "$home") || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  fm_parent_channel_record_parse "$home/.fm-secondmate-parent" || return 3
  case "$FM_PARENT_CHANNEL_PARENT_ROUTE" in
    local)
      [ -n "$FM_PARENT_CHANNEL_PARENT_HOME" ] || return 3
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=local
      printf '%s/state/%s.status\n' "$FM_PARENT_CHANNEL_PARENT_HOME" "$id"
      ;;
    remote)
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=remote
      printf '%s/parent-replies.status\n' "$state"
      ;;
    *) return 3 ;;
  esac
}

# The outbound parent-channel status path that lives INSIDE <state>, printed,
# when <home> is a remote mate; non-zero for a main home, a local mate, or an
# unusable identity or binding. Only the remote route resolves the channel into
# the mate's own state dir, so parent-replies.status there is the mate's parent
# channel rather than a self-home task status file: a home's own status scans
# and decision folds exclude exactly this resolved path (the same special case
# fm-pending-reply-lib.sh's wrong-home detection applies). A local mate's
# channel lives in the parent home's state/<id>.status, which the parent's
# scans must keep classifying, so only the remote route resolves here.
fm_parent_channel_outbound_status() {  # <home> <state>
  local home=$1 state=$2 destination rc=0
  destination=$(fm_parent_channel_destination "$home" "$state") || rc=$?
  [ "$rc" -eq 0 ] || return 1
  # The substitution above ran the resolver in a subshell, so its route global
  # died with it; resolve once more in this shell (stdout discarded, the same
  # shape fm-pending-reply-lib.sh's wrong-home detection uses) so the route
  # check reads the resolver's own verdict rather than re-deriving it.
  fm_parent_channel_destination "$home" "$state" >/dev/null || return 1
  [ "$FM_PARENT_CHANNEL_ROUTE" = remote ] || return 1
  printf '%s\n' "$destination"
}

# Fold <text> onto one bounded line, so a note copied from a child ledger or a
# hold reason cannot break the channel's line framing.


# Append <line> once, using fm-classify-lib.sh's retry contract. Time-insensitive:
# the caller declaring a new event is the one that stamps it.


# Publish one parent-facing line from <home>. See the return codes above.
