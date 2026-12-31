#!/usr/bin/env bash
set -eu

script_dir=$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
browser=(/usr/bin/env -i HOME="$HOME" PATH="$PATH"
  AGENT_BROWSER_SOCKET_DIR="$HOME/.agent-browser" AGENT_BROWSER_NAMESPACE=firstmate
  agent-browser --config "$script_dir/fm-browser.json")
session=$("${browser[@]}" --json false session id --scope worktree --prefix task)
case "$session" in
  task-?*) exec "${browser[@]}" --session "$session" "$@" ;;
  *) echo 'error: agent-browser did not return a worktree session name' >&2; exit 1 ;;
esac
