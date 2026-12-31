#!/usr/bin/env bash
# Credentialed isolated Linux live guard. Each CLI gets its own disposable Core.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
fm_live_gate opt-in FM_HC_LIVE herdr-core jq python3
[ "$(uname -s)" = Linux ] || fail 'Core worker verification requires Linux /proc'
python3 -B "$ROOT/tests/herdr-core-live.py" fixture || fail "isolated Core lifecycle"
count=0
errors=0
export FM_TEST_AMBIENT_PI_CODING_AGENT_DIR
for agent in claude codex pi omp agy; do
  if ! command -v "$agent" >/dev/null; then
    echo "absent: $agent"
    continue
  fi
  count=$((count+1))
  version=$("$agent" --version)
  echo "testing $agent $version"
  export HC_LAB_CLAUDE="${FM_TEST_AMBIENT_CLAUDE_CONFIG_DIR:-}" HC_LAB_CODEX="${FM_TEST_AMBIENT_CODEX_HOME:-$HOME/.codex}"
  if ! python3 -B "$ROOT/tests/herdr-core-live.py" "$agent"; then
    echo "failed: $agent $version" >&2
    errors=$((errors+1))
  fi
done
[ "$count" -gt 0 ] && [ "$errors" = 0 ] || fail "tested $count, failed $errors"
pass "Core live verification ($count harnesses)"
