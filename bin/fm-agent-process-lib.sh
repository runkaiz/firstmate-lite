#!/usr/bin/env bash
# Backend-neutral harness-process identity.
# Sourced by bin/backends/herdr.sh. This file is sourced by scripts and has no
# side effects on source.
#
# Why one owner: proving an agent is alive means attributing operating-system
# processes - Herdr's `pane process-info` view plus the pane shell's
# descendants - and every liveness signal must agree on what a given process
# name means. The portable process-name regressions under tests/ pin that
# vocabulary; refresh it against the installed harnesses whenever one upgrades.

_FM_AGENT_PROCESS_LIB_DIR=${BASH_SOURCE[0]%/*}
[ "$_FM_AGENT_PROCESS_LIB_DIR" != "${BASH_SOURCE[0]}" ] || _FM_AGENT_PROCESS_LIB_DIR=.
# shellcheck source=bin/fm-session-lock-lib.sh
. "${_FM_AGENT_PROCESS_LIB_DIR:-/}/fm-session-lock-lib.sh"
unset _FM_AGENT_PROCESS_LIB_DIR

# fm_agent_process_classify_name: the single owner of the process-name
# vocabulary shared by every liveness signal - `agent` for a verified harness,
# `shell` for an idle login/interactive shell, `other` for anything else.
# Keeping one classifier means independent name sources (a kernel process
# name, an argv[0], a rendered pane title) can never drift into disagreeing
# about what a given name means.
fm_agent_process_classify_name() {  # <path> [argv0] -> agent|shell|other
  local path=$1 argv0=${2:-} base
  base=${path##*/}
  base=${base#-}
  case "$base" in
    # omp (Oh My Pi) is anchored because its live process name is the bare word
    # `omp` (verified, omp 18.1.11) and a glob would claim unrelated commands
    # such as ompd or comp.
    *claude*|*codex*|pi|pi-launcher|Pi|omp) printf 'agent' ;;
    # Antigravity CLI uses either exact binary name, depending on the
    # installation.
    agy|antigravity) printf 'agent' ;;
    zsh|bash|sh|dash|ash|ksh|mksh|tcsh|csh|fish) printf 'shell' ;;
    *)
      if fm_harness_path_name "$path" >/dev/null || fm_harness_path_name "$argv0" >/dev/null; then
        printf 'agent'
      else
        printf 'other'
      fi
      ;;
  esac
}

# fm_agent_process_classify: one process, from every identity surface a
# backend can hand over, as agent|shell|other. Any single surface naming a
# verified harness carries `agent`, because a false negative is the one outcome
# that launches a duplicate agent onto a live worktree; `shell` needs every
# readable surface to agree the process is a shell; anything else is `other`.
#
#   <name>   the kernel process name (ps comm, or Herdr's process-info .name):
#            on Linux the exec name, on macOS argv[0] truncated to 16 bytes.
#   <argv0>  argv[0] as the process reports it - a bare name or an install
#            path, whichever the launcher used (empty when unknown).
fm_agent_process_classify() {  # <name> <argv0> [args] [pid] -> agent|shell|other
  local name=${1:-} argv0=${2:-} by_name by_argv0
  by_name=$(fm_agent_process_classify_name "$name" "$argv0")
  [ "$by_name" != agent ] || { printf 'agent'; return 0; }
  if [ -n "$argv0" ]; then
    # argv[0] is classified as a path in its own right, so a bare `pi` or a
    # `-zsh` login name reads by basename and an install path by component.
    by_argv0=$(fm_agent_process_classify_name "$argv0" "$argv0")
    [ "$by_argv0" != agent ] || { printf 'agent'; return 0; }
  else
    by_argv0=$by_name
  fi
  if [ "$by_name" = shell ] && [ "$by_argv0" = shell ]; then
    printf 'shell'
  else
    printf 'other'
  fi
}

# fm_agent_process_etime_secs: convert a ps `etime` value ([[dd-]hh:]mm:ss) to
# whole seconds; fail on anything else.
fm_agent_process_etime_secs() {  # <etime>
  local t=$1 d=0 h=0 m=0 s=0 rest
  case "$t" in *-*) d=${t%%-*}; t=${t#*-} ;; esac
  case "$t" in
    *:*:*) h=${t%%:*}; rest=${t#*:}; m=${rest%%:*}; s=${rest#*:} ;;
    *:*) m=${t%%:*}; s=${t#*:} ;;
    *) return 1 ;;
  esac
  for rest in "$d" "$h" "$m" "$s"; do
    case "$rest" in ''|*[!0-9]*) return 1 ;; esac
  done
  printf '%s' $(( 10#$d * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s ))
}

# fm_agent_process_detached_jobs: count the live direct children of
# <agent-pid> that run in a process group other than the agent's own and that
# had already started between <min-age> and <max-age> seconds ago.
# This is a kernel fact, not rendered text: an agent's long-lived helpers (MCP
# servers, its pane foreground group) share its process group, while a job a
# harness detached into its own group or session - Claude Code's
# `run_in_background` Bash shells - does not.
# A foreground tool call is detached the same way, so the count means
# "background work still running" only for an agent whose turn has ended;
# <min-age> lets a caller exclude anything the turn-end itself started.
# Zombies are excluded. Prints the count (0 included) and returns 0; returns 1
# when the process table cannot be read or the agent is not live.
fm_agent_process_detached_jobs() {  # <agent-pid> <min-age-secs> [max-age-secs] [excluded-pid]
  local agent=$1 min_age=$2 max_age=${3:-2147483647} excluded=${4:-} rows agent_pgid pid ppid pgid stat etime age count=0
  case "$agent" in ''|*[!0-9]*) return 1 ;; esac
  case "$min_age" in ''|*[!0-9]*) return 1 ;; esac
  case "$max_age" in ''|*[!0-9]*) return 1 ;; esac
  [ "$max_age" -ge "$min_age" ] || return 1
  rows=$(LC_ALL=C ps -A -o pid= -o ppid= -o pgid= -o stat= -o etime= 2>/dev/null) || return 1
  agent_pgid=$(printf '%s\n' "$rows" | awk -v p="$agent" '$1 == p { print $3; exit }')
  [ -n "$agent_pgid" ] || return 1
  while read -r pid ppid pgid stat etime; do
    [ "$ppid" = "$agent" ] && [ "$pid" != "$excluded" ] || continue
    [ "$pgid" != "$agent_pgid" ] || continue
    case "$stat" in Z*) continue ;; esac
    age=$(fm_agent_process_etime_secs "$etime") || continue
    [ "$age" -ge "$min_age" ] && [ "$age" -le "$max_age" ] || continue
    count=$((count + 1))
  done <<ROWS
$rows
ROWS
  printf '%s' "$count"
}

fm_agent_process_claude_hook_baseline() {  # <hook-pid>
  local parent child
  parent=$1
  while [ "$parent" -gt 1 ]; do
    case "$(LC_ALL=C ps -o comm= -p "$parent" 2>/dev/null)" in
      claude|*/claude)
        fm_agent_process_detached_jobs "$parent" 0 "" "$child"
        return $?
        ;;
    esac
    child=$parent
    parent=$(LC_ALL=C ps -o ppid= -p "$child" 2>/dev/null | tr -d ' ') || return 1
    case "$parent" in ''|*[!0-9]*) return 1 ;; esac
  done
  return 1
}
