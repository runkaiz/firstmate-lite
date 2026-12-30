#!/usr/bin/env bash
# Public dashboard interface against a private install and mixed task records.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
dir=$(fm_test_tmproot dashboard)
mkdir -p "$dir"/{bin,config,fake,home/{state,data,config,projects}}
export FM_HOME="$dir/home" PATH="$dir/fake:$PATH"
for file in "$ROOT/bin/"*; do ln -s "$file" "$dir/bin/"; done
rm "$dir/bin/fm-dashboard.py"
cp "$ROOT/bin/fm-dashboard.py" "$dir/bin/"
dashboard() { bash "$dir/bin/fm-dashboard.sh" "$@"; }
if dashboard --json 2>/dev/null; then fail 'accepted absent allowlist'; fi
printf '%s\n' "$FM_HOME" > "$dir/config/dashboard-homes"
if FM_HOME="$dir" dashboard --json 2>/dev/null; then fail 'accepted foreign home'; fi
if dashboard --json "$dir" 2>/dev/null; then fail 'accepted caller path'; fi
cat > "$dir/fake/quota-axi" <<'EOF'
#!/bin/sh
[ "$*" = "--json --no-credential-refresh --max-age 2m" ] || exit 1
echo '{"schemaVersion":6,"providers":[{"provider":"codex","accountKey":"secret","windows":[{"id":"a","resetsAt":"2031-02-01T00:00:00Z"}],"quotaSemantics":{"status":"known","effectiveAvailability":[{"scope":"all_models","status":"known","effectivePercentRemaining":44,"limitingWindowIds":["a"],"runway":{"status":"unknown"}}]}},{"provider":"codex","accountKey":"private","quotaSemantics":{"status":"unknown","effectiveAvailability":[{"scope":"all_models","status":"unknown"}]}}]}'
EOF
printf '#!/bin/sh\nexit 1\n' > "$dir/fake/herdr"
chmod +x "$dir/fake/"*
cat > "$FM_HOME/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] open - secret (kind: ship) (hold: secret) (hold-kind: captain)
- [ ] later - secret (kind: ship) (hold: secret) (hold-kind: captain) (hold-until: 2099-08-01)
- [ ] blocked - waiting blocked-by: open (kind: ship)
- [ ] free - ready (kind: ship)

## Done
EOF
# No endpoint here can reach a real session.
fm_write_meta "$FM_HOME/state/old.meta" backend=herdr window=s:w1:p1 kind=ship project=/a/test spawn_gen=s333.1
fm_write_meta "$FM_HOME/state/new.meta" backend=herdr-core window=hc:missing:t1 kind=scout project=/a/test spawn_gen=s334.2
echo 'working: secret' > "$FM_HOME/state/new.status"
before=$(find "$FM_HOME" -type f | sort)
out=$(FM_STATE_OVERRIDE=/dev/null dashboard --json)
[ "$(find "$FM_HOME" -type f | sort)" = "$before" ] || fail 'wrote fleet records'
printf '%s' "$out" | jq -e '
  .schema=="fm-dashboard.v1" and .errors==[] and
  (.workers|length)==2 and .workers[0].address==null and
  [.decisions[].id]==["open"] and
  .queue=={queued:4,held:2,blocked:1,ready:1} and
  [.quota[].remaining]==[44,null] and .quota[0].resets_at=="2031-02-01T00:00:00Z" and
  (tostring|test("secret|private|\\.status")|not)
' >/dev/null || fail "dashboard result: $out"
printf '#!/bin/sh\nexit 1\n' > "$dir/fake/quota-axi"
out=$(dashboard --json)
printf '%s' "$out" | jq -e '.quota==[] and any(.errors[];.source=="quota") and (.workers|length)==2' >/dev/null || fail 'missing quota hid fleet'
pass 'dashboard bounds home selection, redacts rows, separates holds and preserves unknown quota'

# Use the crew-state owner's real terminal result shape and a recorded URL.
rm "$dir/bin/fm-crew-state.sh"
cat > "$dir/bin/fm-crew-state.sh" <<'EOF'
#!/bin/sh
echo 'state: done · source: run-step · checks green: PR ready for review'
EOF
chmod +x "$dir/bin/fm-crew-state.sh"
echo 'pr=https://github.com/example/demo/pull/17' >> "$FM_HOME/state/old.meta"
out=$(dashboard --json)
printf '%s' "$out" | jq -e '[.reviews[].url]==["https://github.com/example/demo/pull/17"]' >/dev/null || fail 'missing recorded review'
if dashboard --json --record-look 2>/dev/null; then fail 'allowed record-look'; fi
pass 'dashboard exposes a completed review only with its recorded URL'
