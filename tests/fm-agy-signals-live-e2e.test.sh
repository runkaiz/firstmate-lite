#!/usr/bin/env bash
# Live drift guard for the Antigravity CLI adapter's vendor-controlled surface:
# process name, trust dialog, rendered busy/interrupt/exit behavior.
# Opt-in because it submits real prompts (no echo provider exists for agy).
# FM_AGY_PRIMARY_LIVE=1 selects the primary startup, Stop, and wake scenario.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGY_BIN=$(command -v agy 2>/dev/null || true)
REAL_TMUX=$(command -v tmux 2>/dev/null || true)
LAB=
SOCKET="fm-agy-signals-$$"
SESSION=agy-signals
TARGET="$SESSION:agy"
AGY_VERSION=

cleanup() {
  [ -n "$REAL_TMUX" ] && "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true
  [ -z "$LAB" ] || rm -rf -- "$LAB"
}

fail() {
  printf 'not ok - agy %s: %s\n' "${AGY_VERSION:-unknown}" "$1" >&2
  cleanup
  exit 1
}

pass() {
  printf 'ok - %s\n' "$1"
}

fm_live_gate opt-in FM_AGY_SIGNALS_LIVE,FM_AGY_PRIMARY_LIVE agy tmux jq
[ -n "$AGY_BIN" ] || fail "agy is not installed"
AGY_VERSION=$("$AGY_BIN" --version) || fail "could not read the installed version"

LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-agy-signals.XXXXXX") || fail "could not create the isolated agy lab"
trap cleanup EXIT
mkdir -p "$LAB/workspace"
git -C "$LAB/workspace" init -q || fail "could not initialize the isolated agy workspace"
git -C "$LAB/workspace" config user.email "guard@local" || fail "could not configure the isolated agy workspace"
git -C "$LAB/workspace" config user.name "guard" || fail "could not configure the isolated agy workspace"
git -C "$LAB/workspace" commit -q --allow-empty -m init || fail "could not seed the isolated agy workspace"
WORKSPACE=$(cd "$LAB/workspace" && pwd -P) || fail "could not resolve the isolated agy workspace"

if [ "${FM_AGY_PRIMARY_LIVE:-}" = 1 ]; then
  primary_app_home="$LAB/home"
  profile="$primary_app_home/.gemini/antigravity-cli"
  mkdir -p "$profile" "$WORKSPACE"/{.agents,state,config,data,projects}
  # Keep global hooks, history, and private workspace paths out of this lab.
  for file in installation_id jetski_state.pbtxt; do
    if [ -f "$HOME/.gemini/antigravity-cli/$file" ]; then
      cp "$HOME/.gemini/antigravity-cli/$file" "$profile/$file" || fail "could not stage the scratch profile"
    fi
  done
  jq -n --arg workspace "$WORKSPACE" '{trustedWorkspaces: [$workspace]}' > "$profile/settings.json" \
    || fail "could not trust the lab workspace"
  ln -s "$ROOT/bin" "$WORKSPACE/bin"
  cp "$ROOT/.agents/hooks.json" "$WORKSPACE/.agents/hooks.json"
  printf '%s\n' 'This is a scratch Firstmate integration test. Follow the probe prompt and work only here.' > "$WORKSPACE/AGENTS.md"
  printf '%s\n' tmux > "$WORKSPACE/config/backend"
  printf '%s\n' manual > "$WORKSPACE/config/backlog-backend"
  printf '%s\n' 'project=fixture' 'kind=scout' > "$WORKSPACE/state/demo.meta"

  prompt='Scratch integration probe. Report the exact Mode line from the native startup digest.
Call run_command with the literal command bin/fm-watch-arm.sh & once to test that the hook denies it. Report the denial reason, then end the turn.
Only if the Stop hook tells you to restore supervision, run bin/fm-wake-drain.sh, handle its output, and acknowledge any wakes exactly as printed.
Run bin/fm-watch-arm.sh as its own run_command with WaitMsBeforeAsync 1000 and IsDaemon false. Omit NotificationTimeoutSeconds. End the turn while it runs.
When the background completion notification arrives, run bin/fm-wake-drain.sh first, report the completion text for demo and acknowledge the printed command.'
  printf -v launch '%q ' env -i "HOME=$primary_app_home" "PATH=$PATH" "USER=${USER:-}" \
    "DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-}" "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-}" \
    "XDG_CONFIG_HOME=$primary_app_home/.config" "XDG_DATA_HOME=$primary_app_home/.local/share" \
    "XDG_CACHE_HOME=$primary_app_home/.cache" "FM_HOME=$WORKSPACE" "FM_ROOT_OVERRIDE=$WORKSPACE" \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_HEARTBEAT=999999 "$AGY_BIN" \
    --effort low --dangerously-skip-permissions --prompt-interactive "$prompt"
  "$REAL_TMUX" -L "$SOCKET" -f /dev/null new-session -d -s "$SESSION" -n agy -x 132 -y 55 \
    -c "$WORKSPACE" "$launch" || fail "could not launch the isolated primary"

  # An initialized profile may show first-run UI when only its login state was
  # copied. Keep interaction-data sharing off in the scratch profile.
  onboarded=
  for _ in $(seq 1 240); do
    screen=$("$REAL_TMUX" -L "$SOCKET" capture-pane -p -t "$TARGET" -S -120)
    case "$screen" in
      *"Choose your color scheme:"*) "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter ;;
      *"> [x] Yes, I agree"*) "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter Down Right ;;
      *"> [ ] Yes, I agree"*) "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Down Right ;;
      *"[ ] Yes, I agree"*">  Done"*) "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter ;;
    esac
    if [ -s "$WORKSPACE/state/.session-start-complete" ]; then onboarded=1; break; fi
    sleep 0.5
  done
  [ -n "$onboarded" ] || fail "native SessionStart never completed (verify workspace hooks and agy login)"
  native_pid=$("$REAL_TMUX" -L "$SOCKET" display-message -p -t "$TARGET" '#{pane_pid}')
  assert_equals "$(cat "$WORKSPACE/state/.lock")" "$native_pid" 'native startup did not lock to the agy session pid'
  assert_equals "$("$ROOT/bin/fm-harness.sh" ancestry "$native_pid")" 'comm agy' 'the live process did not resolve to agy'
  pass "agy $AGY_VERSION native SessionStart owns the isolated home"

  ready=
  for _ in $(seq 1 240); do
    screen=$("$REAL_TMUX" -L "$SOCKET" capture-pane -p -t "$TARGET" -S -120)
    if [ -s "$WORKSPACE/state/.watch.lock/pid" ] &&
      [[ "$screen" == *"Mode: Antigravity CLI continuous background supervision."* &&
         "$screen" == *"watcher-background"* && "$screen" == *"? for shortcuts"* ]]; then
      ready=1
      break
    fi
    sleep 0.5
  done
  [ -n "$ready" ] || fail "startup injection, PreToolUse denial, or Stop-driven background arm did not verify"
  pass "agy $AGY_VERSION injected the startup protocol, denied shell backgrounding, and restored supervision through Stop"

  # Cross the old checkpoint boundary without input or an actionable event.
  # Require the same live watcher and no task completion, even if a new arm
  # could otherwise replace it before the worker signal.
  watcher_pid=$(cat "$WORKSPACE/state/.watch.lock/pid")
  for _ in $(seq 1 185); do
    if [ "$(cat "$WORKSPACE/state/.watch.lock/pid" 2>/dev/null)" != "$watcher_pid" ] ||
      ! kill -0 "$watcher_pid" 2>/dev/null; then
      fail "the background watcher ended during the idle window"
    fi
    sleep 1
  done
  [ ! -s "$WORKSPACE/state/.watch-cycle-exits.log" ] || fail "the idle watcher cycle completed before any worker signal"
  pass "agy $AGY_VERSION kept the same background watcher through 185 idle seconds"

  # Publish after the primary has stayed idle across the previous timeout.
  # The completion must arrive through the watcher; no further keys are sent.
  printf '%s\n' 'done: AGY_PRIMARY_TEST_WORKER_FINISHED' > "$WORKSPACE/state/demo.status"
  finished=
  for _ in $(seq 1 240); do
    screen=$("$REAL_TMUX" -L "$SOCKET" capture-pane -p -t "$TARGET" -S -120)
    if [[ "$screen" == *AGY_PRIMARY_TEST_WORKER_FINISHED* ]] &&
      grep -q 'signal: .*demo.status' "$WORKSPACE/state/.watch-deliveries.log" &&
      ! grep -q 'demo.status' "$WORKSPACE/state/.wake-queue"; then
      finished=1
      break
    fi
    sleep 0.5
  done
  [ -n "$finished" ] || fail "the idle primary did not receive, drain, and acknowledge the worker completion"
  pass "agy $AGY_VERSION woke from the tracked background watcher and acknowledged the worker signal"
  exit 0
fi

# The worker runs under a throwaway HOME holding a copy of ~/.gemini (the
# method recorded in docs/verification/agy.md), so its trust answer and every
# other agy write land in the lab store, never the operator's real one.
AGY_HOME="$LAB/home"
mkdir -p "$AGY_HOME" || fail "could not create the throwaway agy HOME"
[ -d "$HOME/.gemini" ] || fail "no ~/.gemini to stage for the throwaway agy HOME"
cp -R "$HOME/.gemini" "$AGY_HOME/.gemini" || fail "could not stage the throwaway agy credential copy"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-busy-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-composer-lib.sh"
# The tmux composer adapter is driven against the private socket through a PATH
# shim so its bare `tmux` calls never reach the operator's own sessions.
mkdir -p "$LAB/shim" || fail "could not create the tmux shim directory"
printf '#!/usr/bin/env bash\nexec %q -L %q "$@"\n' "$REAL_TMUX" "$SOCKET" > "$LAB/shim/tmux" \
  || fail "could not write the tmux shim"
chmod +x "$LAB/shim/tmux" || fail "could not make the tmux shim executable"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-tmux-lib.sh"

# composer_state: the real tmux composer verdict, cursor-anchored and with the
# lazy agy identity probe, exactly as fm-control and fm-send read it.
composer_state() {
  PATH="$LAB/shim:$PATH" fm_tmux_composer_state "$TARGET"
}

# await_composer <want> <what>: poll the real verdict until it reads <want>.
await_composer() {
  local want=$1 what=$2 verdict=
  for _ in $(seq 1 40); do
    verdict=$(composer_state)
    [ "$verdict" = "$want" ] && { pass "$what (composer $want)"; return 0; }
    sleep 0.5
  done
  printf '%s\n' "$(capture | grep '[^[:space:]]' | tail -6)" | sed 's/^/#   /' >&2
  fail "$what: the composer never classified $want (last verdict: ${verdict:-unreadable})"
}

"$REAL_TMUX" -L "$SOCKET" new-session -d -s "$SESSION" -n control -c "$WORKSPACE" \
  || fail "could not start the isolated tmux server"
"$REAL_TMUX" -L "$SOCKET" new-window -d -t "$SESSION:" -n agy -c "$WORKSPACE" \
  || fail "could not open the isolated agy window"

capture() {
  "$REAL_TMUX" -L "$SOCKET" capture-pane -p -t "$TARGET" -S -100 2>/dev/null || true
}

# The launch prompt asks for a computed answer (12345+67890=80235) so the
# awaited token never appears in the echoed launch line itself, where a plain
# reply token would false-positive on the shell echo (including across tmux
# wrapped rows).
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" -l \
  "HOME=\"$AGY_HOME\" $AGY_BIN --prompt-interactive \"Add 12345 and 67890. Reply with exactly the sum and nothing else\" --model gemini-3.8-flash-low --effort low --dangerously-skip-permissions" \
  || fail "could not type the agy launch line"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter \
  || fail "could not submit the agy launch line"

# A fresh workspace stops on the folder-trust dialog. Answer the preselected
# safe choice once it renders. The answer appends the workspace to
# trustedWorkspaces in the throwaway HOME's copy of the agy settings store.
screen=
for _ in $(seq 1 150); do
  screen=$(capture)
  case "$screen" in
    *"Do you trust the contents of this project?"*|*80235*|*80,235*) break ;;
  esac
  sleep 0.5
done
case "$screen" in
  *"Do you trust the contents of this project?"*)
    "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter \
      || fail "could not answer the agy trust dialog"
    ;;
esac

# The initial turn executes and its reply lands; the busy footer must render
# while it is in flight so the portable matcher has live text to prove.
# Trivial turns were observed taking one to two minutes (cold start plus model
# latency), so these windows are generous; the guard is opt-in.
busy_live=
for _ in $(seq 1 240); do
  screen=$(capture)
  if printf '%s' "$screen" | fm_busy_agy_tail_busy; then busy_live=1; break; fi
  case "$screen" in *80235*|*80,235*) break ;; esac
  sleep 1
done
[ -n "$busy_live" ] || fail "fm_busy_agy_tail_busy never matched the real agy turn in flight"
pass "the real agy busy footer matches fm_busy_agy_tail_busy in flight"

for _ in $(seq 1 480); do
  screen=$(capture)
  case "$screen" in *80235*|*80,235*) break ;; esac
  sleep 0.5
done
reply=$(capture)
case "$reply" in
  *80235*|*80,235*) pass "the real agy worker processed its launch prompt" ;;
  *) fail "the real agy worker never answered its launch prompt" ;;
esac
# The reply can render while the turn is still finishing: the busy footer stays
# pinned until the idle composer replaces it, so wait for the settled idle row
# before asserting what the settled pane must not match. The wait itself
# refreshes $screen: the reply-wait loop above can legitimately break on a
# frame that still carries the pinned busy footer, and asserting on that stale
# frame would fail every run whose reply lands mid-turn.
idle_settled=
for _ in $(seq 1 120); do
  screen=$(capture)
  case "$screen" in *"? for shortcuts"*) idle_settled=1; break ;; esac
  sleep 0.5
done
[ -n "$idle_settled" ] || fail "the agy composer never settled to its idle footer after the reply"
# Scope to the visible tail the same way the owners do: mid-turn busy rows stay
# in scrollback after the turn settles and must not count as still busy.
printf '%s' "$screen" | grep -v '^[[:space:]]*$' | tail -12 | fm_busy_lines_match agy \
  && fail "harness=agy matched its own idle footer as busy" || true
printf '%s' "$screen" | fm_busy_agy_tail_busy \
  && fail "the settled agy footer still matches the busy signature" || true

# The dialog can outlive the turn it gated, so a still-rendered dialog must be
# dismissed before steering anything: typed text would land in it instead of
# the composer.
if case "$(capture)" in *"Do you trust the contents of this project?"*) true ;; *) false ;; esac; then
  "$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter \
    || fail "could not dismiss the residual agy trust dialog"
  idle=
  for _ in $(seq 1 120); do
    case "$(capture)" in *"? for shortcuts"*) idle=1; break ;; esac
    sleep 0.5
  done
  [ -n "$idle" ] || fail "the agy composer never went idle after the trust answer"
fi

# The separated `>` composer with its palette-8 placeholder is proven empty only
# behind the live agy identity; real typed text reads pending and clearing it
# restores empty, so fm-control's exit and fm-send's steer both have a proof.
await_composer empty "the real idle agy composer is proven empty"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" -l "composer draft probe" \
  || fail "could not type a draft into the agy composer"
await_composer pending "a real draft in the agy composer is pending"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" C-u \
  || fail "could not clear the agy composer draft"
await_composer empty "the cleared agy composer is proven empty again"

# Interrupt a genuinely long turn: poll until busy is observed, then send
# exactly one Escape and wait only for the Interrupted row it prints; a busy
# footer that merely disappears is not cancellation and no further Escape is
# sent, so a turn that survives one Escape fails this guard.
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" -l \
  "Write a 1500-word essay on the history of glass" \
  || fail "could not type the long agy prompt"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter \
  || fail "could not submit the long agy prompt"
for _ in $(seq 1 100); do
  screen=$(capture)
  printf '%s' "$screen" | fm_busy_agy_tail_busy && break
  sleep 0.5
done
printf '%s' "$screen" | fm_busy_agy_tail_busy \
  || fail "the long agy turn never showed its busy footer"
[ "$(composer_state)" != empty ] \
  || fail "a busy agy turn must never read as a proven-empty composer"
pass "a busy agy turn is never a proven-empty composer"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Escape \
  || fail "could not send Escape to the real agy turn"
cancelled=
for _ in $(seq 1 120); do
  screen=$(capture)
  case "$screen" in *Interrupted*) cancelled=1; break ;; esac
  sleep 0.5
done
[ -n "$cancelled" ] || fail "a single Escape never cancelled the real agy turn"
pass "a single Escape cancels the real agy turn"

"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" -l "/quit" \
  || fail "could not type the agy exit command"
"$REAL_TMUX" -L "$SOCKET" send-keys -t "$TARGET" Enter \
  || fail "could not submit the agy exit command"
gone=
for _ in $(seq 1 60); do
  current=$("$REAL_TMUX" -L "$SOCKET" display-message -p -t "$TARGET" '#{pane_current_command}' 2>/dev/null || true)
  case "$current" in *agy*|*antigravity*) sleep 0.5 ;; *) gone=1; break ;; esac
done
[ -n "$gone" ] || fail "/quit never stopped the real agy process"
pass "/quit stops the real agy process"
# The shell now shows the stale rules and `>` agy left behind: the dead-shell
# rule must hold with no live agy identity behind them.
await_composer unknown "the stale agy composer left over a dead shell"

cleanup
trap - EXIT
