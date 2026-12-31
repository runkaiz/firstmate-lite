#!/usr/bin/env bash
# Behavior tests for the Antigravity CLI primary and crewmate/scout adapters.
#
# The facts pinned here are the ones an agy release could silently change and
# the ones a wrong guess would make dangerous:
#   1. agy publishes no harness-identity marker of its own (a live 1.2.0 TUI
#      carries no AGY_* variable; AGENT=1 there is inherited launcher state),
#      so detection is ancestry alone on the anchored process name `agy`.
#   2. The anchored match must never claim unrelated commands containing the
#      fragment, and a structural agy ancestor now outranks a retained or
#      inherited CLAUDECODE - tests/fm-harness-precedence.test.sh owns the
#      general boundary.
#   3. The launch carries the brief via --prompt-interactive with --model,
#      --effort, and --dangerously-skip-permissions; a requested model a
#      reachable `agy models` omits refuses loudly instead of wedging a pane,
#      while a hung or unreachable listing is cut off and never blocks.
#   4. A fresh worktree would park agy on its folder-trust dialog, so the spawn
#      pre-registers the worktree in agy's own trustedWorkspaces store through
#      bin/fm-agy-trust.sh (scope-refused for anything but a linked worktree
#      of the project) and the post-launch gate is the backstop: it answers a
#      dialog that renders anyway exactly once, never counts a busy turn as
#      ready on an unregistered path until the dialog has been answered (the
#      Herdr native-busy-before-dialog race), and fails the spawn with endpoint
#      cleanup when the brief cannot be confirmed to run in the worktree.
#   5. The primary's workspace hooks run only in its own home; workers do not
#      arm agy busy wiring.
#   6. The busy signatures are the pinned `esc to cancel` status row, the
#      queued-messages row, and a steps row, each surviving the other's loss; the
#      free-floating `Generating...` word must never read busy on its own, and a
#      background task-panel row is background evidence, never a busy turn.
#   7. Herdr's registry already tracks agy, and exit detection proves the
#      agent at process level before trusting any registration (the shared
#      post-#4115 contract in bin/backends/herdr.sh): a registered status plus
#      a process view naming agy is live and refuses replacement, a registered
#      status over a proven shell-only pane is the explicit stale-agent state,
#      and nothing short of that shared proof flips an agy pane to agent-free.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

# bin/fm-harness.sh checks verified ENV markers before ancestry. A suite run
# from inside another harness inherits those markers, which outrank the fake
# ancestry the detection cases set up. Drop the ambient markers so the asserted
# verdict does not depend on which harness launched the suite.
unset CLAUDECODE PI_CODING_AGENT GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  ATLASSIAN_AGENT_TYPE ROVODEV_CLI GEMINI_CLI AGENT FM_OMP_HARNESS

# shellcheck source=/dev/null
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-busy-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-composer-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-timeout-lib.sh"

HARNESS="$ROOT/bin/fm-harness.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
TRUST="$ROOT/bin/fm-agy-trust.sh"
TMP_ROOT=$(fm_test_tmproot fm-agy-harness)

# The store is agy's own persisted settings JSON, so trust is asserted against
# the parsed trustedWorkspaces array and preservation against parsed values.
agy_trusted_paths() {  # <store>
  node -e 'const fs=require("node:fs");const j=fs.existsSync(process.argv[1])?JSON.parse(fs.readFileSync(process.argv[1],"utf8")):{};for(const p of (j.trustedWorkspaces||[]))console.log(p);' "$1"
}

agy_store_value() {  # <store> <key>
  node -e 'const j=JSON.parse(require("node:fs").readFileSync(process.argv[1],"utf8"));console.log(JSON.stringify(j[process.argv[2]]));' "$1" "$2"
}

assert_agy_trusted() {  # <store> <path> <msg>
  agy_trusted_paths "$1" | grep -Fqx "$2" || fail "$3"
}

assert_agy_not_trusted() {  # <store> <path> <msg>
  agy_trusted_paths "$1" | grep -Fqx "$2" && fail "$3"
  return 0
}

test_agy_ancestry_detects_the_native_command_name() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-native")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' '/usr/local/bin/agy'; exit 0 ;;
  *"args="*) printf '%s\n' 'agy --prompt-interactive hello'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = agy ] \
    || fail "a natively-named agy command must be detected by ancestry, got '$out'"
  pass "fm-harness.sh: ancestry detects a natively-named agy command"
}

test_agy_ancestry_rejects_unrelated_mentions() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-negatives")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' "${FAKE_PS_COMM:?}"; exit 0 ;;
  *"args="*) printf '%s\n' "${FAKE_PS_ARGS:?}"; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"

  out=$(FAKE_PS_COMM=magyk FAKE_PS_ARGS='magyk --serve' \
    PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != agy ] \
    || fail "an unrelated magyk command must not detect agy, got '$out'"

  out=$(FAKE_PS_COMM=bash FAKE_PS_ARGS='bash -c "echo agy --help"' \
    PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != agy ] \
    || fail "a later shell argument naming agy must not detect agy, got '$out'"
  pass "fm-harness.sh: ancestry rejects unrelated agy mentions"
}

test_agy_claims_no_inherited_launcher_marker() {
  local fakebin neutral_bin out
  # Blind real ancestry so running this test inside agy itself cannot turn
  # the test runner's own parent process into a false positive.
  neutral_bin=$(fm_fakebin "$TMP_ROOT/anc-neutral")
  cat > "$neutral_bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"ppid="*) printf '%s\n' 1; exit 0 ;;
  *) printf '%s\n' bash; exit 0 ;;
esac
SH
  chmod +x "$neutral_bin/ps"
  # AGENT=1 was observed on a live agy TUI as inherited launcher state, so it
  # must never promote to an agy identity.
  out=$(AGENT=1 PATH="$neutral_bin:$PATH" "$HARNESS")
  [ "$out" != agy ] \
    || fail "an inherited AGENT=1 must never claim the agy identity, got '$out'"
  # Drive the hazard the other way: agy does not clear an inherited CLAUDECODE,
  # so a structural agy ancestor must still outrank the retained marker rather
  # than being renamed away from it. Pin both halves so neither can rot
  # silently.
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-claude")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' agy; exit 0 ;;
  *"args="*) printf '%s\n' 'agy --prompt-interactive hi'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(CLAUDECODE=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = agy ] \
    || fail "a structural agy ancestor must outrank an inherited CLAUDECODE, got '$out'"
  pass "fm-harness.sh: no inherited launcher marker claims the agy identity"
}

test_agy_primary_hooks_and_lock() (
  local home adapter alias verdict payload cmd daemon expected
  home="$TMP_ROOT/primary"
  mkdir -p "$home/state"
  git -C "$home" init -q || fail "could not initialize primary fixture"
  touch "$home/AGENTS.md" "$home/state/demo.meta"
  ln -s "$ROOT/bin" "$home/bin"
  # shellcheck disable=SC2030 # Each test intentionally exports its own isolated home.
  export FM_HOME="$home" FM_ROOT_OVERRIDE="$home" FM_STATE_OVERRIDE="$home/state"
  unset FM_TASK_ID NO_MISTAKES_GATE FM_ALLOW_SUBAGENT

  adapter="$ROOT/bin/fm-agy-primary-hook.sh"
  cat > "$home/probe.sh" <<'SH'
"$1" ancestry "$$"
:
SH
  for alias in agy antigravity; do
    ln -s /bin/bash "$home/$alias"
    verdict=$("$home/$alias" "$home/probe.sh" "$HARNESS")
    assert_equals "$verdict" 'comm agy' "real process name $alias did not resolve to agy"
  done
  ln -s /bin/bash "$home/antigravityd"
  verdict=$("$home/antigravityd" "$home/probe.sh" "$HARNESS")
  assert_not_contains "$verdict" 'comm agy' 'a name with a suffix must not resolve to agy'

  payload=$(jq -n --arg cwd "$home" \
    '{hookEventName:"Stop",cwd:$cwd,continuationActive:false,terminationReason:"NO_TOOL_CALL"}')
  cat > "$home/owner.sh" <<'SH'
set -eu
set -o pipefail
adapter=$1
if "$FM_HOME/bin/fm-lock.sh" >"$FM_HOME/manual-lock.log" 2>&1; then exit 1; fi
grep -q "no Firstmate workspace hook has run in this agy process" "$FM_HOME/manual-lock.log"
[ ! -e "$FM_STATE_OVERRIDE/.lock" ]
jq -n --arg cwd "$FM_HOME" \
  '{hookEventName:"PreToolUse",cwd:$cwd,toolCall:{name:"run_command",args:{CommandLine:"echo hi"}}}' |
  "$adapter" >/dev/null
"$FM_HOME/bin/fm-lock.sh" >/dev/null
[ "$(cat "$FM_STATE_OVERRIDE/.lock")" = "$$" ]
"$adapter" <<< "$AGY_STOP_PAYLOAD" |
  jq -e '.decision == "continue" and (.reason | contains("TURN WOULD END BLIND") and contains("bin/fm-watch-arm.sh"))' >/dev/null
for payload in "$(jq '.continuationActive=true' <<< "$AGY_STOP_PAYLOAD")" \
  "$(jq '.terminationReason="USER_CANCELED"' <<< "$AGY_STOP_PAYLOAD")"; do
  "$adapter" <<< "$payload" | jq -e '. == {}' >/dev/null
done
[ -z "$(FM_TASK_ID=worker "$adapter" <<< "$AGY_STOP_PAYLOAD")" ]
# A different live agy process cannot acquire the lock, invoke Stop repair,
# or arm a watcher while this owner is alive.
if "$FM_HOME/agy" -c '"$FM_HOME/bin/fm-lock.sh"; rc=$?; exit "$rc"' >/dev/null 2>&1; then
  exit 1
fi
"$FM_HOME/agy" -c '"$1" <<< "$AGY_STOP_PAYLOAD"; :' _ "$adapter" | jq -e '. == {}' >/dev/null
if "$FM_HOME/agy" -c '"$FM_HOME/bin/fm-watch-arm.sh"; rc=$?; exit "$rc"' >"$FM_HOME/arm.log" 2>&1; then
  exit 1
fi
grep -q "agy does not own" "$FM_HOME/arm.log"
if FM_TASK_ID=worker "$FM_HOME/bin/fm-watch-arm.sh" >"$FM_HOME/arm.log" 2>&1; then exit 1; fi
grep -q "agy does not own" "$FM_HOME/arm.log"
[ ! -e "$FM_STATE_OVERRIDE/.watch.lock" ]

# An empty fleet declines to arm. An already-running cycle also stops when the
# last ordinary task retires without a status wake.
mv "$FM_STATE_OVERRIDE/demo.meta" "$FM_HOME/demo.meta"
"$FM_HOME/bin/fm-watch-arm.sh" >"$FM_HOME/idle.log" 2>&1
grep -qx 'watcher: idle - no work needs supervision' "$FM_HOME/idle.log"
[ ! -e "$FM_STATE_OVERRIDE/.watch.lock" ]
mv "$FM_HOME/demo.meta" "$FM_STATE_OVERRIDE/demo.meta"
FM_POLL=1 "$FM_HOME/bin/fm-watch-arm.sh" >"$FM_HOME/idle.log" 2>&1 &
idle_arm=$!
for ((i=0; i<100; i++)); do
  grep -q '^watcher: started pid=' "$FM_HOME/idle.log" && break
  kill -0 "$idle_arm"
  sleep 0.1
done
grep -q '^watcher: started pid=' "$FM_HOME/idle.log"
mv "$FM_STATE_OVERRIDE/demo.meta" "$FM_HOME/demo.meta"
wait "$idle_arm"
grep -qx 'watcher: idle - no work needs supervision' "$FM_HOME/idle.log"
[ ! -e "$FM_STATE_OVERRIDE/.watch.lock" ]
mv "$FM_HOME/demo.meta" "$FM_STATE_OVERRIDE/demo.meta"

# Supply a real status event after the arm is confirmed and still waiting
# beyond a one-second checkpoint. Timeout cleanup owns this isolated tree.
FM_CODEX_WATCH_CHECKPOINT=1 FM_POLL=1 FM_SIGNAL_GRACE=1 "$FM_HOME/bin/fm-watch-arm.sh" >"$FM_HOME/arm.log" 2>&1 &
arm=$!
for ((i=0; i<100; i++)); do
  grep -q '^watcher: started pid=.*(beacon fresh)' "$FM_HOME/arm.log" && break
  kill -0 "$arm"
  sleep 0.1
done
grep -q '^watcher: started pid=.*(beacon fresh)' "$FM_HOME/arm.log"
sleep 2
kill -0 "$arm"
"$adapter" <<< "$AGY_STOP_PAYLOAD" | jq -e '. == {}' >/dev/null
printf '%s\n' 'done: agy arm fixture finished' > "$FM_STATE_OVERRIDE/demo.status"
wait "$arm"
grep -q '^signal: .*demo.status' "$FM_HOME/arm.log"
SH
  AGY_STOP_PAYLOAD="$payload" fm_run_timed 20 "$home/antigravity" "$home/owner.sh" "$adapter" \
    || fail "agy primary lock or Stop contract failed"

  for expected in allow watcher-pipeline watcher-bundled watcher-daemon; do
    daemon=false
    case "$expected" in
      allow) cmd='bin/fm-watch-arm.sh' ;;
      watcher-pipeline) cmd='bin/fm-watch-arm.sh | cat' ;;
      watcher-bundled) cmd='bin/fm-watch-arm.sh; echo after' ;;
      watcher-daemon) cmd='bin/fm-watch-arm.sh'; daemon=true ;;
    esac
    payload=$(jq -n --arg cwd "$home" --arg cmd "$cmd" --argjson daemon "$daemon" \
      '{hookEventName:"PreToolUse",cwd:$cwd,toolCall:{name:"run_command",args:{CommandLine:$cmd,WaitMsBeforeAsync:1000,IsDaemon:$daemon}}}')
    verdict=$("$adapter" <<< "$payload") || fail "PreToolUse must exit zero for agy"
    if [ "$expected" = allow ]; then
      assert_equals "$(jq -r .decision <<< "$verdict")" allow 'the tracked watcher arm was denied'
    else
      jq -e --arg expected "[$expected]" '.decision == "deny" and (.reason | startswith($expected))' <<< "$verdict" >/dev/null \
        || fail "PreToolUse did not enforce $expected: $verdict"
    fi
  done
  verdict=$(jq '.toolCall.args.CommandLine="echo unrelated"' <<< "$payload" | "$adapter")
  assert_equals "$(jq -r .decision <<< "$verdict")" allow 'an unrelated daemon task was denied'

  payload=$(jq -n --arg cwd "$home" \
    '{hookEventName:"PreToolUse",cwd:$cwd,toolCall:{name:"run_command",args:{CommandLine:"bin/fm-watch-arm.sh &",IsDaemon:false}}}')
  verdict=$("$adapter" <<< "$payload") || fail "PreToolUse must exit zero for agy"
  jq -e '.decision == "deny" and (.reason | contains("watcher-background"))' <<< "$verdict" >/dev/null \
    || fail "PreToolUse failed to translate the shared watcher command denial: $verdict"
  verdict=$(FM_TASK_ID=worker "$adapter" <<< "$payload")
  assert_equals "$(jq -r .decision <<< "$verdict")" allow 'a worker was subject to the primary PreToolUse hook'
  verdict=$(jq '.cwd="/"' <<< "$payload" | "$adapter")
  assert_equals "$(jq -r .decision <<< "$verdict")" allow 'another workspace was subject to the primary PreToolUse hook'
  verdict=$(jq '.toolCall.name="invoke_subagent"' <<< "$payload" | "$adapter")
  assert_equals "$(jq -r .decision <<< "$verdict")" deny 'native delegated work bypassed Firstmate dispatch'
  pass "agy primary hooks scope recovery and tool policy to the right home and session"
)

# An agy process proves it runs the workspace hooks once any eligible primary
# hook fires inside it, so a session refused at SessionStart while an older
# session was exiting, or a conversation resumed in a fresh process, can take a
# free lock without a new conversation. Without that proof the lock still
# refuses, and a proof for any other process, link, or malformed record never
# counts.
# shellcheck disable=SC2016 # Each agy child script expands its own variables.
test_agy_hook_proof_reacquires_the_lock() (
  local home adapter wt repo
  home="$TMP_ROOT/reacquire"
  mkdir -p "$home/state"
  git -C "$home" init -q || fail "could not initialize the reacquire fixture"
  touch "$home/AGENTS.md" "$home/state/demo.meta"
  ln -s "$ROOT/bin" "$home/bin"
  ln -s /bin/bash "$home/agy"
  # shellcheck disable=SC2031 # Each test intentionally exports its own isolated home.
  export FM_HOME="$home" FM_ROOT_OVERRIDE="$home" FM_STATE_OVERRIDE="$home/state"
  unset FM_TASK_ID NO_MISTAKES_GATE FM_ALLOW_SUBAGENT
  adapter="$ROOT/bin/fm-agy-primary-hook.sh"
  export AGY_ADAPTER="$adapter"
  AGY_PRETOOL=$(jq -n --arg cwd "$home" \
    '{hookEventName:"PreToolUse",cwd:$cwd,toolCall:{name:"run_command",args:{CommandLine:"echo hi",IsDaemon:false}}}')
  AGY_STOP=$(jq -n --arg cwd "$home" \
    '{hookEventName:"Stop",cwd:$cwd,continuationActive:false,terminationReason:"NO_TOOL_CALL"}')
  AGY_START=$(jq -n --arg cwd "$home" '{hookEventName:"SessionStart",cwd:$cwd}')
  export AGY_PRETOOL AGY_STOP AGY_START

  # A fresh agy whose hooks never ran still refuses.
  # A trailing command keeps bash from exec-ing the script away from agy.
  if "$home/agy" -c '"$FM_HOME/bin/fm-lock.sh"; rc=$?; exit "$rc"' >"$home/fresh.log" 2>&1; then
    fail "an agy process with no hook run acquired the lock"
  fi
  assert_contains "$(cat "$home/fresh.log")" "no Firstmate workspace hook has run in this agy process" \
    "the no-hook refusal was not reported"
  [ ! -e "$home/state/.lock" ] || fail "a refused agy acquisition wrote the lock"

  # Session A holds the lock and stays alive until released.
  cat > "$home/session-a.sh" <<'SH'
set -eu
"$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
"$FM_HOME/bin/fm-lock.sh" >/dev/null
printf '%s\n' "$$" > "$FM_HOME/a.ready"
while [ ! -e "$FM_HOME/a.release" ]; do sleep 0.1; done
SH
  "$home/agy" "$home/session-a.sh" &
  local a_pid=$! i
  trap 'kill "$a_pid" 2>/dev/null || true; wait "$a_pid" 2>/dev/null || true' EXIT
  for ((i=0; i<100; i++)); do [ -s "$home/a.ready" ] && break; sleep 0.1; done
  [ -s "$home/a.ready" ] || fail "session A never took the lock"

  # Session B opens while A is still alive, then takes over once A exits.
  cat > "$home/session-b.sh" <<'SH'
set -eu
set -o pipefail
a=$(cat "$FM_HOME/a.ready")
"$AGY_ADAPTER" <<< "$AGY_START" >/dev/null
[ "$(cat "$FM_STATE_OVERRIDE/.lock")" = "$a" ]
[ -f "$FM_STATE_OVERRIDE/.agy-hook.$$" ]
[ ! -e "$FM_STATE_OVERRIDE/.session-start-complete" ]
if "$FM_HOME/bin/fm-lock.sh" >/dev/null 2>&1; then exit 1; fi
[ "$(cat "$FM_STATE_OVERRIDE/.lock")" = "$a" ]
touch "$FM_HOME/a.release"
while kill -0 "$a" 2>/dev/null; do sleep 0.1; done
"$FM_HOME/bin/fm-lock.sh" >/dev/null
[ "$(cat "$FM_STATE_OVERRIDE/.lock")" = "$$" ]
"$AGY_ADAPTER" <<< "$AGY_STOP" | jq -e '.decision == "continue"' >/dev/null
SH
  fm_run_timed 60 "$home/agy" "$home/session-b.sh" \
    || fail "an overlapped agy session could not take the lock in place after the older session exited"
  wait "$a_pid" 2>/dev/null || true
  trap - EXIT

  # A conversation resumed in a new process reclaims the dead owner's lock
  # after a run_command PreToolUse event.
  fm_run_timed 20 "$home/agy" -c '
    set -euo pipefail
    "$AGY_ADAPTER" <<< "$AGY_STOP" >/dev/null
    if "$FM_HOME/bin/fm-lock.sh" >/dev/null 2>&1; then exit 1; fi
    for tool in invoke_subagent define_subagent; do
      jq --arg tool "$tool" ".toolCall.name=\$tool" <<< "$AGY_PRETOOL" | "$AGY_ADAPTER" >/dev/null
      if "$FM_HOME/bin/fm-lock.sh" >/dev/null 2>&1; then exit 1; fi
    done
    TZ=PST8 "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
    TZ=UTC0 "$FM_HOME/bin/fm-lock.sh" >/dev/null
    [ "$(cat "$FM_STATE_OVERRIDE/.lock")" = "$$" ]' \
    || fail "run_command PreToolUse should let the resumed agy process reclaim the lock across time zones"

  # A symlinked state directory works with the same proof-file checks.
  ln -s "$home/state" "$home/state-link" || fail "could not link the fixture state directory"
  FM_STATE_OVERRIDE="$home/state-link" fm_run_timed 20 "$home/agy" -c '
    set -euo pipefail
    proof="$FM_STATE_OVERRIDE/.agy-hook.$$"
    refused() { if "$FM_HOME/bin/fm-lock.sh" >/dev/null 2>&1; then exit 1; fi; [ "$(cat "$FM_STATE_OVERRIDE/.lock")" != "$$" ]; }
    start=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$$" | tr -s " " | sed "s/^ //; s/ $//")
    printf "pid=%s\nstart=%s\n" 1 "$start" > "$proof"; refused
    printf "pid=%s\nstart=%s\n" "$$" "Thu Jan  1 00:00:00 1970" > "$proof"; refused
    printf "garbage\n" > "$proof"; refused
    printf "pid=%s\nstart=%s\n" "$$" "$start" > "$FM_HOME/real.proof"
    for target in "$FM_HOME/real.proof" "$FM_HOME/missing.proof"; do
      rm -f "$proof"; ln -s "$target" "$proof"; refused
      "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
      [ "$(readlink "$proof")" = "$target" ]; refused
      "$AGY_ADAPTER" <<< "$AGY_START" |
        jq -e ".injectSteps[0].systemMessage.systemMessage | contains(\"no Firstmate workspace hook has run in this agy process\")" >/dev/null
      [ "$(readlink "$proof")" = "$target" ]; refused
    done
    [ ! -e "$FM_HOME/missing.proof" ]
    rm -f "$proof"; mkdir "$proof"; refused; rmdir "$proof"
    "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
    [ -f "$FM_HOME/state/.agy-hook.$$" ]
    "$FM_HOME/bin/fm-lock.sh" >/dev/null
    [ "$(cat "$FM_HOME/state/.lock")" = "$$" ]' \
    || fail "the symlinked state directory should accept only a valid hook proof"

  fm_run_timed 20 "$home/agy" -c '
    set -eu
    lock="$FM_STATE_OVERRIDE/.lock"
    proof="$FM_STATE_OVERRIDE/.agy-hook.$$"
    printf "%s\n" "$$" > "$lock"
    for old_proof in absent stale; do
      if [ "$old_proof" = stale ]; then
        printf "pid=%s\nstart=Thu Jan 1 00:00:00 1970\n" "$$" > "$proof"
      fi
      if "$FM_HOME/bin/fm-lock.sh" >"$FM_HOME/recycled.log" 2>&1; then exit 1; fi
      grep -q "no Firstmate workspace hook has run in this agy process" "$FM_HOME/recycled.log"
      if "$FM_HOME/bin/fm-watch-arm.sh" --stop >"$FM_HOME/recycled-watch.log" 2>&1; then exit 1; fi
      grep -q "agy does not own" "$FM_HOME/recycled-watch.log"
    done
    "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
    "$FM_HOME/bin/fm-watch-arm.sh" --stop >"$FM_HOME/recycled-watch.log" 2>&1
    grep -qx "watcher: none running" "$FM_HOME/recycled-watch.log"
    "$FM_HOME/bin/fm-lock.sh" >/dev/null
    [ "$(cat "$lock")" = "$$" ]' \
    || fail "a recycled agy lock PID should require current hook proof to acquire the lock or control the watcher"

  # A gate agent, a worker, another workspace, and a linked worktree never
  # record a primary hook proof.
  "$home/agy" -c '
    set -euo pipefail
    env -u FM_GATE_REFUSE_BYPASS NO_MISTAKES_GATE=1 "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
    FM_TASK_ID=worker "$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null
    jq ".cwd=\"/\"" <<< "$AGY_PRETOOL" | "$AGY_ADAPTER" >/dev/null
    [ ! -e "$FM_STATE_OVERRIDE/.agy-hook.$$" ]' \
    || fail "an ineligible PreToolUse recorded a primary hook proof"
  repo="$TMP_ROOT/reacquire-repo"
  wt="$TMP_ROOT/reacquire-wt"
  if ! { git init -q "$repo" &&
    git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init &&
    git -C "$repo" worktree add -q "$wt"; }; then
    fail "could not create the linked worktree fixture"
  fi
  mkdir -p "$wt/state"
  touch "$wt/AGENTS.md"
  ln -s "$ROOT/bin" "$wt/bin"
  FM_HOME="$wt" FM_ROOT_OVERRIDE="$wt" FM_STATE_OVERRIDE="$wt/state" \
    AGY_PRETOOL="$(jq --arg cwd "$wt" '.cwd=$cwd' <<< "$AGY_PRETOOL")" \
    "$home/agy" -c '"$AGY_ADAPTER" <<< "$AGY_PRETOOL" >/dev/null; :'
  [ -z "$(find "$wt/state" -name '.agy-hook.*' -print)" ] \
    || fail "a linked worktree PreToolUse recorded a primary hook proof"
  pass "agy hook proof lets an overlapped or resumed session take a free lock and refuses everything else"
)

test_agy_split_home_installs_a_regular_hook_file() {
  local shared home
  shared="$TMP_ROOT/install-store/firstmate"
  home="$TMP_ROOT/install-home"
  mkdir -p "$shared"/{bin,docs,.agents/skills,.claude,.codex}
  git -C "$shared" init -q || fail "could not initialize the shared install fixture"
  git -C "$shared" config remote.origin.url https://github.com/runkaiz/firstmate-lite.git
  touch "$shared"/{AGENTS.md,.claude/settings.json,.codex/hooks.json}
  ln -s ../.agents/skills "$shared/.claude/skills"
  cp "$ROOT/.agents/hooks.json" "$shared/.agents/hooks.json"
  XDG_DATA_HOME="$TMP_ROOT/install-store" "$ROOT/bin/fm-install.sh" "$home" >/dev/null \
    || fail "could not install the split-home fixture"

  [ -f "$home/.agents/hooks.json" ] && [ ! -L "$home/.agents/hooks.json" ] \
    || fail "agy only discovers a regular workspace hook file"
  jq -e '.["firstmate-primary"] | has("SessionStart") and has("PreToolUse") and has("Stop")' \
    "$home/.agents/hooks.json" >/dev/null || fail "the installed hook registration is incomplete"
  printf '%s\n' '{"operator":{"enabled":false}}' > "$home/.agents/hooks.json"
  XDG_DATA_HOME="$TMP_ROOT/install-store" "$ROOT/bin/fm-install.sh" "$home" >/dev/null \
    || fail "could not repeat the split-home installation"
  jq -e '. == {"operator":{"enabled":false}}' "$home/.agents/hooks.json" >/dev/null \
    || fail "installation replaced the operator's hook configuration"
  pass "fm-install: a split home receives a regular agy hook file and preserves existing hooks"
}

test_agy_control_mechanics_are_the_verified_ones() {
  fm_control_harness_supported agy || fail "agy must be a supported control harness"
  [ "$(fm_control_harness_family agy)" = agy ] || fail "agy must map to its own family"
  fm_control_harness_supports_kind agy scout || fail "agy must run scouts"
  fm_control_harness_supports_kind agy ship || fail "agy must run ships"
  fm_control_harness_supports_kind agy legacy \
    && fail "agy must refuse an unsupported kind" || true
  [ "$(fm_control_interrupt_key agy)" = Escape ] || fail "agy must interrupt on Escape"
  [ "$(fm_control_interrupt_repeat agy)" = 1 ] || fail "agy must interrupt on a single press"
  [ -z "$(fm_control_interrupt_clear_key agy)" ] || fail "agy must need no clear key"
  [ "$(fm_control_exit_command agy)" = /quit ] || fail "agy must exit on /quit"
  pass "fm-control-lib: agy mechanics are Escape once, no clear key, and /quit"
}

test_agy_busy_tail_needs_the_pinned_status_row() {
  printf 'working\nesc to cancel\n' | fm_busy_agy_tail_busy \
    || fail "the esc-to-cancel status row must read busy"
  printf 'working\n  Generating...\n' | fm_busy_agy_tail_busy \
    && fail "the free-floating Generating word alone must not read busy" || true
  printf 'Generating report...\ndone\n? for shortcuts\n>\n' | fm_busy_agy_tail_busy \
    && fail "echoed worker output naming Generating must not read busy" || true
  printf 'idle\n? for shortcuts\n>\n' | fm_busy_agy_tail_busy \
    && fail "an idle footer must not read busy" || true
  printf 'Generating report...\ndone\n? for shortcuts\n>\n' | fm_busy_lines_match agy \
    && fail "the delivery guard must not acknowledge on echoed Generating output" || true
  FM_BUSY_AGY_REGEX='idle' bash -c '. "$0/bin/fm-busy-lib.sh"; printf "idle\n" | fm_busy_agy_tail_busy' "$ROOT" \
    && fail "an environment override must not change the agy busy signature" || true
  pass "fm-busy-lib: only the pinned esc-to-cancel row carries the agy busy verdict"
}

# A turn running with queued messages replaces `esc to cancel` with the queued
# row while Herdr reads idle, so the queued row and the multi-step progress row
# are independent busy signals: each frame below drops one, and the verdict
# survives losing either.
test_agy_busy_tail_survives_losing_one_signal() {
  local queued steps both statedir verdict
  queued=$'  Reading the design notes\n>\n──── ctx 66% ──\nPress up to edit queued messages'
  steps=$'✻ 0/5 steps · Reading file...\n>\n──── ctx 66% ──\n? for shortcuts'
  both=$'∙ 2/6 steps · Running command...\n  ▸ : Firstmate instruction waiting\n>\n──── ctx 66% ──\nPress up to edit queued messages'
  printf '%s\n' "$queued" | grep -q 'steps ·' && fail "the queued-only frame must not carry a steps row" || true
  printf '%s\n' "$steps" | grep -qi 'queued messages\|esc to cancel' && fail "the steps-only frame must not carry a status-row signal" || true
  printf '%s\n' "$queued" | fm_busy_agy_tail_busy || fail "the queued-messages status row alone must read busy"
  printf '%s\n' "$steps" | fm_busy_agy_tail_busy || fail "a multi-step progress row alone must read busy"
  printf '%s\n' "$both" | fm_busy_agy_tail_busy || fail "a frame with both signals must read busy"
  printf '%s\n' '- 2/6 steps · completed' '>' '──── ctx 66% ──' '? for shortcuts' \
    | fm_busy_agy_tail_busy && fail "a transcript list item was mistaken for a progress row" || true
  printf '%s\n' '✻ 2/6 steps · quoted progress' 'The migration finished.' '>' '──── ctx 66% ──' '? for shortcuts' \
    | fm_busy_agy_tail_busy && fail "a transcript progress glyph away from the composer read busy" || true
  printf '%s\n' 'Press up to edit queued messages' '>' '──── ctx 66% ──' '? for shortcuts' \
    | fm_busy_agy_tail_busy && fail "the queue hint in the transcript read busy" || true
  printf 'echo 2/6 steps · done\n? for shortcuts\n>\n' | fm_busy_agy_tail_busy \
    && fail "worker prose naming steps must not read busy" || true
  printf 'notes about queued messages: press up to edit queued messages later\n? for shortcuts\n' | fm_busy_agy_tail_busy \
    && fail "prose quoting the queued-messages hint mid-line must not read busy" || true
  printf '⠏  Running command... 9s\n? for shortcuts\n>\n' | fm_busy_agy_tail_busy \
    && fail "the free-floating Running command spinner alone must not read busy" || true
  statedir="$TMP_ROOT/classify-queued"; mkdir -p "$statedir"
  verdict=$(fm_busy_classify '' fake:w1:p1 agy agy-queued "$statedir" "$queued")
  [ "$verdict" = "busy agy-regex" ] || fail "a queued-messages frame must classify busy agy-regex, got '$verdict'"
  pass "fm-busy-lib: agy reads busy on the queued-messages row or a steps row, each surviving the other's loss"
}

# agy 1.6.1 ends its turn between steps while a background task runs: the
# status row reads `? for shortcuts` and Herdr reads idle, and only the task
# panel shows work under way. That is background evidence, never a busy turn.
test_agy_background_task_panel() {
  local frame
  frame=$'  Waiting for step 2 (sleep 25; echo two) to finish.\n────────────────\n>\n──── ctx 4% ──\n  ● [13:23:15] sleep 25; echo two running\n────────────────\n? for shortcuts            auto · Gemini Neon · xhigh · 1 task(s) · /tasks'
  printf '%s\n' "$frame" | fm_busy_agy_tail_background || fail "a running task-panel row must read as a background step"
  printf '%s\n' "$frame" | fm_busy_agy_tail_busy && fail "a background step must not read as a busy turn" || true
  printf '%s\n' '- [13:23:15] migration still running' '────────' '>' '──── ctx 4% ──' '? for shortcuts' \
    | fm_busy_agy_tail_background && fail "a timestamped transcript row above the composer was mistaken for a panel" || true
  printf '%s\n' '>' '──── ctx 4% ──' '? for shortcuts' '● [13:23:15] job running' \
    | fm_busy_agy_tail_background && fail "a row below the footer was mistaken for a panel" || true
  printf '%s\n' '>' '──── ctx 4% ──' '● [13:23:15] job finished' '────────' '? for shortcuts' \
    | fm_busy_agy_tail_background && fail "a finished task row must not read as a background step" || true
  pass "fm-busy-lib: an agy task-panel running row is background-step evidence, not a busy turn"
}

test_agy_busy_signatures_are_harness_scoped() {
  printf 'esc to cancel\n' | fm_busy_lines_match agy \
    || fail "harness=agy must match its own esc token"
  printf 'esc to cancel\n' | fm_busy_lines_match grok \
    && fail "harness=grok must never borrow agy's esc token" || true
  printf 'Ctrl+c:cancel\n' | fm_busy_lines_match agy \
    && fail "harness=agy must never borrow grok's token" || true
  printf 'esc to cancel\n' | fm_busy_lines_match kimi \
    && fail "harness=kimi must never borrow agy's token" || true
  printf 'esc to cancel\n' | fm_busy_lines_match spaceship \
    && fail "an unverified harness must match nothing" || true
  pass "fm-composer-lib: agy delivery signatures never cross harnesses"
}

test_agy_classify_reports_unknown_when_the_marker_scrolls_out() {
  local statedir busy idle
  statedir="$TMP_ROOT/classify"; mkdir -p "$statedir"
  busy=$(fm_busy_classify herdr fake:w1:p1 agy agy-case-1 "$statedir" 'turn running
esc to cancel                                                           Gemini 3.8 Flash · low')
  [ "$busy" = "busy agy-regex" ] || fail "a busy tail must classify busy agy-regex, got '$busy'"
  idle=$(fm_busy_classify herdr fake:w1:p1 agy agy-case-2 "$statedir" 'reply landed
? for shortcuts                                                         Gemini 3.8 Flash · low')
  [ "$idle" = "unknown agy-regex" ] || fail "a scrolled-out marker must classify unknown, got '$idle'"
  pass "fm-busy-lib: agy classifies busy on its marker and unknown without it"
}

test_agy_process_identity_names_the_native_binary_an_agent() {
  local got
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-backend.sh"
  fm_backend_source herdr || fail "fm_backend_source herdr failed"
  got=$(fm_agent_process_classify_name agy)
  [ "$got" = agent ] || fail "process liveness must read the agy binary as an agent, got '$got'"
  got=$(fm_agent_process_classify_name magyk)
  [ "$got" = other ] || fail "process liveness must not read magyk as an agent, got '$got'"
  got=$(fm_agent_process_classify_name bash)
  [ "$got" = shell ] || fail "process liveness must still read bash as a shell, got '$got'"
  pass "bin/fm-agent-process-lib.sh: agy is an agent, fragments are not"
}

# Canned `pane process-info` bodies for the herdr fixtures. The shared
# exit-detection contract proves a registered agent at process level before
# trusting it (bin/backends/herdr.sh fm_backend_herdr_pane_process_state), so
# every registered-status fixture pairs its `agent get` body with a process
# view. The agy-shaped body names the foreground process exactly `agy`, which
# is the same identity surface the process liveness probe and the ancestry
# detector use - no real agy process is needed because the foreground branch
# answers before the descendant walk touches the process table.
agy_herdr_process_info_body() {  # <shell-pid> <foreground-name> -> JSON
  printf '%s\n' "{\"result\":{\"type\":\"pane_process_info\",\"process_info\":{\"pane_id\":\"w9:p1\",\"shell_pid\":$1,\"foreground_processes\":[{\"pid\":$(( $1 + 1 )),\"name\":\"$2\",\"argv\":[\"$2\",\"--prompt-interactive\"],\"argv0\":\"$2\",\"cmdline\":\"$2 --prompt-interactive\"}]}}}"
}

agy_herdr_agent_state() {  # <fixture-dir> -> verdict; logs every CLI call
  local dir=$1
  : > "$dir/calls.log"
  AGY_FIX_RESP="$dir/agent-get.json" AGY_FIX_PROC="$dir/process-info.json" \
    AGY_FIX_LOG="$dir/calls.log" bash -c '
    . "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_presence_state() { printf "present"; }
    fm_backend_herdr_cli() {
      printf "%s\n" "$*" >> "$AGY_FIX_LOG"
      case "$*" in
        *"agent get"*) cat "$AGY_FIX_RESP" ;;
        *"pane process-info"*) cat "$AGY_FIX_PROC" ;;
        *) exit 0 ;;
      esac
    }
    fm_backend_herdr_pane_agent_state testsession w9:p1' "$ROOT" 2>&1
}

test_herdr_done_with_live_registry_stays_live() {
  local dir out
  dir="$TMP_ROOT/herdr-done"; mkdir -p "$dir"
  printf '%s\n' '{"result":{"agent":{"agent":"agy","agent_status":"done","pane_id":"w9:p1"}}}' > "$dir/agent-get.json"
  agy_herdr_process_info_body 424242 agy > "$dir/process-info.json"
  out=$(agy_herdr_agent_state "$dir")
  [ "$out" = live ] || fail "a registered done status with an agy process view must stay live, got '$out'"
  grep -q "process-info" "$dir/calls.log" \
    || fail "the shared contract proves a registered agent at process level; the verdict trusted the registration alone"
  out=$(AGY_FIX_RESP="$dir/agent-get.json" AGY_FIX_PROC="$dir/process-info.json" AGY_FIX_LOG="$dir/calls.log" bash -c '
    . "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_presence_state() { printf "present"; }
    fm_backend_herdr_cli() {
      case "$*" in
        *"agent get"*) cat "$AGY_FIX_RESP" ;;
        *"pane process-info"*) cat "$AGY_FIX_PROC" ;;
        *) exit 0 ;;
      esac
    }
    fm_backend_herdr_tab_is_husk testsession w9:p1 && printf husk || printf refused' "$ROOT" 2>&1)
  [ "$out" = refused ] || fail "a live pane must refuse husk replacement, got '$out'"
  pass "herdr exit detection: done with a live registry and an agy process view stays live and refuses replacement"
}

test_herdr_registered_status_over_a_shell_only_pane_is_stale_not_live() {
  local dir out shell_pid
  dir="$TMP_ROOT/herdr-stale"; mkdir -p "$dir"
  # The descendant walk reads the REAL process table, so the canned pane shell
  # must be a process this test owns and can prove alive: a short-lived sleep.
  sleep 30 & shell_pid=$!
  printf '%s\n' '{"result":{"agent":{"agent":"agy","agent_status":"done","pane_id":"w9:p1"}}}' > "$dir/agent-get.json"
  agy_herdr_process_info_body "$shell_pid" bash > "$dir/process-info.json"
  out=$(agy_herdr_agent_state "$dir")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = stale-agent ] || fail "a registered status over a proven shell-only pane must read stale-agent, got '$out'"
  out=$(AGY_FIX_RESP="$dir/agent-get.json" AGY_FIX_PROC="$dir/process-info.json" AGY_FIX_LOG="$dir/calls.log" bash -c '
    . "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_presence_state() { printf "present"; }
    fm_backend_herdr_cli() {
      case "$*" in
        *"agent get"*) cat "$AGY_FIX_RESP" ;;
        *"pane process-info"*) cat "$AGY_FIX_PROC" ;;
        *) exit 0 ;;
      esac
    }
    fm_backend_herdr_tab_is_husk testsession w9:p1 && printf husk || printf refused' "$ROOT" 2>&1)
  [ "$out" = refused ] || fail "a stale registration must still refuse husk replacement, got '$out'"
  pass "herdr exit detection: a registered status over a shell-only pane is stale-agent and still refuses closing"
}

test_herdr_shell_first_with_live_registry_stays_live() {
  local dir out
  dir="$TMP_ROOT/herdr-idle"; mkdir -p "$dir"
  printf '%s\n' '{"result":{"agent":{"agent":"agy","agent_status":"idle","pane_id":"w9:p1"}}}' > "$dir/agent-get.json"
  # The pane shell is present in the process view too (shell_pid), but the
  # foreground names agy: the verified harness identity outranks shell-first
  # ranking, and the shared contract's process proof is satisfied.
  agy_herdr_process_info_body 424242 agy > "$dir/process-info.json"
  out=$(agy_herdr_agent_state "$dir")
  [ "$out" = live ] || fail "a registered idle status with an agy foreground must stay live, got '$out'"
  grep -q "process-info" "$dir/calls.log" \
    || fail "the shared contract proves a registered agent at process level; the verdict trusted the registration alone"
  pass "herdr exit detection: a registered pane with an agy foreground stays live however its shell ranks"
}

test_herdr_lone_unregistered_pane_is_agent_free() {
  local dir out
  dir="$TMP_ROOT/herdr-gone"; mkdir -p "$dir"
  printf '%s\n' '{"error":{"code":"agent_not_found","message":"agent target w9:p1 not found"}}' > "$dir/agent-get.json"
  out=$(agy_herdr_agent_state "$dir")
  [ "$out" = no-agent ] || fail "an unregistered pane must read no-agent, got '$out'"
  out=$(AGY_FIX_RESP="$dir/agent-get.json" AGY_FIX_LOG="$dir/calls.log" bash -c '
    . "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_presence_state() { printf "present"; }
    fm_backend_herdr_cli() {
      case "$*" in *"agent get"*) cat "$AGY_FIX_RESP" ;; *) exit 0 ;; esac
    }
    fm_backend_herdr_tab_is_husk testsession w9:p1 && printf husk || printf refused' "$ROOT" 2>&1)
  [ "$out" = husk ] || fail "an agent-free pane must allow husk replacement, got '$out'"
  pass "herdr exit detection: only a positively unregistered pane is agent-free"
}

test_herdr_malformed_and_failed_reads_stay_unknown() {
  local dir out
  dir="$TMP_ROOT/herdr-malformed"; mkdir -p "$dir"
  printf '%s\n' '{not json at all' > "$dir/agent-get.json"
  out=$(agy_herdr_agent_state "$dir")
  [ "$out" = unknown ] || fail "a malformed registry response must read unknown, got '$out'"
  dir="$TMP_ROOT/herdr-failed"; mkdir -p "$dir"
  printf '%s\n' '{"result":{}}' > "$dir/agent-get.json"
  export AGY_FIX_FAIL=1
  out=$(AGY_FIX_RESP="$dir/agent-get.json" AGY_FIX_LOG="$dir/calls.log" bash -c '
    . "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_presence_state() { printf "present"; }
    fm_backend_herdr_cli() {
      printf "%s\n" "$*" >> "$AGY_FIX_LOG"
      case "$*" in *"agent get"*) [ "${AGY_FIX_FAIL:-0}" = 1 ] && exit 3; cat "$AGY_FIX_RESP" ;; *) exit 0 ;; esac
    }
    fm_backend_herdr_pane_agent_state testsession w9:p1' "$ROOT" 2>&1)
  unset AGY_FIX_FAIL
  [ "$out" = unknown ] || fail "a failed registry query must read unknown, got '$out'"
  pass "herdr exit detection: malformed and failed reads stay unknown"
}

make_agy_trust_case() {  # <name> -> "<case>|<proj>|<wt>|<home>"
  local name=$1 case_dir proj wt home
  case_dir="$TMP_ROOT/trust-$name"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  home="$case_dir/home"
  mkdir -p "$home"
  fm_git_worktree "$proj" "$wt" "wt-trust-$name"
  printf '%s|%s|%s|%s\n' "$case_dir" "$proj" "$wt" "$home"
}

read_agy_trust_case() {
  IFS='|' read -r CASE_DIR PROJ_DIR WT_DIR HOME_DIR <<EOF
$1
EOF
}

run_agy_trust() {  # <home> <worktree> <project>
  HOME="$1" "$TRUST" "$2" "$3" 2>&1
}

test_agy_trust_registers_the_logical_and_resolved_worktree_paths() {
  local rec store out link
  rec=$(make_agy_trust_case fresh)
  read_agy_trust_case "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  mkdir -p "$(dirname "$store")"
  printf '%s\n' '{"model":"Gemini 3.8 Flash (High)","allowNonWorkspaceAccess":true,"trustedWorkspaces":["/home/someone/elsewhere"]}' > "$store"
  link="$CASE_DIR/wt-link"
  ln -s "$WT_DIR" "$link"
  out=$(run_agy_trust "$HOME_DIR" "$link" "$PROJ_DIR") || fail "a fresh linked worktree must be trusted: $out"
  assert_agy_trusted "$store" "$link" "the logical (symlinked) pane path agy compares against was not registered"
  assert_agy_trusted "$store" "$WT_DIR" "the resolved worktree path was not registered alongside the logical one"
  assert_agy_trusted "$store" "/home/someone/elsewhere" "registration dropped an existing trustedWorkspaces entry"
  [ "$(agy_store_value "$store" model)" = '"Gemini 3.8 Flash (High)"' ] \
    || fail "registration did not preserve an unrelated store key"
  [ "$(agy_store_value "$store" allowNonWorkspaceAccess)" = true ] \
    || fail "registration did not preserve an unrelated boolean key"
  out=$(run_agy_trust "$HOME_DIR" "$link" "$PROJ_DIR") || fail "repeat registration must succeed: $out"
  [ "$(agy_trusted_paths "$store" | grep -Fcx "$WT_DIR")" -eq 1 ] \
    || fail "repeat registration duplicated the worktree entry"
  pass "fm-agy-trust.sh: registers the logical and resolved worktree paths and preserves the store"
}

test_agy_trust_creates_a_missing_store() {
  local rec store out
  rec=$(make_agy_trust_case nostore)
  read_agy_trust_case "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  out=$(run_agy_trust "$HOME_DIR" "$WT_DIR" "$PROJ_DIR") || fail "a missing store must be created: $out"
  [ -f "$store" ] || fail "no settings store was created at $store"
  assert_agy_trusted "$store" "$WT_DIR" "the worktree was not registered in the created store"
  pass "fm-agy-trust.sh: creates agy's settings store when none exists"
}

test_agy_trust_refuses_out_of_scope_paths() {
  local rec store out rc plain before after
  rec=$(make_agy_trust_case scope)
  read_agy_trust_case "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  mkdir -p "$(dirname "$store")"
  printf '%s\n' '{"trustedWorkspaces":[]}' > "$store"
  rc=0; out=$(run_agy_trust "$HOME_DIR" "$PROJ_DIR" "$PROJ_DIR") || rc=$?
  [ "$rc" -ne 0 ] || fail "the primary checkout must be refused"
  assert_contains "$out" "primary checkout" "primary-checkout refusal lacked its reason"
  assert_agy_not_trusted "$store" "$PROJ_DIR" "a refused primary checkout was still registered"
  rc=0; out=$(run_agy_trust "$HOME_DIR" "$HOME_DIR" "$PROJ_DIR") || rc=$?
  [ "$rc" -ne 0 ] || fail "the home directory must be refused"
  assert_agy_not_trusted "$store" "$HOME_DIR" "a refused home directory was still registered"
  plain="$CASE_DIR/plain"; mkdir -p "$plain"
  rc=0; out=$(run_agy_trust "$HOME_DIR" "$plain" "$PROJ_DIR") || rc=$?
  [ "$rc" -ne 0 ] || fail "a plain directory must be refused"
  assert_agy_not_trusted "$store" "$plain" "a refused plain directory was still registered"
  rc=0; out=$(run_agy_trust "$HOME_DIR" "$WT_DIR/.git" "$PROJ_DIR") || rc=$?
  [ "$rc" -ne 0 ] || fail "a path below the worktree root must be refused"
  printf '%s\n' '{not json' > "$store"
  before=$(cat "$store")
  rc=0; out=$(run_agy_trust "$HOME_DIR" "$WT_DIR" "$PROJ_DIR") || rc=$?
  [ "$rc" -ne 0 ] || fail "an unparseable store must be refused"
  after=$(cat "$store")
  [ "$before" = "$after" ] || fail "an unparseable store was rewritten"
  pass "fm-agy-trust.sh: refuses every out-of-scope path and never rewrites a broken store"
}

# The fake herdr's hook renders an agy-shaped screen that advances through
# launched -> (trust dialog ->) busy as the real spawn drives it, so the launch
# command, the pre-registration, the single Enter that answers a dialog, and
# the readiness gate are exercised through their real code paths. Whether the
# dialog renders is decided the way agy decides it: the pane path is looked up
# in the trustedWorkspaces array of the store the spawn just wrote.
# FM_FAKE_AGY_IGNORE_TRUST=1 models a vendor that stopped honouring the store;
# FM_FAKE_AGY_ASSUME_TRUSTED=1 models a pane that never shows the dialog even
# though firstmate could not register the path (a busy verdict with no proof
# of where the turn runs);
# FM_FAKE_AGY_RACE=1 models Herdr's native busy verdict rendering one capture
# before the dialog paints; FM_FAKE_AGY_ANSWER=stuck models a dialog whose
# answer never turns into a busy turn. Every herdr call is appended to
# FM_FAKE_AGY_CALL_LOG.
make_agy_fakebin() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_test_fake_herdr "$fakebin"
  cat > "$fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FM_FAKE_AGY_CALL_LOG"
state=$(cat "$FM_FAKE_AGY_STATE" 2>/dev/null || true)
fake_screen() {
  case "$state" in
    dialog)
      printf 'Accessing workspace:\n\n%s\n\nDo you trust the contents of this project?\n\nAntigravity CLI requires permission to read, edit, and execute files here.\n\n> Yes, I trust this folder\n  No, exit\n' "$FM_FAKE_AGY_PANE_PATH"
      ;;
    busy)
      printf 'Generating...\n└ Tip: press f to see the full diff.\n\nesc to cancel                                Gemini 3.8 Flash · low\n'
      ;;
    racing)
      printf 'esc to cancel                                Gemini 3.8 Flash · low\n'
      printf 'dialog\n' > "$FM_FAKE_AGY_STATE"
      ;;
    *)
      printf 'shell starting\n$ \n'
      ;;
  esac
}
fake_path_trusted() {
  [ "${FM_FAKE_AGY_ASSUME_TRUSTED:-0}" = 1 ] && return 0
  [ "${FM_FAKE_AGY_IGNORE_TRUST:-0}" = 1 ] && return 1
  node -e 'const fs=require("node:fs");let j={};try{j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));}catch(e){process.exit(1);}process.exit(Array.isArray(j.trustedWorkspaces)&&j.trustedWorkspaces.includes(process.argv[2])?0:1);' \
    "$FM_FAKE_AGY_SETTINGS" "$FM_FAKE_AGY_PANE_PATH"
}
case "${1:-} ${2:-}" in
  "pane read") fake_screen > "$FM_FAKE_HERDR_SCREEN" ;;
  "pane send-text")
    text=${4:-}
    case "$text" in
      ". '"*"'") staged=${text#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || text=$(cat "$staged") ;;
    esac
    case "$text" in
      *--prompt-interactive*)
        printf '%s\n' "$text" >> "$FM_FAKE_AGY_LAUNCH_LOG"
        printf 'launched\n' > "$FM_FAKE_AGY_STATE"
        ;;
    esac
    ;;
  "pane send-keys")
    case "${4:-}" in
      enter|Enter)
        case "$state" in
          launched)
            if fake_path_trusted; then
              printf 'busy\n' > "$FM_FAKE_AGY_STATE"
            elif [ "${FM_FAKE_AGY_RACE:-0}" = 1 ]; then
              printf 'racing\n' > "$FM_FAKE_AGY_STATE"
            else
              printf 'dialog\n' > "$FM_FAKE_AGY_STATE"
            fi
            ;;
          dialog)
            if [ "${FM_FAKE_AGY_ANSWER:-works}" = works ]; then
              printf 'busy\n' > "$FM_FAKE_AGY_STATE"
            fi
            ;;
        esac
        ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/.herdr-hook"
  cat > "$fakebin/agy" <<'SH'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = models ]; then
  if [ "${FM_FAKE_AGY_MODELS_FAIL:-0}" = 1 ]; then exit 3; fi
  if [ "${FM_FAKE_AGY_MODELS_HANG:-0}" = 1 ]; then cat > /dev/null; sleep 30; exit 0; fi
  printf 'gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n'
  printf 'gemini-3.8-flash-medium\tGemini 3.8 Flash (Medium)\n'
  printf 'gemini-3.8-flash-low\tGemini 3.8 Flash (Low)\n'
  exit 0
fi
echo "fake agy must never execute" >&2
exit 9
SH
  chmod +x "$fakebin/agy"
  fm_fake_exit0 "$fakebin" gh-axi gh
  printf '%s\n' "$fakebin"
}

make_agy_spawn_case() {
  local name=$1 id=$2 case_dir home proj wt fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt=$(fm_test_native_wt "$home" "$id")
  fakebin=$(make_agy_fakebin "$case_dir/fake")
  mkdir -p "$home/data/$id" "$home/projects" "$home/state" "$home/config"
  cat > "$home/data/$id/brief.md" <<'EOF'
# Task
## Captain's intent
Exercise Antigravity dispatch.

## Firstmate spec
Verify launch and delivery behavior.
EOF
  fm_test_spawn_home "$home" agy
  mkdir -p "$home/.gemini/antigravity-cli"
  printf '%s\n' '{"model":"Gemini 3.8 Flash (High)","trustedWorkspaces":["/home/someone/elsewhere"]}' \
    > "$home/.gemini/antigravity-cli/settings.json"
  fm_test_spawn_project "$proj"
  touch "$home/state/.last-watcher-beat"
  : > "$case_dir/launch.log"
  : > "$case_dir/herdr-calls.log"
  : > "$case_dir/agy.state"
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin"
}

read_agy_spawn_record() {
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR <<EOF
$1
EOF
}

# The spawn drives the real bin/fm-agy-trust.sh and the fake herdr's trust
# lookup under this base PATH, and both read agy's settings store with node,
# which runners do not keep in the system bin dirs. Carry the directory the
# invoking environment resolves node from, the fm-kimi-harness shape.
NODE_BIN=$(command -v node) || fail "test needs node"
NODE_BIN_DIR=$(dirname "$NODE_BIN")
BASE_PATH=${FM_TEST_BASE_PATH:-$NODE_BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin}

run_agy_spawn() {
  local case_dir=$1 home=$2 proj=$3 wt=$4 fakebin=$5 id=$6
  shift 6
  HOME="$home" FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_BACKEND=herdr HERDR_SESSION=fm-test \
    FM_FAKE_AGY_LAUNCH_LOG="$case_dir/launch.log" \
    FM_FAKE_AGY_CALL_LOG="$case_dir/herdr-calls.log" \
    FM_FAKE_HERDR_SCREEN="$case_dir/screen" FM_FAKE_AGY_PANE_PATH="$wt" \
    FM_FAKE_AGY_STATE="$case_dir/agy.state" \
    FM_FAKE_AGY_SETTINGS="$home/.gemini/antigravity-cli/settings.json" \
    FM_FAKE_AGY_MODELS_FAIL="${FM_FAKE_AGY_MODELS_FAIL:-0}" \
    FM_FAKE_AGY_MODELS_HANG="${FM_FAKE_AGY_MODELS_HANG:-0}" \
    FM_FAKE_AGY_IGNORE_TRUST="${FM_FAKE_AGY_IGNORE_TRUST:-0}" \
    FM_FAKE_AGY_ASSUME_TRUSTED="${FM_FAKE_AGY_ASSUME_TRUSTED:-0}" \
    FM_FAKE_AGY_RACE="${FM_FAKE_AGY_RACE:-0}" \
    FM_FAKE_AGY_ANSWER="${FM_FAKE_AGY_ANSWER:-works}" \
    FM_AGY_READY_POLLS=4 FM_AGY_POLL_INTERVAL=0 FM_AGY_MODELS_TIMEOUT=${FM_AGY_MODELS_TIMEOUT:-1} \
    PATH="$fakebin:$BASE_PATH" \
    "$SPAWN" "$id" "$proj" --harness agy --mode no-mistakes --yolo off "$@" 2>&1
}

test_agy_launch_carries_the_brief_with_model_effort_and_autonomy() {
  local id rec out rc launch meta
  id="agy-launch-z1-$$"
  rec=$(make_agy_spawn_case launch "$id")
  read_agy_spawn_record "$rec"
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model gemini-3.8-flash-low --effort low)
  rc=$?
  expect_code 0 "$rc" "agy spawn with a listed model should succeed: $out"
  launch=$(cat "$CASE_DIR/launch.log")
  assert_contains "$launch" "$FAKEBIN_DIR/agy" "agy launch did not pin the resolved absolute binary"
  assert_contains "$launch" "--prompt-interactive" "agy launch did not carry the brief via --prompt-interactive"
  assert_contains "$launch" "--model 'gemini-3.8-flash-low'" "agy launch did not carry the requested model"
  assert_contains "$launch" "--effort 'low'" "agy launch did not carry the requested effort"
  assert_contains "$launch" "--dangerously-skip-permissions" "agy launch omitted unattended autonomy"
  assert_contains "$launch" "env -u CLAUDECODE" "agy launch did not clear the inherited launcher marker"
  assert_not_contains "$launch" "__AGYBIN__" "agy launch left its binary placeholder unsubstituted"
  assert_not_contains "$launch" "__MODELFLAG__" "agy launch left its model placeholder unsubstituted"
  assert_not_contains "$launch" "__BRIEF__" "agy launch left its brief placeholder unsubstituted"
  # shellcheck disable=SC2016 # The worker expands this command.
  assert_grep 'agent-browser --session "$(agent-browser --json false session id --scope worktree --prefix task)"' \
    "$HOME_DIR/data/$id/launch-brief.md" "agy instructions did not name the worker's own browser session"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep 'harness=agy' "$meta" "agy meta did not record its harness"
  assert_grep 'model=gemini-3.8-flash-low' "$meta" "agy meta did not record its model"
  assert_grep 'effort=low' "$meta" "agy meta did not record its effort"
  pass "fm-spawn: agy launch carries brief, model, effort, and autonomy with cleared markers"
}

test_agy_effort_xhigh_is_recorded_but_omitted() {
  local id rec out rc launch meta
  id="agy-xhigh-z2-$$"
  rec=$(make_agy_spawn_case xhigh "$id")
  read_agy_spawn_record "$rec"
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model gemini-3.8-flash-low --effort xhigh)
  rc=$?
  expect_code 0 "$rc" "agy spawn with an unsupported effort should still succeed"
  launch=$(cat "$CASE_DIR/launch.log")
  assert_not_contains "$launch" "--effort" "agy launch passed a known-bad effort value"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep 'effort=xhigh' "$meta" "agy meta did not retain the unsupported effort axis"
  pass "fm-spawn: agy omits xhigh from the launch but records it in task metadata"
}

test_agy_unlisted_model_refuses_before_pane_creation() {
  local id rec out rc
  id="agy-badmodel-z3-$$"
  rec=$(make_agy_spawn_case badmodel "$id")
  read_agy_spawn_record "$rec"
  rc=0
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model gemini-3.8-flash) || rc=$?
  [ "$rc" -ne 0 ] || fail "an unlisted agy model should refuse the spawn"
  assert_contains "$out" "not listed by 'agy models'" "unlisted model refusal lacked its concrete reason"
  [ -s "$CASE_DIR/launch.log" ] && fail "an unlisted model created a launch command" || true
  pass "fm-spawn: an unlisted agy model refuses before pane creation"
}

test_agy_unreachable_listing_launches_unvalidated() {
  local id rec out rc
  id="agy-nolisting-z4-$$"
  rec=$(make_agy_spawn_case nolisting "$id")
  read_agy_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_AGY_MODELS_FAIL=1 run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low) || rc=$?
  expect_code 0 "$rc" "an unreachable model listing must not block the spawn"
  [ -s "$CASE_DIR/launch.log" ] || fail "an unreachable listing produced no launch command"
  assert_contains "$out" "listing is unreachable" "an unreachable listing launched without its notice"
  pass "fm-spawn: an unreachable agy listing establishes nothing and launches"
}

test_agy_hung_listing_is_cut_off_and_launches() {
  local id rec out rc started elapsed
  id="agy-hanglisting-z8-$$"
  rec=$(make_agy_spawn_case hanglisting "$id")
  read_agy_spawn_record "$rec"
  rc=0
  started=$(date +%s)
  out=$(FM_FAKE_AGY_MODELS_HANG=1 run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low) || rc=$?
  elapsed=$(( $(date +%s) - started ))
  expect_code 0 "$rc" "a hung model listing must not block the spawn"
  [ "$elapsed" -lt 20 ] || fail "the model probe was not cut off by its bound (took ${elapsed}s)"
  assert_contains "$out" "did not answer within 1s" "a hung listing launched without its timeout notice"
  [ -s "$CASE_DIR/launch.log" ] || fail "a hung listing produced no launch command"
  assert_contains "$(cat "$CASE_DIR/launch.log")" "--model 'gemini-3.8-flash-low'" \
    "a hung listing dropped the requested model instead of launching it unvalidated"
  pass "fm-spawn: a hung agy listing is cut off by the shared bound and launches unvalidated"
}

test_agy_zero_model_timeout_is_clamped_to_the_default_bound() {
  local id rec out rc started elapsed
  id="agy-zerobound-z14-$$"
  rec=$(make_agy_spawn_case zerobound "$id")
  read_agy_spawn_record "$rec"
  rc=0
  started=$(date +%s)
  out=$(FM_FAKE_AGY_MODELS_HANG=1 FM_AGY_MODELS_TIMEOUT=0 \
    run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low) || rc=$?
  elapsed=$(( $(date +%s) - started ))
  expect_code 0 "$rc" "a hung listing with a zero bound must not block the spawn"
  [ "$elapsed" -lt 25 ] || fail "a zero model bound disabled the deadline (took ${elapsed}s)"
  assert_contains "$out" "did not answer within 15s" \
    "a zero model bound was not clamped to the documented default"
  [ -s "$CASE_DIR/launch.log" ] || fail "a zero model bound produced no launch command"
  pass "fm-spawn: a zero FM_AGY_MODELS_TIMEOUT is clamped to the default bound"
}

# Enter key presses only: shell setup runs through `pane run`, while the
# launch submit and the trust-dialog answer are lone `pane send-keys` Enters.
count_enter_sends() {  # <herdr-call-log>
  grep -c '^pane send-keys [^ ]* [Ee]nter\( \|$\)' "$1" || true
}

# Closing the launched endpoint: the task's own tab goes away. The workspace's
# bootstrap pane (w1:p1) is closed by ordinary workspace setup, so it never counts.
endpoint_closed() {  # <herdr-call-log>
  grep -E '^(tab|pane) close ' "$1" | grep -vq '^pane close w1:p1 '
}

test_agy_fresh_worktree_is_pre_trusted_and_launches_without_a_dialog() {
  local id rec out rc enters store
  id="agy-trust-z9-$$"
  rec=$(make_agy_spawn_case trust "$id")
  read_agy_spawn_record "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model gemini-3.8-flash-low)
  rc=$?
  expect_code 0 "$rc" "an agy spawn into a fresh worktree should succeed"
  assert_contains "$out" "spawned $id harness=agy" "agy spawn did not report success"
  assert_not_contains "$out" "could not pre-register" "a legitimate worktree failed trust pre-registration"
  assert_agy_trusted "$store" "$WT_DIR" "the spawn did not pre-register the worktree in agy's trust store"
  assert_agy_trusted "$store" "/home/someone/elsewhere" "the spawn dropped an existing trustedWorkspaces entry"
  [ "$(agy_store_value "$store" model)" = '"Gemini 3.8 Flash (High)"' ] \
    || fail "the spawn did not preserve an unrelated agy setting"
  [ "$(cat "$CASE_DIR/agy.state")" = busy ] \
    || fail "the spawn reported success before the pane reached a busy turn (state: $(cat "$CASE_DIR/agy.state"))"
  enters=$(count_enter_sends "$CASE_DIR/herdr-calls.log")
  [ "$enters" -eq 1 ] \
    || fail "a pre-trusted worktree must receive only the launch Enter, got $enters Enter sends"
  ! endpoint_closed "$CASE_DIR/herdr-calls.log" \
    || fail "a successful agy spawn must never tear down the endpoint it just launched"
  pass "fm-spawn: agy pre-registers the worktree and launches straight into a busy turn"
}

test_agy_dialog_despite_registration_is_answered_once() {
  local id rec out rc enters
  id="agy-vendor-z10-$$"
  rec=$(make_agy_spawn_case vendor-dialog "$id")
  read_agy_spawn_record "$rec"
  out=$(FM_FAKE_AGY_IGNORE_TRUST=1 run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low)
  rc=$?
  expect_code 0 "$rc" "an agy spawn whose dialog renders despite registration should succeed"
  [ "$(cat "$CASE_DIR/agy.state")" = busy ] \
    || fail "the spawn reported success before the pane reached a busy turn (state: $(cat "$CASE_DIR/agy.state"))"
  enters=$(count_enter_sends "$CASE_DIR/herdr-calls.log")
  [ "$enters" -eq 2 ] \
    || fail "expected exactly one launch Enter plus one trust-dialog Enter, got $enters Enter sends"
  pass "fm-spawn: agy answers a dialog that renders anyway exactly once, then confirms busy"
}

test_agy_unregistered_path_ignores_busy_until_the_dialog_is_answered() {
  local id rec out rc enters store before after
  id="agy-race-z11-$$"
  rec=$(make_agy_spawn_case race "$id")
  read_agy_spawn_record "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  printf '%s\n' '{not json' > "$store"
  before=$(cat "$store")
  out=$(FM_FAKE_AGY_RACE=1 run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low)
  rc=$?
  expect_code 0 "$rc" "an agy spawn that meets the dialog after a premature busy verdict should still succeed"
  assert_contains "$out" "could not pre-register agy workspace trust" \
    "a broken store did not surface the registration warning"
  after=$(cat "$store")
  [ "$before" = "$after" ] || fail "the spawn rewrote an unparseable agy store"
  [ "$(cat "$CASE_DIR/agy.state")" = busy ] \
    || fail "the spawn reported success before the answered dialog turned busy (state: $(cat "$CASE_DIR/agy.state"))"
  enters=$(count_enter_sends "$CASE_DIR/herdr-calls.log")
  [ "$enters" -eq 2 ] \
    || fail "a busy verdict before the dialog must not count as ready on an unregistered path; expected the dialog Enter, got $enters Enter sends"
  pass "fm-spawn: on an unregistered path a premature busy verdict waits for the dialog to be answered"
}

test_agy_unregistered_path_without_a_dialog_fails_the_spawn() {
  local id rec out rc store
  id="agy-nodialog-z12-$$"
  rec=$(make_agy_spawn_case nodialog "$id")
  read_agy_spawn_record "$rec"
  store="$HOME_DIR/.gemini/antigravity-cli/settings.json"
  printf '%s\n' '{not json' > "$store"
  rc=0
  out=$(FM_FAKE_AGY_ASSUME_TRUSTED=1 run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low) || rc=$?
  [ "$rc" -ne 0 ] || fail "a busy verdict on an unregistered path with no dialog must not pass the gate"
  assert_contains "$out" "never showed its folder-trust dialog on an unregistered worktree" \
    "the failure did not name the unconfirmed workspace"
  assert_not_contains "$out" "spawned $id" "an unconfirmed workspace still reported a successful spawn"
  [ "$(count_enter_sends "$CASE_DIR/herdr-calls.log")" -eq 1 ] \
    || fail "the gate must not send Enter into a pane that shows no dialog"
  endpoint_closed "$CASE_DIR/herdr-calls.log" \
    || fail "a failed agy readiness gate left its launched endpoint running"
  assert_grep 'failed: agy never showed its folder-trust dialog' <(sed -E 's/ \[at=[0-9]+\]//' "$HOME_DIR/state/$id.status") \
    "a failed agy readiness gate did not record the failure in the task status"
  pass "fm-spawn: a busy verdict on an unregistered path without a dialog fails and closes the endpoint"
}

test_agy_pre_trusted_path_that_never_turns_busy_fails_the_spawn() {
  local id rec out rc
  id="agy-idle-z13-$$"
  rec=$(make_agy_spawn_case idle "$id")
  read_agy_spawn_record "$rec"
  rc=0
  out=$(FM_FAKE_AGY_IGNORE_TRUST=1 FM_FAKE_AGY_ANSWER=stuck run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" \
    "$FAKEBIN_DIR" "$id" --model gemini-3.8-flash-low) || rc=$?
  [ "$rc" -ne 0 ] || fail "a dialog that never turns into a busy turn must fail the spawn"
  assert_contains "$out" "did not start processing its brief after the folder-trust dialog was answered" \
    "a stuck trust dialog failed without its concrete reason"
  [ "$(count_enter_sends "$CASE_DIR/herdr-calls.log")" -eq 2 ] \
    || fail "the gate must answer the dialog exactly once and never hammer Enter"
  endpoint_closed "$CASE_DIR/herdr-calls.log" \
    || fail "a failed agy readiness gate left its launched endpoint running"
  pass "fm-spawn: an agy dialog that never turns busy fails the spawn and closes the endpoint"
}

test_agy_missing_binary_refuses_before_pane_creation() {
  local id rec out rc
  id="agy-missing-z5-$$"
  rec=$(make_agy_spawn_case missing "$id")
  read_agy_spawn_record "$rec"
  rm "$FAKEBIN_DIR/agy"
  rc=0
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "a missing agy executable should refuse the spawn"
  assert_contains "$out" "agy executable not found on PATH" "missing agy diagnostic lacked its concrete reason"
  [ -s "$CASE_DIR/launch.log" ] && fail "a missing agy executable created a launch command" || true
  pass "fm-spawn: a missing agy executable refuses before pane creation"
}

test_agy_spawn_arms_no_busy_wiring() {
  local id rec out rc statedir
  id="agy-nowiring-z7-$$"
  rec=$(make_agy_spawn_case nowiring "$id")
  read_agy_spawn_record "$rec"
  out=$(run_agy_spawn "$CASE_DIR" "$HOME_DIR" "$PROJ_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$id" \
    --model gemini-3.8-flash-low)
  rc=$?
  expect_code 0 "$rc" "agy spawn should succeed"
  statedir="$HOME_DIR/state"
  [ -e "$statedir/$id.busy-gen" ] && fail "agy spawn armed a busy generation nothing could clear" || true
  for sidecar in "$statedir/$id.agy-"*; do
    [ -e "$sidecar" ] || continue
    fail "agy spawn left an adapter sidecar behind: $sidecar"
  done
  pass "fm-spawn: agy arms no busy wiring and writes no sidecar"
}

test_agy_ancestry_detects_the_native_command_name
test_agy_ancestry_rejects_unrelated_mentions
test_agy_claims_no_inherited_launcher_marker
test_agy_primary_hooks_and_lock || exit 1
test_agy_hook_proof_reacquires_the_lock || exit 1
test_agy_split_home_installs_a_regular_hook_file
test_agy_control_mechanics_are_the_verified_ones
test_agy_busy_tail_needs_the_pinned_status_row
test_agy_busy_tail_survives_losing_one_signal
test_agy_background_task_panel
test_agy_busy_signatures_are_harness_scoped
test_agy_classify_reports_unknown_when_the_marker_scrolls_out
test_agy_process_identity_names_the_native_binary_an_agent
test_herdr_done_with_live_registry_stays_live
test_herdr_registered_status_over_a_shell_only_pane_is_stale_not_live
test_herdr_shell_first_with_live_registry_stays_live
test_herdr_lone_unregistered_pane_is_agent_free
test_herdr_malformed_and_failed_reads_stay_unknown
test_agy_launch_carries_the_brief_with_model_effort_and_autonomy
test_agy_effort_xhigh_is_recorded_but_omitted
test_agy_unlisted_model_refuses_before_pane_creation
test_agy_unreachable_listing_launches_unvalidated
test_agy_hung_listing_is_cut_off_and_launches
test_agy_zero_model_timeout_is_clamped_to_the_default_bound
test_agy_trust_registers_the_logical_and_resolved_worktree_paths
test_agy_trust_creates_a_missing_store
test_agy_trust_refuses_out_of_scope_paths
test_agy_fresh_worktree_is_pre_trusted_and_launches_without_a_dialog
test_agy_dialog_despite_registration_is_answered_once
test_agy_unregistered_path_ignores_busy_until_the_dialog_is_answered
test_agy_unregistered_path_without_a_dialog_fails_the_spawn
test_agy_pre_trusted_path_that_never_turns_busy_fails_the_spawn
test_agy_missing_binary_refuses_before_pane_creation
test_agy_spawn_arms_no_busy_wiring
