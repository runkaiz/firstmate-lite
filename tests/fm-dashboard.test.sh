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
cat > "$dir/fake/herdr" <<'EOF'
#!/bin/sh
echo '{"error":{"code":"pane_not_found"}}'
EOF
fm_fake_exit0 "$dir/fake" no-mistakes
fm_fake_exit0 "$dir/fake" hc
rm "$dir/bin/fm-contributions.sh"
cat > "$dir/bin/fm-contributions.sh" <<'EOF'
#!/bin/sh
touch "$FM_HOME/../contributions-called"
exit 1
EOF
chmod +x "$dir/bin/fm-contributions.sh"
for source in fm-fleet-snapshot.sh fm-queue.sh; do
  mv "$dir/bin/$source" "$dir/bin/real-$source"
  cat > "$dir/bin/$source" <<'EOF'
#!/bin/sh
echo "$1" >> "$FM_HOME/../${0##*/}.calls"
exec "$(dirname "$0")/real-${0##*/}" "$@"
EOF
  chmod +x "$dir/bin/$source"
done
chmod +x "$dir/fake/"*
cat > "$FM_HOME/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] open - secret (kind: ship) (hold: secret) (hold-kind: captain)
- [ ] later - secret (kind: ship) (hold: secret) (hold-kind: captain) (hold-until: 2099-08-01)
- [ ] blocked - waiting blocked-by: open (kind: ship)
- [ ] free - ready (kind: ship)
- [ ] someday - not dispatchable (kind: idea)
- [ ] goal - waiting blocked-by: open (kind: outcome)

## Done
EOF
# No endpoint here can reach a real session.
repo="$FM_HOME/projects/test"
fm_git_init_commit "$repo"
touch -t 200101010000 "$repo/README.md"
cp "$repo/.git/index" "$dir/index"
fm_write_meta "$FM_HOME/state/old.meta" backend=herdr window=s:w1:p1 kind=ship "project=$repo" "worktree=$repo" mode=local-only base_branch=main spawn_gen=s333.1
echo 'done: local main' > "$FM_HOME/state/old.status"
fm_write_meta "$FM_HOME/state/new.meta" backend=herdr-core window=hc:missing:t1 kind=scout project=/a/test spawn_gen=s334.2
cat > "$FM_HOME/state/new.status" <<'EOF'
needs-decision: [key=private-one] secret
needs-decision: [key=private-two] secret
EOF
before=$(find "$FM_HOME" -type f | sort)
out=$(FM_STATE_OVERRIDE=/dev/null GIT_OPTIONAL_LOCKS=1 dashboard --json)
cmp -s "$repo/.git/index" "$dir/index" || fail 'dashboard refreshed the worktree index'
GIT_OPTIONAL_LOCKS=1 git -C "$repo" status --porcelain --untracked-files=no >/dev/null
if cmp -s "$repo/.git/index" "$dir/index"; then fail 'fixture did not exercise an index refresh'; fi
[ "$(cat "$dir/fm-fleet-snapshot.sh.calls")" = --json ] || fail 'reobserved worker generations'
[ "$(cat "$dir/fm-queue.sh.calls")" = list ] || fail 'mixed queue observations'
[ "$(find "$FM_HOME" -type f | sort)" = "$before" ] || fail 'wrote fleet records'
printf '%s' "$out" | jq -e '
  .schema=="fm-dashboard.v1" and .errors==[] and .peek_safe==true and
  (.workers|length)==2 and .workers[0].address==null and
  [.decisions[].id]==["new","open"] and
  any(.workers[];.id=="old" and .current_state=="done" and .elapsed>0) and
  .queue=={queued:6,held:4,blocked:1,ready:1} and
  [.quota[].remaining]==[44,null] and .quota[0].resets_at=="2031-02-01T00:00:00Z" and
  (tostring|test("secret|private|\\.status")|not)
' >/dev/null || fail "dashboard result: $out"
printf 'resolved: [key=private-one] secret\nresolved: [key=private-two] secret\n' >> "$FM_HOME/state/new.status"
printf '#!/bin/sh\nexit 1\n' > "$dir/fake/quota-axi"
out=$(dashboard --json)
printf '%s' "$out" | jq -e '[.decisions[].id]==["open"] and .quota==[] and any(.errors[];.source=="quota") and (.workers|length)==2' >/dev/null || fail 'missing quota hid fleet'
pass 'dashboard bounds home selection, redacts rows, separates holds and preserves unknown quota'

mkdir -p "$dir/unlisted/state"
fm_write_meta "$dir/unlisted/state/new.meta" backend=herdr window=foreign:w2:p2 kind=ship project=/a/foreign spawn_gen=s999.9
echo 'needs-decision: [key=foreign] private' > "$dir/unlisted/state/new.status"
for record in new.meta new.status; do
  mv "$FM_HOME/state/$record" "$dir/$record"
  ln -s "$dir/unlisted/state/$record" "$FM_HOME/state/$record"
  out=$(dashboard --json)
  printf '%s' "$out" | jq -e '
    any(.errors[]; .source=="fleet") and .workers==[] and .reviews==[] and .decisions==[] and
    .queue.ready==1 and (tostring|test("foreign|s999.9")|not)
  ' >/dev/null || fail "dashboard accepted linked $record"
  rm "$FM_HOME/state/$record"
  mv "$dir/$record" "$FM_HOME/state/$record"
done
pass 'dashboard refuses linked metadata and status independently'

mkdir -p "$dir/unlisted/data"
printf '## Queued\n- [ ] foreign-call - secret (kind: ship) (hold: private) (hold-kind: captain)\n' > "$dir/unlisted/data/backlog.md"
mv "$FM_HOME/data/backlog.md" "$dir/backlog.md"
ln -s "$dir/unlisted/data/backlog.md" "$FM_HOME/data/backlog.md"
for backend in native manual; do
  echo "$backend" > "$FM_HOME/config/backlog-backend"
  out=$(dashboard --json)
  printf '%s' "$out" | jq -e '
    any(.errors[]; .source=="fleet") and .decisions==[] and (tostring|contains("foreign-call")|not)
  ' >/dev/null || fail "dashboard accepted a linked $backend backlog"
done
rm "$FM_HOME/data/backlog.md"
mv "$dir/backlog.md" "$FM_HOME/data/backlog.md"
dashboard --json | jq -e '[.decisions[].id]==["open"]' >/dev/null || fail 'local manual hold unavailable'
rm "$FM_HOME/config/backlog-backend"
pass 'fleet capture refuses linked backlogs in both parser modes'

# Use the crew-state owner's real terminal result shape and a recorded URL.
rm "$dir/bin/fm-crew-state.sh"
cat > "$dir/bin/fm-crew-state.sh" <<'EOF'
#!/bin/sh
cat "$FM_HOME/../current"
EOF
chmod +x "$dir/bin/fm-crew-state.sh"
check_review() {
  local url=$1 source=$2 detail=$3 expected=$4
  fm_write_meta "$FM_HOME/state/old.meta" backend=herdr window=s:w1:p1 kind=ship "pr=$url"
  echo "state: done · source: $source · $detail" > "$dir/current"
  out=$(dashboard --json)
  printf '%s' "$out" | jq -e --arg expected "$expected" '
    (all(.errors[];.source=="quota")) and
    [.reviews[].url]==([$expected]|map(select(length>0)))
  ' >/dev/null || fail "review $detail: $out"
}
pr=https://github.com/example/demo/pull/17
other=https://github.com/example/demo/pull/18
ready='checks green: PR ready for review'
monitor="$ready (still monitoring for merge/close)"
check_review "$pr" run-step "$ready" "$pr"
check_review "$pr" run-step "$monitor: $pr · run: abc" "$pr"
check_review "$pr" run-step "$monitor: $other · run: abc" ''
check_review "$pr" run-step "checks green: PR handed off for review: $other" ''
check_review "$pr" status-log "PR $pr checks green" "$pr"
check_review "$pr" status-log "PR $other checks green" ''
check_review "$pr" status-log "PR ready $pr" ''
check_review https://example.org/example/demo/pull/17 run-step "$ready" ''
invalid=https://github.com/bad--owner/demo/pull/17
check_review "$invalid" status-log "PR $invalid" ''
if dashboard --json --record-look 2>/dev/null; then fail 'allowed record-look'; fi
[ ! -e "$dir/contributions-called" ] || fail 'dashboard requested contribution coverage'
pass 'dashboard exposes a completed review only with its recorded URL'

queue="$FM_HOME/data/backlog.md"
if FM_QUEUE_OBSERVE=1 "$ROOT/bin/fm-queue.py" ready --file "$queue" --json >/dev/null 2>&1; then
  fail 'read-only queue admitted ready'
fi
FM_QUEUE_OBSERVE=0 "$ROOT/bin/fm-queue.py" ready --file "$queue" --json |
  jq -e '[.tasks[].id]==["free"]' >/dev/null || fail 'ordinary ready lost its eligible task'

mkdir "$dir/scratch"
for source in fm-fleet-snapshot.sh fm-queue.sh; do
  cat > "$dir/bin/$source" <<'EOF'
#!/bin/sh
echo "$TMPDIR" > "$FM_HOME/../${0##*/}.tmp"
echo private > "$TMPDIR/${0##*/}.stage"
case "${0##*/}" in
  fm-fleet-snapshot.sh) exec sleep 15 ;;
  fm-queue.sh) exec python3 -c 'import sys; sys.stdout.write("x" * (5 * 1024 * 1024))' ;;
esac
EOF
done
out=$(TMPDIR="$dir/scratch" dashboard --json)
printf '%s' "$out" | jq -e 'any(.errors[];.source=="fleet") and any(.errors[];.source=="queued") and .queue==null' >/dev/null || fail 'lost source errors'
fleet_tmp=$(cat "$dir/fm-fleet-snapshot.sh.tmp")
queue_tmp=$(cat "$dir/fm-queue.sh.tmp")
[ "$fleet_tmp" != "$queue_tmp" ] || fail 'observations shared a temporary directory'
for tmp in "$fleet_tmp" "$queue_tmp"; do
  [[ "$tmp" = "$dir/scratch/"* ]] && [ ! -e "$tmp" ] || fail 'dashboard left private data after terminating an observation'
done
pass 'dashboard cleans private staging on timeout and oversized output'
