#!/usr/bin/env bash
# Shared plain-checkout predicate for tracked hooks that must act only in a
# genuine firstmate primary home.
# This file is sourced by hook entrypoints and has no side effects on source.
# fm_primary_root_matches is split out so a caller can confirm primary-home
# identity before its gitignored state dir exists, such as to create it.

# Return 0 when $1 is a genuine primary root, regardless of whether its state
# dir exists yet. A worker can inherit its supervisor's split-home environment,
# so its task marker takes precedence over the root. Only a plain checkout is
# primary, never a linked task worktree.
fm_primary_root_matches() {
  local root=$1 git_dir git_common_dir
  [ -z "${FM_TASK_ID:-}" ] || return 1
  git_dir=$(git -C "$root" rev-parse --git-dir 2>/dev/null) || return 1
  git_common_dir=$(git -C "$root" rev-parse --git-common-dir 2>/dev/null) || return 1
  [ "$git_dir" = "$git_common_dir" ] || return 1
  [ -f "$root/AGENTS.md" ] || return 1
  [ -d "$root/bin" ] || return 1
}

# Return 0 when $1 is a genuine primary root whose effective state dir $2
# already exists.
fm_primary_scope_matches() {
  local root=$1 state=$2
  fm_primary_root_matches "$root" && [ -d "$state" ]
}
