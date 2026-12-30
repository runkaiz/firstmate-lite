#!/usr/bin/env bash
# Core framing and input safety without any installed server.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
dir=$(fm_test_tmproot hc)
export FM_HOME="$dir/home" XDG_RUNTIME_DIR="$dir/runtime"
unset FM_BACKEND FM_CONFIG_OVERRIDE FM_STATE_OVERRIDE HC_SESSION HC_SOCKET
mkdir -p "$FM_HOME"/{config,state}
. "$ROOT/bin/fm-backend.sh"
[ "$(fm_backend_name)" = herdr ] || fail 'legacy default'
echo herdr-core > "$FM_HOME/config/backend"
[ "$(fm_backend_name)" = herdr-core ] && [ "$(FM_BACKEND=herdr fm_backend_name)" = herdr ] || fail 'backend selection'
fm_backend_validate_spawn herdr-core
fm_backend_source herdr-core
if fm_backend_resolve_selector hc:default:t1 "$FM_HOME/state" 2>/dev/null; then fail 'accepted unbound selector'; fi
if fm_hc_key x Delete; then fail 'unsupported key'; fi
# Verify retries at the public dispatch boundary. Simulate a popup losing
# Enter, followed by a race where the viewer replaces the pending command.
export HC_TEST_LOG="$dir/events"
fm_hc() {
  case "$1" in
    composer)
      printf 'codex\tidle\t1\n'
      if grep -q '^send' "$HC_TEST_LOG" && ! grep -q '^keys' "$HC_TEST_LOG"; then
        printf '› %s\n' "$held"
      else
        printf '› \n'
      fi ;;
    send) printf 'send %s\n' "$(cat)" >> "$HC_TEST_LOG" ;;
    keys) printf 'keys %s\n' "$4" >> "$HC_TEST_LOG" ;;
    *) return 1 ;;
  esac
}
: > "$HC_TEST_LOG"
held="\$skill"
verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 "\$skill" 2 .01 1.2 fm-test)
[ "$verdict" = empty ] && [ "$(cat "$HC_TEST_LOG")" = $'send $skill\nkeys enter' ] || fail "retry $verdict $(cat "$HC_TEST_LOG")"
: > "$HC_TEST_LOG"
held='/exit DRAFT'
verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 /exit 1 .01 1.2 fm-test)
[ "$verdict" = unknown ] && [ "$(cat "$HC_TEST_LOG")" = 'send /exit' ] || fail 'submitted a draft'
: > "$HC_TEST_LOG"
if fm_backend_send_text_submit herdr-core hc:default:t1 /exit 1 .01 1.2 fm-test false; then fail 'ignored veto'; fi
[ ! -s "$HC_TEST_LOG" ] || fail 'veto still typed'
python3 -B "$ROOT/tests/herdr-core.py"
pass 'Core transport, selection and one-paste input guards'
