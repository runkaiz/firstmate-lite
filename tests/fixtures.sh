#!/usr/bin/env bash
# tests/fixtures.sh - shared fake-toolchain and spawn-world builders.
#
# Source this from a test file:
#   # shellcheck source=tests/fixtures.sh
#   . "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
#
# Generic reporters, temp roots, git fixtures, and fail/pass/fm_test_cleanup
# come from tests/lib.sh, pulled in below. This file owns the shared fake
# no-mistakes, gh, gh-axi, herdr, ssh, and spawn-world helpers. Wake-queue mocks
# stay in wake-helpers.sh.
#
# FM_TEST_NO_MISTAKES_VERSION is the single default version for the shared fake
# no-mistakes banner. Override a single case with FM_FAKE_NO_MISTAKES_VERSION
# rather than editing a stub body.

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [ -n "${FM_TEST_FIXTURES_SOURCED:-}" ]; then
  return 0
fi
FM_TEST_FIXTURES_SOURCED=1

# Production floor lives in bin/fm-bootstrap.sh (NO_MISTAKES_MIN). Keep this
# equal to that floor so a bump is one constant here plus that production pin.
export FM_TEST_NO_MISTAKES_VERSION=1.46.0
export FM_TEST_NO_MISTAKES_FAKE_VERSION="no-mistakes version v${FM_TEST_NO_MISTAKES_VERSION} (fake)"
export FM_TEST_NO_MISTAKES_FAKE_VERSION_TS="${FM_TEST_NO_MISTAKES_FAKE_VERSION} 2026-06-27T00:02:18Z"
export FM_TEST_GH_AXI_VERSION=0.1.29

# --- fake no-mistakes -------------------------------------------------------

# fm_test_fake_no_mistakes <fakebin>
# Drops a no-mistakes stub that answers --version with
# FM_TEST_NO_MISTAKES_FAKE_VERSION (or FM_FAKE_NO_MISTAKES_VERSION when set)
# and exits 0 for every other invocation.
fm_test_fake_no_mistakes() {
  local fakebin=$1
  cat > "$fakebin/no-mistakes" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\\n' "\${FM_FAKE_NO_MISTAKES_VERSION:-$FM_TEST_NO_MISTAKES_FAKE_VERSION}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/no-mistakes"
}

# --- fake gh / gh-axi -------------------------------------------------------

# fm_test_fake_gh <fakebin>
# Authenticates (`gh auth status` exits 0) and otherwise exits 0.
fm_test_fake_gh() {
  local fakebin=$1
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = auth ] && [ "${2:-}" = status ]; then
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh"
}

# fm_test_fake_gh_axi <fakebin>
# Answers --version with FM_FAKE_GH_AXI_VERSION or FM_TEST_GH_AXI_VERSION.
fm_test_fake_gh_axi() {
  local fakebin=$1
  fm_fake_version_tool "$fakebin" gh-axi FM_FAKE_GH_AXI_VERSION "$FM_TEST_GH_AXI_VERSION"
}

# --- fake herdr / ssh / sleep -----------------------------------------------

# fm_test_fake_herdr <fakebin>
# A stateful fake `herdr` for spawn, send, and control worlds. State lives in
# <fakebin>/.herdr-state.json (jq-mutated), so calls made by separate processes
# see one consistent session. Modeled: status/session list (one running,
# compatible server), workspace list/create, tab list/create/get/close/focus,
# pane list/get/close/run/send-text/send-keys/read/process-info, agent get.
# A pane's cwd starts at its --cwd and follows a `cd '<path>'` line sent to it;
# FM_FAKE_PANE_PATH overrides the reported foreground cwd. A shell-readiness
# probe line is executed so its acknowledgement file appears. Env knobs:
#   FM_FAKE_HERDR_LOG        every invocation, one unit-separated line
#   FM_FAKE_LAUNCH_LOG       each `pane send-text` payload (a short `. '<file>'`
#                            source line is logged as the staged file's text)
#   FM_FAKE_PANE_LOG         each `pane run` line (the pre-launch pane exports)
#   FM_SEND_LOG              each `pane send-text` payload, verbatim, no newline
#   FM_FAKE_PANE_RUNNER      shell that runs a `. '<file>'` line sent to a pane
#   FM_FAKE_HERDR_SEND_FAIL=1  send-text and send-keys exit 1
#   FM_FAKE_HERDR_SCREEN     file whose contents `pane read` returns
#   FM_FAKE_HERDR_AGENT_STATUS  agent_status `agent get` reports for a pane
#                            with no modeled agent (unset: agent_not_found)
#   FM_FAKE_HERDR_PANE_GONE=1   pane get/read/process-info report pane_not_found
#   FM_FAKE_HERDR_SEND_KEY_FAIL=<key>  pane send-keys of that one key fails
#   FM_FAKE_HERDR_LAUNCH_AGENT=1  model the agent lifecycle: a typed staged
#                            launch starts an idle agent named
#                            FM_FAKE_HERDR_AGENT_NAME (default codex) in the
#                            pane, and a typed /exit or /quit ends it
#   FM_FAKE_HERDR_FOREGROUND  foreground process name process-info reports
#                            (default: the pane's modeled foreground, else its
#                            modeled agent, else claude
#                            when an agent status is set, else bash, an idle
#                            shell)
# A pane's modeled agent, status, and screen file (fm_test_fake_herdr_pane and
# fm_test_fake_herdr_pane_set) win over the global knobs for that pane.
# An executable <fakebin>/.herdr-hook runs first with the same arguments; a
# nonzero exit fails that call, so a suite can observe or break one operation,
# and exit 200 reports the call answered by the hook itself.
fm_test_fake_herdr() {
  local fakebin=$1
  printf '{"next":1,"workspaces":[],"tabs":[]}\n' > "$fakebin/.herdr-state.json"
  cat > "$fakebin/herdr" <<'SH'
#!/usr/bin/env bash
set -u
STATE="${0%/*}/.herdr-state.json"
if [ -n "${FM_FAKE_HERDR_LOG:-}" ]; then
  { printf 'herdr'; for a in "$@"; do printf '\x1f%s' "$a"; done; printf '\n'; } >> "$FM_FAKE_HERDR_LOG"
fi
# A suite-installed hook sees every call first; a nonzero exit fails the call,
# and exit 200 means the hook answered the call itself.
if [ -x "${0%/*}/.herdr-hook" ]; then
  hook_rc=0
  "${0%/*}/.herdr-hook" "$@" || hook_rc=$?
  [ "$hook_rc" != 200 ] || exit 0
  [ "$hook_rc" = 0 ] || exit "$hook_rc"
fi
args=("$@")
session=default ws='' label='' cwd='' pane_opt=''
for ((i=0; i<${#args[@]}; i++)); do
  case "${args[$i]}" in
    --session) session=${args[$((i+1))]:-default} ;;
    --workspace) ws=${args[$((i+1))]:-} ;;
    --label) label=${args[$((i+1))]:-} ;;
    --cwd) cwd=${args[$((i+1))]:-} ;;
    --pane) pane_opt=${args[$((i+1))]:-} ;;
  esac
done
jq_state() { jq "$@" "$STATE"; }
save() { local tmp="$STATE.tmp.$$"; cat > "$tmp" && mv "$tmp" "$STATE"; }
# Each pane owns a real idle, childless process standing in for its shell, so
# the idle-shell proof reads a genuine process table. It exits on its own
# after FM_FAKE_HERDR_SHELL_SECS and is killed when its pane closes.
new_shell_pid() {
  sleep "${FM_FAKE_HERDR_SHELL_SECS:-600}" </dev/null >/dev/null 2>&1 &
  local pid=$!
  fm_test_track_process "$pid"
  printf '%s' "$pid"
}
kill_shells() {  # <jq-select-expression-over-tabs>
  local pid
  for pid in $(jq_state -r "[.tabs[] | select($1) | .shell_pid // empty] | .[]"); do
    kill "$pid" 2>/dev/null || true
  done
}
pane_json() {  # <pane>
  jq_state -c --arg p "$1" --arg fp "${FM_FAKE_PANE_PATH:-}" \
    '[.tabs[] | select(.pane_id == $p)][0] // empty
     | {pane_id, tab_id, workspace_id, cwd, foreground_cwd: (if $fp != "" then $fp else .cwd end)}'
}
run_staged() {  # <text>
  case "$1" in
    ". '"*"'")
      # The pane runs the staged launch; the command's own exit status is the
      # pane's business, never a failed delivery of the typed line.
      [ -z "${FM_FAKE_PANE_RUNNER:-}" ] || "$FM_FAKE_PANE_RUNNER" -c "$1" || true
      ;;
  esac
}
set_agent() {  # <pane> <agent-name-or-empty>
  jq_state --arg p "$1" --arg a "$2" '.tabs |= map(if .pane_id == $p then .agent = $a else . end)' | save
}
track_cd() {  # <pane> <text>
  local dir
  case "$2" in
    "cd '"*"'"*) dir=${2#"cd '"}; dir=${dir%%"'"*} ;;
    "cd -- '"*"'"*) dir=${2#"cd -- '"}; dir=${dir%%"'"*} ;;
    *) return 0 ;;
  esac
  jq_state --arg p "$1" --arg d "$dir" '.tabs |= map(if .pane_id == $p then .cwd = $d else . end)' | save
}
cmd=${1:-} sub=${2:-}
case "$cmd $sub" in
  "status --json")
    printf '{"client":{"version":"%s","protocol":%s},"server":{"running":true,"compatible":true,"version":"%s","protocol":%s}}\n' \
      "${FM_FAKE_HERDR_VERSION:-0.7.4}" "${FM_FAKE_HERDR_PROTOCOL:-16}" "${FM_FAKE_HERDR_VERSION:-0.7.4}" "${FM_FAKE_HERDR_PROTOCOL:-16}"
    ;;
  "session list")
    printf '{"sessions":[{"name":"%s","running":true,"socket_path":"%s"}]}\n' "$session" "${0%/*}/.herdr-$session.sock"
    ;;
  server*) exit 0 ;;
  "terminal title") printf '{"result":{"reason":"no_foreground_client"}}\n' ;;
  "api schema") printf '{}\n' ;;
  "workspace list") jq_state -c '{result:{workspaces:.workspaces}}' ;;
  "workspace create")
    n=$(jq_state -r '.next'); wsid="w$n"; tabid="$wsid:t$n"; paneid="$wsid:p$n"; spid=$(new_shell_pid)
    jq_state --arg w "$wsid" --arg l "$label" --arg t "$tabid" --arg p "$paneid" --arg c "$cwd" --argjson s "$spid" \
      '.workspaces += [{workspace_id:$w, label:$l}]
       | .tabs += [{tab_id:$t, label:"1", workspace_id:$w, pane_id:$p, cwd:$c, shell_pid:$s}]
       | .next = (.next + 1)' | save
    printf '{"result":{"workspace":{"workspace_id":"%s","label":"%s"},"tab":{"tab_id":"%s","workspace_id":"%s"},"root_pane":{"pane_id":"%s"}}}\n' \
      "$wsid" "$label" "$tabid" "$wsid" "$paneid"
    ;;
  "tab list") jq_state -c --arg w "$ws" '{result:{tabs:[.tabs[] | select($w == "" or .workspace_id == $w) | {tab_id, label, workspace_id}]}}' ;;
  "tab create")
    n=$(jq_state -r '.next'); tabid="$ws:t$n"; paneid="$ws:p$n"; spid=$(new_shell_pid)
    jq_state --arg w "$ws" --arg l "$label" --arg t "$tabid" --arg p "$paneid" --arg c "$cwd" --argjson s "$spid" \
      '.tabs += [{tab_id:$t, label:$l, workspace_id:$w, pane_id:$p, cwd:$c, shell_pid:$s}] | .next = (.next + 1)' | save
    printf '{"result":{"tab":{"tab_id":"%s","workspace_id":"%s","label":"%s"},"root_pane":{"pane_id":"%s"}}}\n' "$tabid" "$ws" "$label" "$paneid"
    ;;
  "tab get")
    jq_state -c --arg t "${3:-}" '([.tabs[] | select(.tab_id == $t)][0]) as $x
      | if $x then {result:{tab:{tab_id:$x.tab_id, label:$x.label, workspace_id:$x.workspace_id}}}
        else {error:{code:"tab_not_found"}} end'
    jq_state -e --arg t "${3:-}" 'any(.tabs[]; .tab_id == $t)' >/dev/null || exit 1
    ;;
  "tab close")
    kill_shells ".tab_id == \"${3:-}\""
    jq_state --arg t "${3:-}" '.tabs |= map(select(.tab_id != $t))' | save ;;
  "tab focus") exit 0 ;;
  "pane list") jq_state -c --arg w "$ws" '{result:{panes:[.tabs[] | select($w == "" or .workspace_id == $w) | {pane_id, tab_id, workspace_id}]}}' ;;
  "pane get")
    [ "${FM_FAKE_HERDR_PANE_GONE:-0}" != 1 ] || { printf '{"error":{"code":"pane_not_found"}}\n'; exit 1; }
    out=$(pane_json "${3:-}")
    [ -n "$out" ] || { printf '{"error":{"code":"pane_not_found"}}\n'; exit 1; }
    printf '{"result":{"pane":%s}}\n' "$out"
    ;;
  "pane close")
    kill_shells ".pane_id == \"${3:-}\""
    jq_state --arg p "${3:-}" '.tabs |= map(select(.pane_id != $p))' | save ;;
  "pane run")
    case "${4:-}" in
      # The shell-readiness probe acknowledges by touching its private file.
      "test ! -d '"*) bash -c "${4:-}" 2>/dev/null || true; exit 0 ;;
    esac
    [ -z "${FM_FAKE_PANE_LOG:-}" ] || printf '%s\n' "${4:-}" >> "$FM_FAKE_PANE_LOG"
    track_cd "${3:-}" "${4:-}"
    run_staged "${4:-}" || exit 1
    ;;
  "pane send-text")
    [ "${FM_FAKE_HERDR_SEND_FAIL:-0}" != 1 ] || exit 1
    text=${4:-}
    printf '%s' "$text" >> "${FM_SEND_LOG:-/dev/null}"
    run_staged "$text" || exit 1
    if [ "${FM_FAKE_HERDR_LAUNCH_AGENT:-0}" = 1 ]; then
      case "$text" in
        ". '"*"'") set_agent "${3:-}" "${FM_FAKE_HERDR_AGENT_NAME:-codex}" ;;
        /exit|/quit) set_agent "${3:-}" '' ;;
      esac
    fi
    if [ -n "${FM_FAKE_LAUNCH_LOG:-}" ]; then
      case "$text" in
        ". '"*"'") staged=${text#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || text=$(cat "$staged") ;;
      esac
      printf '%s\n' "$text" >> "$FM_FAKE_LAUNCH_LOG"
    fi
    ;;
  "pane send-keys")
    [ "${FM_FAKE_HERDR_SEND_FAIL:-0}" != 1 ] || exit 1
    [ -z "${FM_FAKE_HERDR_SEND_KEY_FAIL:-}" ] || [ "${4:-}" != "$FM_FAKE_HERDR_SEND_KEY_FAIL" ] || exit 1
    ;;
  "pane read")
    [ "${FM_FAKE_HERDR_PANE_GONE:-0}" != 1 ] || { printf '{"error":{"code":"pane_not_found"}}\n'; exit 1; }
    screen=$(jq_state -r --arg p "${3:-}" '[.tabs[] | select(.pane_id == $p)][0].screen // empty')
    [ -n "$screen" ] || screen=${FM_FAKE_HERDR_SCREEN:-}
    [ -n "$screen" ] || exit 0
    # Only `--format ansi` keeps styling; a plain read drops SGR sequences.
    case " $* " in
      *" --format ansi "*) cat "$screen" 2>/dev/null ;;
      *) LC_ALL=C awk '{gsub(/\033\[[0-9;]*m/, ""); print}' "$screen" 2>/dev/null ;;
    esac
    ;;
  "pane process-info")
    [ "${FM_FAKE_HERDR_PANE_GONE:-0}" != 1 ] || { printf '{"error":{"code":"pane_not_found"}}\n'; exit 1; }
    spid=$(jq_state -r --arg p "$pane_opt" '[.tabs[] | select(.pane_id == $p)][0].shell_pid // empty')
    [ -n "$spid" ] || { printf '{"error":{"code":"pane_not_found"}}\n'; exit 1; }
    # A registered agent runs in the foreground; otherwise the shell idles.
    fg=$(jq_state -r --arg p "$pane_opt" '[.tabs[] | select(.pane_id == $p)][0] | (.foreground // "") as $f | if $f != "" then $f else (.agent // empty) end')
    if [ -z "$fg" ]; then
      fg=bash
      [ -z "${FM_FAKE_HERDR_AGENT_STATUS:-}" ] || fg=claude
    fi
    fg=${FM_FAKE_HERDR_FOREGROUND:-$fg}
    printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":%s,"foreground_process_group_id":%s,"foreground_processes":[{"pid":%s,"name":"%s","argv0":"%s","argv":["%s"]}]}}}\n' \
      "$pane_opt" "$spid" "$spid" "$spid" "$fg" "$fg" "$fg"
    ;;
  "agent get")
    modeled=$(jq_state -r --arg p "${3:-}" '[.tabs[] | select(.pane_id == $p)][0] // {} | [.agent // "", .status // "idle"] | @tsv')
    modeled_status=${modeled#*$'\t'}
    modeled=${modeled%%$'\t'*}
    if [ -n "$modeled" ]; then
      printf '{"result":{"agent":{"agent":"%s","agent_status":"%s"}}}\n' "$modeled" "$modeled_status"
    elif [ -n "${FM_FAKE_HERDR_AGENT_STATUS:-}" ]; then
      printf '{"result":{"agent":{"agent_status":"%s"}}}\n' "$FM_FAKE_HERDR_AGENT_STATUS"
    else
      printf '{"error":{"code":"agent_not_found","message":"agent target %s not found"}}\n' "${3:-}"
      exit 1
    fi
    ;;
  *) : ;;
esac
exit 0
SH
  chmod +x "$fakebin/herdr"
}

# fm_test_fake_sleep_noop <fakebin>
fm_test_fake_sleep_noop() {
  local fakebin=$1
  cat > "$fakebin/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fakebin/sleep"
}

# fm_test_fake_sleep_log <fakebin>
# Records each requested duration to FM_SLEEP_LOG instead of sleeping.
fm_test_fake_sleep_log() {
  local fakebin=$1
  cat > "$fakebin/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${1:-}" >> "${FM_SLEEP_LOG:-/dev/null}"
exit 0
SH
  chmod +x "$fakebin/sleep"
}

# --- spawn-world ------------------------------------------------------------

# fm_test_spawn_home <home> [harness]
# Minimal firstmate home layout plus watcher-liveness beat. Optional harness
# pin is written to config/crew-harness. Native task copies go to a private
# sibling root, outside the home, and Herdr presentation spaces stay off so
# the fake session keeps the flat per-home layout.
fm_test_spawn_home() {
  local home=$1 harness=${2-}
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config"
  touch "$home/state/.last-watcher-beat"
  printf '%s\n' "$home.task-copies" > "$home/config/git-worktree-root"
  printf 'off\n' > "$home/config/herdr-presentation-spaces"
  if [ -n "$harness" ]; then
    printf '%s\n' "$harness" > "$home/config/crew-harness"
  fi
}

# fm_test_spawn_brief <home> <id> [captain-intent]
fm_test_spawn_brief() {
  local home=$1 id=$2 intent=${3:-brief for $2}
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
# Task
## Captain's intent
$intent

## Firstmate spec
Exercise the spawn behavior under test.
EOF
}

fm_test_assert_browser_command() {
  local home=$1 wt=$2 fakebin=$3 id=$4 command result
  mkdir -p "$home/user-home/.agent-browser"
  printf '%s\n' '{"autoConnect":true,"profile":"shared","restore":"login","sessionName":"shared"}' \
    > "$home/user-home/.agent-browser/config.json"
  cat > "$fakebin/agent-browser" <<'SH'
#!/bin/sh
[ "$AGENT_BROWSER_SOCKET_DIR" = "$HOME/.agent-browser" ] && [ "$AGENT_BROWSER_NAMESPACE" = firstmate ] || exit 1
[ "$1" = --config ] && jq -e '. == {}' "$2" >/dev/null || exit 1
shift 2
if env | grep -Eq '^AGENT_BROWSER_(CDP|CONFIG|AUTO_CONNECT|PROFILE|RESTORE|SESSION_NAME|STATE|PROVIDER|ARGS)='; then exit 1; fi
case "$*" in
  '--json false session id --scope worktree --prefix task') echo task-fixture ;;
  'session id --scope worktree --prefix task') echo '{"success":true,"data":{"session":"task-fixture"}}' ;;
  *) echo "$*" ;;
esac
SH
  chmod +x "$fakebin/agent-browser"
  command=$(awk -F'`' '/^Browser work:/ {print $2; exit}' "$home/data/$id/launch-brief.md")
  result=$(cd "$wt" && env -i HOME="$home/user-home" PATH="$fakebin:$PATH" AGENT_BROWSER_JSON=1 \
    AGENT_BROWSER_CDP=9222 AGENT_BROWSER_AUTO_CONNECT=1 AGENT_BROWSER_PROFILE=shared AGENT_BROWSER_RESTORE=login \
    AGENT_BROWSER_CONFIG="$home/user-home/.agent-browser/config.json" AGENT_BROWSER_SESSION_NAME=shared \
    AGENT_BROWSER_STATE=shared.json AGENT_BROWSER_PROVIDER=remote AGENT_BROWSER_ARGS=--user-data-dir=shared \
    /bin/sh -c "${command/<command>/open about:blank}") || fail "$id browser command failed"
  assert_equals "--session task-fixture open about:blank" "$result" "$id browser command missed the isolated worker session"
}

# fm_test_make_spawn_fakebin <dir> [extra-exit0-tool...]
# Creates <dir>/fakebin with the stateful fake herdr and any extra exit-0
# tools. Echoes the fakebin path.
fm_test_make_spawn_fakebin() {
  local dir=$1 fakebin
  shift
  fakebin=$(fm_fakebin "$dir")
  fm_test_fake_herdr "$fakebin"
  [ "$#" -eq 0 ] || fm_fake_exit0 "$fakebin" "$@"
  printf '%s\n' "$fakebin"
}

# Drop-in name used by the spawn suites. Extra args are additional exit-0 tools
# (gh, gh-axi, pi, ...).
make_spawn_fakebin() {
  fm_test_make_spawn_fakebin "$@"
}

# fm_test_run_spawn <home> <pane-path> <fakebin> [fm-spawn args...]
# Common spawn env. Extra variables in the caller (GROK_HOME, FM_FAKE_LAUNCH_LOG,
# CLAUDE_CONFIG_DIR, ...) are inherited. Does not add --mode/--yolo; ship tests
# that need a delivery contract pass those flags themselves.
fm_test_run_spawn() {
  local home=$1 pane=$2 fakebin=$3
  shift 3
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), so every spawn here runs against a throwaway
  # HOME; without it the suite would write the developer's real ~/.claude.json.
  # CLAUDE_CONFIG_DIR must be pinned too, and pinned EMPTY: the script resolves
  # the store as ${CLAUDE_CONFIG_DIR:-${HOME:-}}, so a value inherited from the
  # developer's shell would beat the throwaway HOME and the sandbox would not
  # hold, while an empty value falls through to it. Empty rather than a path
  # because bin/fm-spawn.sh prefixes the launch only when the value is non-empty,
  # so every launch-shape assertion in the suite keeps reading the same command.
  # A test that needs the set case opts in through FM_TEST_CLAUDE_CONFIG_DIR.
  local spawn_home=$home/user-home
  mkdir -p "$spawn_home"
  # <pane-path> is accepted for call-site compatibility; the fake herdr pane
  # reports the native worktree spawn itself enters.
  : "$pane"
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID \
    -u HERDR_SOCKET_PATH -u HERDR_BIN_PATH -u FM_BACKEND_HERDR_BIN \
    FM_ROOT_OVERRIDE='' FM_HOME="$home" HOME="$spawn_home" \
    CLAUDE_CONFIG_DIR="${FM_TEST_CLAUDE_CONFIG_DIR:-}" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_BACKEND=herdr HERDR_SESSION=fm-test \
    PATH="$fakebin:$PATH" \
    "$ROOT/bin/fm-spawn.sh" "$@" 2>&1
}

# --- send-world stubs -------------------------------------------------------

# make_stubs <dir>
# Send-world fakebin: fake herdr + no-op sleep. Echoes the fakebin path.
# Suites that need recording sleep, herdr, or ssh add those on top of this
# fakebin (or replace sleep via fm_test_fake_sleep_log).
make_stubs() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_test_fake_herdr "$fakebin"
  fm_test_fake_sleep_noop "$fakebin"
  printf '%s\n' "$fakebin"
}

# fm_test_fake_herdr_pane <fakebin> <workspace-id> <tab-id> <pane-id> [cwd] [agent]
# Seed one existing pane into a fake herdr built by fm_test_fake_herdr, for
# suites that start from a recorded task rather than a spawn. [agent] names the
# agent the pane runs (idle unless fm_test_fake_herdr_pane_set changes status).
fm_test_fake_herdr_pane() {
  local fakebin=$1 ws=$2 tab=$3 pane=$4 cwd=${5:-/} agent=${6:-} state spid
  state="$fakebin/.herdr-state.json"
  sleep "${FM_FAKE_HERDR_SHELL_SECS:-600}" >/dev/null 2>&1 &
  spid=$!
  fm_test_track_process "$spid"
  jq --arg w "$ws" --arg t "$tab" --arg p "$pane" --arg c "$cwd" --arg a "$agent" --argjson s "$spid" '
    (if any(.workspaces[]; .workspace_id == $w) then . else .workspaces += [{workspace_id:$w, label:$w}] end)
    | .tabs += [{tab_id:$t, label:"1", workspace_id:$w, pane_id:$p, cwd:$c, shell_pid:$s, agent:$a}]' \
    "$state" > "$state.tmp" && mv "$state.tmp" "$state"
}

# fm_test_herdr_task <home> <fakebin> <id> [meta-line...]
# Seed a live fake herdr pane for task <id> (session fm-test, workspace w<id>,
# pane w<id>:p1) and write its Herdr task metadata plus any extra lines.
fm_test_herdr_task() {
  local home=$1 fakebin=$2 id=$3 ws
  shift 3
  ws="w$id"
  fm_test_fake_herdr_pane "$fakebin" "$ws" "$ws:t1" "$ws:p1" || return 1
  mkdir -p "$home/state"
  fm_write_meta "$home/state/$id.meta" "window=fm-test:$ws:p1" "backend=herdr" "endpoint_task_id=$id" \
    "herdr_session=fm-test" "herdr_workspace_id=$ws" "herdr_tab_id=$ws:t1" "herdr_pane_id=$ws:p1" "$@"
}

# fm_test_fake_herdr_pane_set <fakebin> <pane-id> <agent|status|screen|foreground> <value>
# Change one modeled field of a seeded pane: its agent name (empty for a bare
# shell), its native agent status, the file its `pane read` returns, or the
# foreground process name process-info reports (empty: the agent, else a shell).
fm_test_fake_herdr_pane_set() {
  local state="$1/.herdr-state.json"
  jq --arg p "$2" --arg k "$3" --arg v "$4" '.tabs |= map(if .pane_id == $p then .[$k] = $v else . end)' \
    "$state" > "$state.tmp" && mv "$state.tmp" "$state"
}

# fm_test_herdr_meta_fields <id>
# The herdr endpoint fields of a recorded task whose pane fm_test_herdr_seed
# creates: session fm-test, workspace w<id>, tab w<id>:t1, pane w<id>:p1.
fm_test_herdr_meta_fields() {
  printf '%s\n' "window=fm-test:w$1:p1" "endpoint_task_id=$1" backend=herdr herdr_session=fm-test \
    "herdr_workspace_id=w$1" "herdr_tab_id=w$1:t1" "herdr_pane_id=w$1:p1"
}

# fm_test_herdr_seed <fakebin> <id> [agent] [cwd]
# Seed the pane fm_test_herdr_meta_fields <id> names, running [agent] (default
# none: a bare shell).
fm_test_herdr_seed() {
  fm_test_fake_herdr_pane "$1" "w$2" "w$2:t1" "w$2:p1" "${4:-/}" "${3:-}"
}

# fm_test_fake_herdr_knobs <fakebin> <id>...
# A fake herdr whose panes (the ones fm_test_herdr_meta_fields <id> names) are
# driven per call by environment knobs, for suites that model one endpoint's
# condition at a time:
#   FM_FAKE_PANE_AGENT     unset or empty: the agent read fails without a
#                          definitive answer (unclassifiable); a shell name
#                          (zsh, bash, sh): no agent runs (dead); anything else:
#                          that agent runs with native status
#                          FM_FAKE_PANE_STATUS (default idle)
#   FM_FAKE_PANE_MISSING=1 every pane is gone (pane_not_found)
#   FM_FAKE_PANE_CAPTURE   file the pane's screen shows (default a composer
#                          box holding typed text until Enter or a clear)
#   FM_FAKE_PANE_SEND_FAIL=1  typed text and keys fail, logging `send failed`
#   FM_SEND_LOG            each typed text payload, one per line
#   FM_ACK_RECORD          a record moved into handled/ when text is typed
#   FM_RING_MARKS_RETRY    a record whose name is written to .retry-ring when
#                          text is typed
fm_test_fake_herdr_knobs() {
  local fakebin=$1 id
  shift
  fm_test_fake_herdr "$fakebin"
  for id in "$@"; do fm_test_herdr_seed "$fakebin" "$id"; done
  cat > "$fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
set -u
STATE="${0%/*}/.herdr-state.json"
call="${1:-} ${2:-}"
if [ "${FM_FAKE_PANE_MISSING:-0}" = 1 ]; then
  case "$call" in
    "pane get"|"pane read"|"pane process-info"|"agent get"|"pane send-text"|"pane send-keys")
      printf '{"error":{"code":"pane_not_found"}}\n'
      exit 1 ;;
  esac
fi
case "$call" in
  "pane send-text")
    if [ "${FM_FAKE_PANE_SEND_FAIL:-0}" = 1 ]; then
      printf 'send failed\n' >> "${FM_SEND_LOG:-/dev/null}"
      exit 1
    fi
    printf '%s\n' "${4:-}" >> "${FM_SEND_LOG:-/dev/null}"
    printf '%s' "${4:-}" >> "${0%/*}/.herdr-composer"
    if [ -n "${FM_ACK_RECORD:-}" ] && [ -f "$FM_ACK_RECORD" ]; then
      mv "$FM_ACK_RECORD" "${FM_ACK_RECORD%/*}/handled/"
    fi
    if [ -n "${FM_RING_MARKS_RETRY:-}" ]; then
      printf '%s\n' "${FM_RING_MARKS_RETRY##*/}" > "${FM_RING_MARKS_RETRY%/*}/.retry-ring"
    fi
    exit 200 ;;
  "pane send-keys")
    if [ "${FM_FAKE_PANE_SEND_FAIL:-0}" = 1 ]; then
      printf 'send failed\n' >> "${FM_SEND_LOG:-/dev/null}"
      exit 1
    fi
    case "${4:-}" in enter|ctrl+u|ctrl+c) : > "${0%/*}/.herdr-composer" ;; esac
    exit 200 ;;
  "agent get")
    case "${FM_FAKE_PANE_AGENT:-}" in
      '')
        printf '{"error":{"code":"agent_detection_failed","message":"agent state unavailable"}}\n'
        exit 1 ;;
    esac ;;
esac
agent=${FM_FAKE_PANE_AGENT:-}
case "$agent" in zsh|bash|sh|-zsh) agent='' ;; esac
screen=${FM_FAKE_PANE_CAPTURE:-}
if [ -z "$screen" ] || [ ! -f "$screen" ]; then
  # The default screen is a composer box showing typed, unsubmitted text.
  screen="${0%/*}/.herdr-composer-screen"
  typed=$(cat "${0%/*}/.herdr-composer" 2>/dev/null)
  if [ -z "$typed" ]; then
    printf '╭────╮\n│    │\n╰────╯\n' > "$screen"
  else
    rule=$(printf '%*s' "$((${#typed} + 2))" '' | sed 's/ /─/g')
    printf '╭%s╮\n│ %s │\n╰%s╯\n' "$rule" "$typed" "$rule" > "$screen"
  fi
fi
jq --arg a "$agent" --arg s "${FM_FAKE_PANE_STATUS:-idle}" --arg c "$screen" \
  '.tabs |= map(.agent = $a | .status = $s | .screen = $c)' \
  "$STATE" > "$STATE.tmp.$$" && mv "$STATE.tmp.$$" "$STATE"
exit 0
SH
  chmod +x "$fakebin/.herdr-hook"
}

# fm_test_fake_herdr_from_metas <fakebin> <state-dir> [status] [absent-globs]
# Make every herdr task record under <state-dir> name a live pane, the way a
# running fleet looks: before each fake herdr call, a pane is seeded for each
# meta's herdr_pane_id that has none yet, running the meta's harness= as an
# agent whose native status is [status] (default idle). Ids listed in
# FM_FAKE_HERDR_BARE_PANES get a bare shell instead, ids in
# FM_FAKE_HERDR_WORKING_PANES report a working agent, and ids matching a glob in
# [absent-globs] or FM_FAKE_HERDR_ABSENT_PANES get no pane at all, as a closed
# endpoint.
fm_test_fake_herdr_from_metas() {
  local fakebin=$1 state=$2 status=${3:-idle} absent=${4:-}
  cat > "$fakebin/.herdr-hook" <<SH
#!/usr/bin/env bash
set -u
fakebin=\$(cd "\$(dirname "\$0")" && pwd)
# Concurrent calls seed under one lock so no pane is added twice or lost. A
# caller that kills a probe mid-seed can strand the lock, so waiting is bounded.
tries=0
until mkdir "\$fakebin/.herdr-seed.lock" 2>/dev/null; do
  tries=\$((tries + 1))
  [ "\$tries" -lt 300 ] || { rm -rf "\$fakebin/.herdr-seed.lock"; continue; }
  sleep 0.01
done
trap 'rm -rf "\$fakebin/.herdr-seed.lock"' EXIT
for meta in '$state'/*.meta; do
  [ -f "\$meta" ] || continue
  pane=\$(sed -n 's/^herdr_pane_id=//p' "\$meta" | tail -1)
  [ -n "\$pane" ] || continue
  jq -e --arg p "\$pane" 'any(.tabs[]; .pane_id == \$p)' "\$fakebin/.herdr-state.json" >/dev/null && continue
  id=\$(basename "\$meta" .meta)
  set -f
  for glob in $absent \${FM_FAKE_HERDR_ABSENT_PANES:-}; do
    case "\$id" in \$glob) set +f; continue 2 ;; esac
  done
  set +f
  ws=\$(sed -n 's/^herdr_workspace_id=//p' "\$meta" | tail -1)
  tab=\$(sed -n 's/^herdr_tab_id=//p' "\$meta" | tail -1)
  agent=\$(sed -n 's/^harness=//p' "\$meta" | tail -1)
  case " \${FM_FAKE_HERDR_BARE_PANES:-} " in *" \$id "*) agent= ;; esac
  status='$status'
  case " \${FM_FAKE_HERDR_WORKING_PANES:-} " in *" \$id "*) status=working ;; esac
  sleep "\${FM_FAKE_HERDR_SHELL_SECS:-600}" </dev/null >/dev/null 2>&1 &
  spid=\$!
  fm_test_track_process "\$spid"
  jq --arg w "\$ws" --arg t "\$tab" --arg p "\$pane" --arg a "\$agent" --arg st "\$status" --argjson s "\$spid" '
    (if any(.workspaces[]; .workspace_id == \$w) then . else .workspaces += [{workspace_id:\$w, label:\$w}] end)
    | .tabs += [{tab_id:\$t, label:"1", workspace_id:\$w, pane_id:\$p, cwd:"/", shell_pid:\$s, agent:\$a, status:\$st}]' \\
    "\$fakebin/.herdr-state.json" > "\$fakebin/.herdr-state.json.seed" &&
    mv "\$fakebin/.herdr-state.json.seed" "\$fakebin/.herdr-state.json"
done
exit 0
SH
  chmod +x "$fakebin/.herdr-hook"
}

# fm_test_native_wt <home> <id>
# The native task copy fm_test_spawn_home's root gives task <id>.
fm_test_native_wt() {
  printf '%s/%s/worktree\n' "$1.task-copies" "$2"
}

# fm_test_native_task_worktree <home> <id> <repo> <branch>
# A native task copy of <repo> (initialized, and given an origin, when absent) on a new
# <branch>, at fm_test_native_wt <home> <id> with its ownership reservation, the
# shape spawn leaves once a worker has checked out its task branch. Prints the
# copy path.
fm_test_native_task_worktree() {
  local path
  [ -d "$3/.git" ] || fm_git_init_commit "$3" || return 1
  git -C "$3" remote get-url origin >/dev/null 2>&1 || fm_git_add_origin "$3" "$3.origin.git" || return 1
  path=$(fm_test_native_reservation "$1" "$2" "$3") || return 1
  git -C "$3" worktree add --quiet -b "$4" "$path" || return 1
  printf '%s\n' "$path"
}

# fm_test_native_reservation <home> <id> <project>
# Record the native ownership reservation (bin/fm-git-worktree-lib.sh) for task
# <id>'s copy at fm_test_native_wt <home> <id>, based on <project>'s current
# branch tip, without creating the copy: a suite then adds the copy there itself
# or leaves it absent, as a copy already removed. Prints the copy path.
fm_test_native_reservation() {
  local home=$1 id=$2 project=$3 root base branch common
  root="$1.task-copies"
  (umask 077; mkdir -p "$root/$id") || return 1
  home=$(cd "$home" && pwd -P) && project=$(cd "$project" && pwd -P) && root=$(cd "$root" && pwd -P) || return 1
  base=$(git -C "$project" rev-parse HEAD) || return 1
  branch=$(git -C "$project" symbolic-ref --short HEAD) || return 1
  common=$(git -C "$project" rev-parse --path-format=absolute --git-common-dir) || return 1
  common=$(cd "$common" && pwd -P) || return 1
  mkdir -p "$home/state"
  printf 'schema=fm-git-worktree.v1\ntask=%s\nhome=%s\nproject=%s\ncommon=%s\nroot=%s\npath=%s\nbase=%s\nsource_ref=%s\n' \
    "$id" "$home" "$project" "$common" "$root" "$root/$id/worktree" "$base" "refs/heads/$branch" \
    > "$home/state/$id.git-worktree" || return 1
  printf '%s\n' "$root/$id/worktree"
}

# fm_test_spawn_project <repo>
# A committed project with an origin, ready for native task-copy allocation.
fm_test_spawn_project() {
  fm_git_init_commit "$1"
  fm_git_add_origin "$1" "$1.origin.git"
}

# fm_test_in_herdr [NAME=value...] <command...>: run <command> through env(1)
# on the fake herdr (session fm-test), never an ambient Herdr pane, session,
# or client binary.
fm_test_in_herdr() {
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID \
    -u HERDR_SOCKET_PATH -u HERDR_BIN_PATH -u FM_BACKEND_HERDR_BIN \
    FM_BACKEND=herdr HERDR_SESSION=fm-test "$@"
}
