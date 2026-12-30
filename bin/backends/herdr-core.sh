#!/usr/bin/env bash
# Sourced by fm-backend.sh. All Core operations use the existing local socket.
# The task record owns routing. No label search, shell entry or UI placement.
# shellcheck source=bin/fm-composer-lib.sh
. "$FM_BACKEND_LIB_DIR/fm-composer-lib.sh"
# shellcheck source=bin/fm-transition-lib.sh
. "$FM_BACKEND_LIB_DIR/fm-transition-lib.sh"
# shellcheck source=bin/fm-agent-process-lib.sh
. "$FM_BACKEND_LIB_DIR/fm-agent-process-lib.sh"

fm_hc() {
  local op=$1
  shift
  [ "${FM_STATE_OVERRIDE:-$FM_HOME/state}" = "$FM_HOME/state" ] || return 1
  python3 -I "$FM_BACKEND_LIB_DIR/backends/herdr_core.py" "$op" "$FM_HOME" "$@"
}

fm_hc_preflight() {
  case "$1" in
    claude|codex|agy) ;;
    *) echo "error: $1 has no live-verified Core launch" >&2; return 1 ;;
  esac
  command -v jq >/dev/null && fm_hc probe
}

fm_backend_herdr_core_visible_capture() {
  fm_hc plain "$1" "${2:-}"
}

fm_hc_capture() {
  local cap
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  cap=$(fm_hc plain "$1" "${3:-}") || return 1
  if [ "$2" -gt "$(printf '%s\n' "$cap" | wc -l)" ]; then
    echo 'herdr-core: truncated to visible viewport (no scrollback)' >&2
  fi
  printf '%s\n' "$cap" | tail -n "$2"
}

# A verified agent supplies identity. OSC can veto a prompt or add positive
# activity, but it cannot assert idle. A missing report stays unknown.
fm_hc_screen() {
  local data header
  data=$(fm_hc composer "$1" "${2:-}") || return 1
  header=${data%%$'\n'*}
  IFS=$'\t' read -r HC_AGENT HC_ACTIVITY HC_TURN <<< "$header"
  HC_VIEW=${data#*$'\n'}
  [ -n "$HC_VIEW" ] || return 1
  HC_VERDICT=$(fm_composer_classify_screen $'styled=1\nidentity=1' "$HC_VIEW" "$HC_AGENT"$'\t'"$HC_ACTIVITY")
  if fm_composer_blocking_dialog_noted >/dev/null || fm_composer_blocking_dialog "$HC_VIEW" >/dev/null; then
    HC_VERDICT=unknown
  fi
}

fm_hc_composer() {
  if fm_hc_screen "$@"; then printf '%s' "$HC_VERDICT"; else printf unknown; fi
}

fm_hc_key() {
  local key
  case "$2" in
    Enter|enter) key=enter ;;
    Escape|escape|Esc|esc) key=esc ;;
    C-c|ctrl+c) key=ctrl+c ;;
    C-u|ctrl+u) key=ctrl+u ;;
    *) return 1 ;;
  esac
  if [ "$#" -gt 3 ]; then "${@:4}" || return 4; fi
  fm_hc keys "$1" "${3:-}" "$key"
}

fm_hc_submit() { # target text retries poll settle label [before-type ...]
  local target=$1 text=$2 label=${6:-} initial turn content receipt retry=0 i=0
  fm_hc_screen "$target" "$label" && [ "$HC_VERDICT" = empty ] || {
    printf send-failed
    return 0
  }
  initial=$HC_ACTIVITY
  turn=$HC_TURN
  if [ "$#" -gt 6 ]; then "${@:7}" || return 4; fi
  # A lost reply is uncertain. Never replay the paste.
  if ! receipt=$(printf '%s' "$text" | fm_hc send "$target" "$label"); then
    printf unknown
    return 0
  fi
  while [ "$i" -lt "$3" ] && [ "$i" -lt 20 ]; do
    i=$((i+1))
    sleep "$4"
    if ! fm_hc_screen "$target" "$label" 2>/dev/null; then
      case "$text" in
        /exit|/quit)
          if [ "$(fm_hc state "$target" "$label" 2>/dev/null)" = dead ]; then
            printf empty
            return 0
          fi ;;
      esac
      continue
    fi
    if { [ "$HC_VERDICT" = empty ] && { [ "${FM_HC_INITIAL:-0}" = 0 ] || [ "$receipt" = started ]; }; } ||
       [ "$HC_TURN" -gt "$turn" ] ||
       { [ "$initial" != working ] && [ "$HC_ACTIVITY" = working ]; }; then
      printf empty
      return 0
    fi
    [ "$HC_VERDICT" = pending ] && [ "$retry" = 0 ] || continue
    case "$text" in /*) ;; \$*) [ "$HC_AGENT" = codex ] || continue ;; *) continue ;; esac
    sleep 1.2
    fm_hc_screen "$target" "$label" && [ "$HC_VERDICT" = pending ] &&
      [ "$HC_ACTIVITY" != working ] && [ "$HC_TURN" = "$turn" ] || continue
    content=$(FM_COMPOSER_GHOST_LUMA_MAX=0 fm_composer_extract_selected_content styled=1 "$HC_VIEW") || continue
    [ "$content" = "$text" ] || continue
    retry=1
    fm_hc_key "$target" Enter "$label" || break
    i=0
  done
  printf unknown
}

fm_hc_transition() { # state window
  local state=$1 window=$2 level meta gen marker
  meta=$(fm_backend_meta_for_window "$window" "$state") || return 1
  gen=$(fm_meta_get "$meta" spawn_gen)
  level=$(fm_hc activity "$window" '') || return 1
  marker="$state/.hc-blocked-$(window_key "$window")"
  case "$level" in dead|missing) printf '%s' "$level"; return 3 ;; esac
  rm -f "$state/.dead-reported-$(window_key "$window")"
  case "$(fm_transition_policy "$level")" in
    absorb) rm -f "$marker" ;;
    actionable)
      if [ "$(cat "$marker" 2>/dev/null)" != "$gen" ]; then
        fm_transition_record "${window#*:}" "$gen" '' "$level" ''
        return 0
      fi ;;
  esac
  return 1
}

fm_hc_attention() { # state task category
  local gen tmp
  gen=$(fm_meta_get "$1/$2.meta" spawn_gen)
  [ -n "$gen" ] || return 1
  tmp=$(mktemp "$1/.hc-attention.XXXXXX") || return 1
  printf '%s %s\n' "$gen" "$3" > "$tmp" && mv -f "$tmp" "$1/.hc-attention-$2"
}

fm_hc_deliver_brief() {
  local target=$1 label=$2 harness=$3 message=$4 n=0 verdict pane
  # Core can return unavailable while an animated startup is repainting.
  # Wait out its 10s startup window before the sole initial submission.
  local created
  created=$(fm_meta_get "$(fm_backend_meta_for_window "$target" "$FM_HOME/state")" hc_created_ms)
  case "$created" in ''|*[!0-9]*) return 1 ;; esac
  while [ "$n" -lt 60 ]; do
    if fm_hc_screen "$target" "$label" 2>/dev/null; then
      if [ "$HC_VERDICT" = empty ] && [ "$(date +%s)" -gt "$((created / 1000 + 10))" ]; then
        verdict=$(FM_HC_INITIAL=1 fm_backend_send_text_submit herdr-core "$target" "$message" 10 0.4 0.3 "$label") || return 1
        [ "$verdict" = empty ]
        return
      fi
    elif [ "$harness" = agy ] && [ "$AGY_TRUST_ANSWERED" = 0 ] &&
         pane=$(fm_hc plain "$target" "$label" 2>/dev/null) &&
         agy_pane_shows_trust_dialog "$pane" && grep -Fxq '> Yes, I trust this folder' <<< "$pane"; then
      fm_hc_key "$target" Enter "$label" || return 1
      AGY_TRUST_ANSWERED=1
    fi
    n=$((n+1))
    sleep 0.5
  done
  return 1
}
