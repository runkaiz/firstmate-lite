#!/usr/bin/env bash
# Opt-in credentialed Claude live guard for the process-group half of
# background-wait evidence (fm_agent_process_detached_jobs,
# bin/fm-agent-process-lib.sh; contract owned by fm_backend_background_wait in
# bin/fm-backend.sh).
# Proves, against the real installed Claude Code, the vendor behavior that
# signal assumes: a `run_in_background` Bash shell still running when the turn
# ends is a direct child of the claude process in another process group, while
# a turn whose foreground commands all finished leaves no such child older than
# the turn-end margin (the Stop hook's own process is younger than it).
# A tracked Stop hook in an isolated lab project records the probe's count at
# the real turn end. The project is isolated; Claude keeps using its existing
# managed authentication. No live fleet home, worktree, or session is touched.
# Refresh docs/verification/runtime-backends.md "Background-wait process group"
# with this command after a Claude Code upgrade.
# shellcheck disable=SC2016 # the model, not this test shell, reads the prompt text
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_CLAUDE_LIVE_E2E claude

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

LAB=$(fm_test_tmproot fm-claude-background-wait-live) || fail "could not create the lab"
PROJECT="$LAB/project"
CONFIG="$LAB/config"
CLAUDE_VERSION=$(claude --version)
mkdir -p "$PROJECT/.claude" "$CONFIG"
git -C "$PROJECT" init -q || fail "could not initialize the lab project"

cat > "$PROJECT/probe.sh" <<'SH'
#!/usr/bin/env bash
# Stop hook: record how many detached children the claude process has.
cat >/dev/null 2>&1 || true
if [ "${1:-}" = baseline ]; then
  . "$FM_BG_LIVE_ROOT/bin/fm-agent-process-lib.sh"
  count=$(fm_agent_process_claude_hook_baseline "$$") || count=unreadable
  printf '%s\n' "$count" >> "$FM_BG_LIVE_OUT.baseline"
  exit 0
fi
pid=$$
while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
  case "$(ps -o comm= -p "$pid" 2>/dev/null)" in *claude*) break ;; esac
  pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
done
. "$FM_BG_LIVE_ROOT/bin/fm-agent-process-lib.sh"
count=$(fm_agent_process_detached_jobs "$pid" 2) || count=unreadable
printf '%s\n' "$count" >> "$FM_BG_LIVE_OUT"
exit 0
SH
chmod +x "$PROJECT/probe.sh"
cat > "$PROJECT/.claude/settings.local.json" <<'JSON'
{
  "hooks": {
    "UserPromptSubmit": [
      { "hooks": [ { "type": "command", "command": "\"$CLAUDE_PROJECT_DIR/probe.sh\" baseline" } ] }
    ],
    "Stop": [
      { "hooks": [ { "type": "command", "command": "\"$CLAUDE_PROJECT_DIR\"/probe.sh" } ] }
    ]
  }
}
JSON

run_turn() {  # <out-file> <prompt>
  # Load only the lab hooks so user-level integrations cannot add their own
  # detached processes to the sample. Claude still uses its managed login.
  (
    cd "$PROJECT" || exit 1
    FM_BG_LIVE_ROOT="$ROOT" FM_BG_LIVE_OUT="$1" CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false \
      CLAUDE_CODE_SEND_FEEDBACK=0 \
      fm_test_credentialed_run "$CONFIG" claude -p "$2" --dangerously-skip-permissions \
      --setting-sources local --settings '{"feedbackDrafts":"off"}' --strict-mcp-config --effort low
  ) > "$1.transcript" 2>&1
}

BACKGROUND_PROMPT='Use the Bash tool exactly twice and no other tool. First call: command `sleep 60` with run_in_background set to true. Second call: command `sleep 4` in the foreground. Then reply with exactly OK and stop without waiting for the background command.'
run_turn "$LAB/background.count" "$BACKGROUND_PROMPT" \
  || fail "Claude $CLAUDE_VERSION background-shell turn failed: $(tail -20 "$LAB/background.count.transcript")"
baseline=$(head -1 "$LAB/background.count.baseline" 2>/dev/null || true)
[ "$baseline" = 0 ] || fail "Claude $CLAUDE_VERSION: the opening prompt did not report an empty detached-job baseline: '$baseline'"
first=$(head -1 "$LAB/background.count" 2>/dev/null || true)
case "$first" in
  ''|unreadable|*[!0-9]*) fail "Claude $CLAUDE_VERSION: the Stop hook probe recorded no count: '$first'" ;;
esac
[ "$first" -ge 1 ] \
  || fail "Claude $CLAUDE_VERSION: a running run_in_background shell was not a detached child of claude at turn end (count $first)"

FOREGROUND_PROMPT='Use the Bash tool exactly once and no other tool: command `sleep 4` in the foreground. Then reply with exactly OK and stop.'
run_turn "$LAB/foreground.count" "$FOREGROUND_PROMPT" \
  || fail "Claude $CLAUDE_VERSION foreground turn failed: $(tail -20 "$LAB/foreground.count.transcript")"
first=$(head -1 "$LAB/foreground.count" 2>/dev/null || true)
[ "$first" = 0 ] \
  || fail "Claude $CLAUDE_VERSION: a turn with no background work left $first detached child(ren) older than the margin"

printf 'ok - Claude %s: a still-running background shell is a detached child at turn end, and a foreground-only turn leaves none\n' "$CLAUDE_VERSION"
