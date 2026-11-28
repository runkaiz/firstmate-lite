#!/usr/bin/env bash
# Usage: fm-sparespeed.sh [--ludicrous] [on|off|status]
# Defaults to status. The preference is a presence flag in the effective
# config directory (FM_CONFIG_OVERRIDE, FM_HOME, FM_ROOT_OVERRIDE, repo root).
set -euo pipefail

usage='Usage: fm-sparespeed.sh [--ludicrous] [on|off|status]'
setting=worker-fast-mode
label='WORKER FAST MODE'
if [ "${1:-}" = --ludicrous ]; then
  setting=worker-ludicrous-mode
  label='LUDICROUS MODE'
  shift
fi
command=${1:-status}
case "$command" in
  -h|--help) printf '%s\n' "$usage"; exit 0 ;;
  on|off|status) [ "$#" -le 1 ] || { echo "$usage" >&2; exit 2; } ;;
  *) echo "$usage" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${FM_CONFIG_OVERRIDE:-${FM_HOME:-${FM_ROOT_OVERRIDE:-${SCRIPT_DIR%/bin}}}/config}"
preference="$CONFIG/$setting"
case "$command" in
  on)
    mkdir -p -- "$CONFIG"
    if [ ! -e "$preference" ]; then
      (set -C; : > "$preference") || [ -e "$preference" ]
    fi
    ;;
  off) rm -f -- "$preference" ;;
esac
if [ -e "$preference" ]; then mode=on; else mode=off; fi
printf '%s: %s\n' "$label" "$mode"
if [ "$setting" = worker-fast-mode ] && [ -e "$CONFIG/worker-ludicrous-mode" ]; then
  printf 'LUDICROUS MODE: on (overrides worker fast mode)\n'
fi
