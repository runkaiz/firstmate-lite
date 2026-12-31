#!/usr/bin/env bash
# Core framing and input safety without any installed server.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
dir=$(fm_test_tmproot hc)
export FM_HOME="$dir/home" XDG_RUNTIME_DIR="$dir/runtime"
unset FM_BACKEND FM_CONFIG_OVERRIDE FM_STATE_OVERRIDE HC_SESSION HC_SOCKET
unset FM_DATA_OVERRIDE FM_PROJECTS_OVERRIDE FM_ROOT_OVERRIDE
mkdir -p "$FM_HOME"/{config,state}
. "$ROOT/bin/fm-backend.sh"
. "$ROOT/bin/fm-control-lib.sh"
. "$ROOT/bin/fm-task-inbox-lib.sh"
[ "$(fm_backend_name)" = herdr ] || fail 'legacy default'
echo herdr-core > "$FM_HOME/config/backend"
[ "$(fm_backend_name)" = herdr-core ] && [ "$(FM_BACKEND=herdr fm_backend_name)" = herdr ] || fail 'backend selection'
fm_backend_validate_spawn herdr-core
fm_backend_source herdr-core
if fm_backend_resolve_selector hc:default:t1 "$FM_HOME/state" 2>/dev/null; then fail 'accepted unbound selector'; fi
for harness in grok opencode sh; do
  if fm_hc_preflight "$harness" 2>"$dir/probe"; then fail "enabled $harness"; fi
  grep -q 'no live-verified Core launch' "$dir/probe" || fail "probed a socket for $harness"
done
for harness in claude codex pi omp agy; do
  if fm_hc_preflight "$harness" 2>"$dir/probe"; then fail "probe passed without a Core for $harness"; fi
  grep -q 'probe refused' "$dir/probe" || fail "verified $harness did not reach the socket check"
done
if fm_hc_key x Delete; then fail 'unsupported key'; fi
# Verify retries at the public dispatch boundary. Simulate a popup losing
# Enter, followed by a race where the viewer replaces the pending command.
export HC_TEST_LOG="$dir/events"
fm_hc() {
  case "$1" in
    state) printf '%s' "${HC_TEST_STATE:-alive}" ;;
    activity)
      [ "${HC_TEST_LEVEL:-}" != failed ] || return 1
      if [ -f "$FM_HOME/replacement" ]; then mv "$FM_HOME/replacement" "$FM_HOME/state/watch.meta"; fi
      printf '%s' "${HC_TEST_LEVEL:-idle}" ;;
    events) printf '%s' "${HC_TEST_WINDOW:-}" ;;
    kill) echo kill >> "$HC_TEST_LOG" ;;
    plain) printf '› %s\n' "$HC_TEST_HELD" ;;
    composer)
      if [ -n "${HC_TEST_SETTLED:-}" ] && grep -q '^send' "$HC_TEST_LOG"; then
        if grep -qx poll "$HC_TEST_LOG"; then
          echo settled >> "$HC_TEST_LOG"
          case "$HC_TEST_SETTLED" in
            empty) printf 'codex\tidle\t1\n› \n' ;;
            turn) printf 'codex\tidle\t2\n› %s\n' "$HC_TEST_HELD" ;;
            working) printf 'codex\tworking\t1\n› %s\n' "$HC_TEST_HELD" ;;
          esac
          return
        fi
        echo poll >> "$HC_TEST_LOG"
      fi
      printf 'codex\tidle\t1\n'
      if grep -q '^keys' "$HC_TEST_LOG"; then
        if [ -n "${HC_TEST_AFTER:-}" ] && [ ! -e "$HC_TEST_LOG.$HC_TEST_AFTER" ]; then
          : > "$HC_TEST_LOG.$HC_TEST_AFTER"
          printf '› %s\n' "$HC_TEST_HELD"
          return
        fi
        case "${HC_TEST_AFTER:-}" in
          unreadable) return 1 ;;
          changed) printf '› %s draft\n' "$HC_TEST_HELD" ;;
          exact) printf '› %s\n' "$HC_TEST_HELD" ;;
          *) printf '› \n' ;;
        esac
      elif [ "${HC_TEST_PENDING:-0}" = 1 ] || grep -q '^send' "$HC_TEST_LOG"; then
        printf '› %s\n' "$HC_TEST_HELD"
      else
        printf '› \n'
      fi ;;
    send) printf 'send %s\n' "$(cat)" >> "$HC_TEST_LOG" ;;
    keys) printf 'keys %s\n' "${*:4}" >> "$HC_TEST_LOG"; [ "${HC_TEST_AFTER:-}" != lost ] ;;
    *) return 1 ;;
  esac
}
: > "$HC_TEST_LOG"
fm_control_backend_supports_key herdr C-u || fail 'legacy clear unavailable'
for key in C-u ctrl+u; do
  if fm_control_backend_supports_key herdr-core "$key" || fm_backend_send_key herdr-core hc:default:t1 "$key" fm-test; then
    fail "Core allowed $key"
  fi
done
fm_backend_send_key herdr-core hc:default:t1 Enter fm-test
[ "$(cat "$HC_TEST_LOG")" = 'keys enter' ] || fail 'unexpected explicit keys'
for outcome in empty turn working; do
  : > "$HC_TEST_LOG"
  HC_TEST_HELD=/command
  if [ "$outcome" = turn ]; then HC_TEST_HELD="\$skill"; fi
  verdict=$(HC_TEST_SETTLED="$outcome" fm_backend_send_text_submit herdr-core hc:default:t1 "$HC_TEST_HELD" 1 .01 1.2 fm-test)
  [ "$verdict" = empty ] && [ "$(cat "$HC_TEST_LOG")" = "send $HC_TEST_HELD"$'\npoll\nsettled' ] || fail "missed settled $outcome: $verdict $(cat "$HC_TEST_LOG")"
done
: > "$HC_TEST_LOG"
HC_TEST_HELD="\$skill"
verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 "\$skill" 2 .01 1.2 fm-test)
[ "$verdict" = empty ] && [ "$(cat "$HC_TEST_LOG")" = $'send $skill\nkeys enter 1' ] || fail "retry $verdict $(cat "$HC_TEST_LOG")"
for outcome in exact changed unreadable lost; do
  : > "$HC_TEST_LOG"
  expected=unknown
  if [ "$outcome" = exact ]; then expected=pending; fi
  verdict=$(HC_TEST_AFTER="$outcome" fm_backend_send_text_submit herdr-core hc:default:t1 "$HC_TEST_HELD" 2 .01 1.2 fm-test)
  [ "$verdict" = "$expected" ] && [ "$(cat "$HC_TEST_LOG")" = $'send $skill\nkeys enter 1' ] || fail "after Enter $outcome: $verdict $(cat "$HC_TEST_LOG")"
done
: > "$HC_TEST_LOG"
HC_TEST_HELD='/exit DRAFT'
verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 /exit 1 .01 1.2 fm-test)
[ "$verdict" = unknown ] && [ "$(cat "$HC_TEST_LOG")" = 'send /exit' ] || fail 'submitted a draft'
for HC_TEST_HELD in '/command a  b' $'/command a\n  b' $'/command a b\033[2mextra\033[0m' '/command a b '; do
  : > "$HC_TEST_LOG"
  verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 '/command a b' 1 .01 1.2 fm-test)
  [ "$verdict" = unknown ] && [ "$(cat "$HC_TEST_LOG")" = 'send /command a b' ] || fail 'submitted changed popup'
done
: > "$HC_TEST_LOG"
HC_TEST_HELD=$'\033[1m/command\033[0m a  b'
verdict=$(fm_backend_send_text_submit herdr-core hc:default:t1 '/command a  b' 1 .01 1.2 fm-test)
[ "$verdict" = empty ] && [ "$(cat "$HC_TEST_LOG")" = $'send /command a  b\nkeys enter 1' ] || fail 'missed exact styled command'
: > "$HC_TEST_LOG"
rec=$(fm_task_inbox_write "$FM_HOME/state" test 'private instruction')
for format in current legacy; do
  HC_TEST_HELD=$(fm_task_inbox_doorbell_line "$rec" "$format")
  rc=0
  HC_TEST_PENDING=1 fm_task_inbox_ring herdr-core hc:default:t1 "$rec" fm-test || rc=$?
  [ "$rc" = 1 ] && [ ! -s "$HC_TEST_LOG" ] || fail 'submitted pending inbox text'
done
if fm_backend_send_text_submit herdr-core hc:default:t1 /exit 1 .01 1.2 fm-test false; then fail 'ignored veto'; fi
[ ! -s "$HC_TEST_LOG" ] || fail 'veto still typed'
if fm_backend_kill herdr-core hc:lab:t1 2>/dev/null || [ -s "$HC_TEST_LOG" ]; then fail 'Core accepted force-kill'; fi
fm_write_meta "$FM_HOME/state/watch.meta" backend=herdr-core harness=codex endpoint_task_id=watch window=hc:lab:t1 spawn_gen=s333.1
wait_core() { fm_backend_wait_transition herdr-core hc 1 "$FM_HOME/state" hc:lab:t1; }
rc=0
wait_core || rc=$?
[ "$rc" = 1 ] || fail 'clean Core timeout did not count as a completed wait'
HC_TEST_WINDOW=hc:lab:t1
for HC_TEST_LEVEL in failed ambiguous; do
  rc=0
  wait_core || rc=$?
  [ "$rc" = 2 ] || fail "no polling fallback on $HC_TEST_LEVEL revalidation"
done
transition=$(HC_TEST_LEVEL=blocked wait_core)
[ "$(fm_transition_to_status "$transition")" = blocked ] && [ "$(fm_transition_workspace_id "$transition")" = s333.1 ] || fail 'lost verified blocked event'
(
  unset FM_WAKE_QUEUE FM_WAKE_QUEUE_LOCK
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-watch.sh"
  lock="${STATE:?}/.control-watch.lock"
  dead="$STATE/.dead-reported-hc_lab_t1"
  since="$STATE/.stale-since-hc_lab_t1"
  fm_lock_try_acquire "$lock" || fail 'could not hold lifecycle lock'
  echo g222.2 > "$STATE/watch.busy-gen"
  FM_TASK_INBOX_GRACE_SECS=0
  HC_TEST_HELD=
  inbox="$STATE/watch.inbox"
  pending=$(fm_task_inbox_write "$STATE" watch 'pending')
  ( HC_TEST_STATE=missing inbox_steer_check hc:lab:t1 watch )
  ( inbox_steer_check hc:lab:t1 watch )
  ( HC_TEST_LEVEL=missing watch_window_transition hc:lab:t1 watch )
  ( handle_push_transition herdr-core hc "$transition" )
  fm_lock_release "$lock"
  [ ! -e "$STATE/watch.inbox/.escalated" ] && [ ! -e "$STATE/.hc-blocked-hc_lab_t1" ] &&
    [ ! -e "$dead" ] && [ ! -e "$since" ] &&
    [ ! -s "$STATE/.wake-queue" ] || fail 'watcher reported a retiring Core window'
  [ ! -s "$HC_TEST_LOG" ] && [ ! -e "$inbox/.ring-state" ] && [ ! -e "$inbox/.busy-state" ] || fail 'launch consumed an ordinary ring'
  inbox_steer_check hc:lab:t1 watch
  [ "$(grep -c '^send ' "$HC_TEST_LOG")" = 1 ] && [ -s "$inbox/.ring-state" ] && [ ! -e "$lock" ] || fail 'ordinary ring did not resume'
  mv "$pending" "$inbox/handled/"
  : > "$HC_TEST_LOG"
  : > "$FM_HOME/config/wait-no-turns"
  fire=$(fm_task_inbox_write "$STATE" watch 'retry' fire-and-forget)
  fm_task_inbox_mark_retry "$STATE" watch "$fire"
  fm_lock_try_acquire "$lock" || fail 'could not hold replacement lock'
  ( inbox_steer_check hc:lab:t1 watch )
  fm_lock_release "$lock"
  inbox_steer_check hc:lab:t9 watch
  [ ! -s "$HC_TEST_LOG" ] && [ -s "$inbox/.ring-state" ] &&
    [ "$(cat "$inbox/.retry-ring")" = "${fire##*/}" ] || fail 'locked or stale window consumed retry state'
  inbox_steer_check hc:lab:t1 watch
  [ "$(grep -c '^send ' "$HC_TEST_LOG")" = 1 ] && [ ! -e "$inbox/.retry-ring" ] &&
    [ ! -e "$inbox/.ring-state" ] && [ ! -e "$lock" ] || fail 'retry did not resume after launch'
  pass 'Core defers both inbox rings and their accounting until the binding is available'
  fm_write_meta "$FM_HOME/replacement" backend=herdr-core endpoint_task_id=watch window=hc:lab:t1 spawn_gen=s333.2
  ( HC_TEST_LEVEL=dead watch_window_transition hc:lab:t1 watch )
  [ ! -e "$dead" ] && [ ! -e "$since" ] && [ ! -s "$STATE/.wake-queue" ] &&
    [ ! -e "$lock" ] || fail 'watcher attributed an old observation to a new generation'
  ( HC_TEST_LEVEL=missing watch_window_transition hc:lab:t1 watch ) > "$dir/death"
  { [ "$(cat "$dead")" = 'missing g222.2' ] && [ -s "$since" ] && [ ! -e "$lock" ] &&
    grep -q 'stale: hc:lab:t1' "$STATE/.wake-queue"; } || fail 'lost genuine Core recovery wake'
)
pass 'Core watcher skips retirement and rechecks generation before reporting death'
rm "$FM_HOME/state/watch.meta"
rc=0
wait_core || rc=$?
[ "$rc" = 2 ] || fail 'no polling fallback for vanished binding'
python3 -B "$ROOT/tests/herdr-core.py"
pass 'Core transport, selection and one-paste input guards'

fake=$(fm_fakebin "$dir")
fm_fake_exit0 "$fake" herdr-core herdr claude no-mistakes gh gh-axi lsof
for harness in pi omp agy; do
  cat > "$fake/$harness" <<'EOF'
#!/bin/sh
if [ "${1:-}" = auth ]; then
  [ -f "$PI_CODING_AGENT_DIR/work-login" ] && [ "$4" = work ] || exit 1
  echo '{"status":"ready"}'
  exit 0
fi
[ -n "${TEST_CORE_ARGV:-}" ] || exit 0
printf '%s\0' "$0" "$@" >> "$TEST_CORE_ARGV"
printf '%s' "${PI_CODING_AGENT_DIR:-}" > "$TEST_CORE_ARGV.root"
printf '%s' "$HOME" > "$TEST_CORE_ARGV.home"
EOF
  chmod +x "$fake/$harness"
done
export HOME="$dir/user" CLAUDE_CONFIG_DIR="$dir/user/.claude" FM_GUARD_READ_ONLY=1
export FM_HOME="$dir/spawn" FM_QUEUE_TEST_CLI="$fake/queue"
mkdir -p "$CLAUDE_CONFIG_DIR" "$FM_HOME"/{state,config,data/example,projects}
fm_git_init_commit "$FM_HOME/projects/demo"
fm_test_tasks_toml "$FM_HOME/.tasks.toml"
printf '%s\n' "$dir/copies" > "$FM_HOME/config/git-worktree-root"
echo lab > "$FM_HOME/config/herdr-core-session"
printf '## In flight\n\n## Queued\n- [ ] example - test (kind: scout)\n\n## Done\n' > "$FM_HOME/data/backlog.md"
printf "# Task\n## Captain's intent\nRead the fixture.\n\n## Firstmate spec\nReturn a report.\n" > "$FM_HOME/data/example/brief.md"
cp -R "$FM_HOME" "$dir/validation"
printf '%s\n' "$dir/validation-copies" > "$dir/validation/config/git-worktree-root"
cp -R "$FM_HOME" "$dir/intent"
cp -R "$FM_HOME" "$dir/template"
printf '%s\n' "$dir/intent-copies" > "$dir/intent/config/git-worktree-root"
cat > "$fake/queue" <<'EOF'
#!/bin/sh
if [ "$1" = start ]; then
  echo start >> "$FM_HOME/attempts"
  exit 1
fi
exec "$TEST_QUEUE" "$@"
EOF
cat > "$fake/python3" <<'EOF'
#!/bin/sh
case "${2:-}" in
  */backends/herdr_core.py)
    case "$3" in
      probe) exit 0 ;;
      run)
        touch "$FM_HOME/poll-before-brief"
        if [ "${TEST_KEEP_INTENT:-}" = 1 ]; then
          mkdir "$FM_HOME/state/example.hc-intent"
        else
          touch "$FM_HOME/state/example.hc-intent"
        fi
        printf 'hc_home=%s\nhc_socket=%s/herdr-core/lab.sock\n' "$(cd "$FM_HOME" && pwd -P)" "$XDG_RUNTIME_DIR"
        if [ -f "$FM_HOME/state/example.meta" ]; then
          printf 'hc_address=t2\nhc_token=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n'
        else
          printf 'hc_address=t1\nhc_token=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'
        fi
        printf 'hc_session=lab\nhc_core=one\nhc_pid=4\nhc_start=123\nhc_created_ms=1\n'
        exit 0 ;;
      validate)
        if [ "${TEST_INVALIDATE:-}" = 1 ]; then ln -s gone "$FM_HOME/state/race.meta"; fi ;;
      state)
        if [ "$(cat "$FM_HOME/submitted" 2>/dev/null)" = /quit ]; then echo dead; else echo "${TEST_CORE_STATE:-alive}"; fi
        exit 0 ;;
      remove)
        echo "$5" >> "$FM_HOME/removals"
        [ "${TEST_CORE_STATE:-}" = dead ] && [ "${TEST_REFUSE_REMOVE:-0}" = 0 ]; exit $? ;;
      keys) echo "$7" >> "$FM_HOME/keys"; exit 0 ;;
      pi-trust)
        [ -f "$FM_HOME/trust" ] && [ ! -e "$FM_HOME/submitted" ] || exit 1
        echo "$5 $6" >> "$FM_HOME/trust-answers"
        exit 0 ;;
      plain|composer)
        if [ "$3" = plain ] && [ "${TEST_CLAUDE_CTX:-}" = 1 ]; then
          printf '❯\302\240\n────────────────\nOpus | ctx 61%% | 7d 14%%\n'
          exit 0
        fi
        if [ -f "$FM_HOME/poll-before-brief" ]; then
          rm "$FM_HOME/poll-before-brief"
          if [ -n "${TEST_CORE_AGENT:-}" ]; then
            worktree=$(sed -n 's/^worktree=//p' "$FM_HOME/state/example.meta")
            token=$(sed -n 's/^hc_token=//p' "$FM_HOME/state/example.meta")
            (cd "$worktree" && HOME="$FM_HOME/server-home" TEST_CORE_ARGV="$FM_HOME/argv" \
              bash --noprofile --norc "$FM_HOME/state/.hc-launch-$token") || exit 1
          fi
          FM_TASK_INBOX_GRACE_SECS=0 TEST_CORE_STATE=alive bash -c '
            . "$ROOT/bin/fm-watch.sh"
            inbox_steer_check "$1" example
          ' _ "$5" </dev/null >/dev/null || exit 1
          echo "$5" >> "$FM_HOME/polls"
        fi
        if [ -f "$FM_HOME/trust" ]; then
          [ "$3" = plain ] || exit 1
          if [ -f "$FM_HOME/trust-answers" ]; then rm "$FM_HOME/trust"; fi
          printf ' Trust project folder?\n → Trust\n   Do not trust\n'
          exit 0
        fi
        if [ "$3" = composer ]; then printf '%s\tidle\t1\n' "${TEST_CORE_AGENT:-claude}"; fi
        submitted=$(cat "$FM_HOME/submitted" 2>/dev/null)
        if [ "$submitted" = /exit ]; then
          printf 'Background work is running\n❯ 1. Exit and stop tasks\nEnter to confirm · Esc to cancel\n'
        elif [ "$submitted" = /pending ]; then
          printf '❯ /pending\n'
        elif [ -n "${TEST_CORE_SCREEN:-}" ]; then
          printf '%s\n' "$TEST_CORE_SCREEN"
        else
          printf '❯ \n'
        fi
        exit 0 ;;
      send)
        [ -z "${TEST_CORE_AGENT:-}" ] || [ -s "$FM_HOME/argv" ] || exit 1
        cat > "$FM_HOME/submitted"
        echo started; exit 0 ;;
    esac ;;
esac
exec "$TEST_PYTHON" "$@"
EOF
chmod +x "$fake/queue" "$fake/python3"
TEST_PYTHON=$(command -v python3)
export TEST_PYTHON TEST_QUEUE="$ROOT/bin/fm-queue.py"
if TEST_KEEP_INTENT=1 FM_HOME="$dir/intent" PATH="$fake:$PATH" bash "$ROOT/bin/fm-spawn.sh" example "$dir/intent/projects/demo" --scout --backend herdr-core --harness claude > "$dir/output" 2>&1; then
  fail 'released worker despite failed intent removal'
fi
failed_gen=$(fm_meta_get "$dir/intent/state/example.meta" spawn_gen)
[ -n "$failed_gen" ] && [ -d "$dir/intent/state/example.hc-intent" ] &&
  [ ! -e "$dir/intent/state/.hc-temp-example/launch/launch.$failed_gen.sh" ] &&
  [ ! -e "$dir/intent/submitted" ] || fail "failed intent removal lost evidence or retained a script: $(cat "$dir/output")"
if TEST_INVALIDATE=1 FM_HOME="$dir/validation" PATH="$fake:$PATH" bash "$ROOT/bin/fm-spawn.sh" example "$dir/validation/projects/demo" --scout --backend herdr-core --harness claude > "$dir/output" 2>&1; then
  fail 'released worker after failed binding validation'
fi
[ -L "$dir/validation/state/race.meta" ] && [ ! -e "$dir/validation/submitted" ] || fail "missed validation failure: $(cat "$dir/output")"
failed_gen=$(fm_meta_get "$dir/validation/state/example.meta" spawn_gen)
[ ! -e "$dir/validation/state/.hc-temp-example/launch/launch.$failed_gen.sh" ] || fail 'failed validation retained its private script'
rm "$dir/validation/state/race.meta"
python3 -I "$ROOT/bin/backends/herdr_core.py" validate "$dir/validation" hc:lab:t1 fm-example || fail 'lost allocated binding on validation failure'
pass 'Core preserves the published binding before launcher release'
collision="$dir/validation/state/.hc-launch-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
echo occupied > "$collision"
if TEST_CORE_STATE=dead FM_HOME="$dir/validation" PATH="$fake:$PATH" bash "$ROOT/bin/fm-spawn.sh" example --relaunch > "$dir/output" 2>&1; then
  fail 'published over an existing release'
fi
[ "$(fm_meta_get "$dir/validation/state/example.meta" window)" = hc:lab:t2 ] &&
  [ "$(cat "$collision")" = occupied ] && [ ! -e "$dir/validation/submitted" ] || fail "missed release collision: $(cat "$dir/output")"
failed_gen=$(fm_meta_get "$dir/validation/state/example.meta" spawn_gen)
[ ! -e "$dir/validation/state/.hc-temp-example/launch/launch.$failed_gen.sh" ] || fail 'failed publication retained its private script'
for stage in "$dir/validation/state"/.hc-release.*; do
  [ ! -e "$stage" ] || fail 'failed publication leaked a release copy'
done
pass 'Core release collision preserves the destination without leaking a copy'
pending=$(fm_task_inbox_write "$FM_HOME/state" example 'wait for the brief')
if FM_HOME="$FM_HOME/" PATH="$fake:$PATH" bash "$ROOT/bin/fm-spawn.sh" example "$dir/spawn/projects/demo" --scout --backend herdr-core --harness claude > "$dir/output" 2>&1; then
  fail 'reported success on failed backlog transition'
fi
[ -s "$FM_HOME/submitted" ] && [ "$(cat "$FM_HOME/attempts")" = $'start\nstart' ] || fail "did not reach post-release failure: $(cat "$dir/output")"
[ "$(cat "$FM_HOME/polls")" = hc:lab:t1 ] && [ ! -e "$FM_HOME/state/example.inbox/.ring-state" ] &&
  [ ! -e "$FM_HOME/state/example.inbox/.busy-state" ] || fail 'watcher processed a steer before the first brief'
python3 -I "$ROOT/bin/backends/herdr_core.py" validate "$FM_HOME" hc:lab:t1 fm-example || fail 'lost released binding'
gen=$(fm_meta_get "$FM_HOME/state/example.meta" busy_gen)
[ -n "$gen" ] && [ "$gen" = "$(cat "$FM_HOME/state/example.busy-gen")" ] || fail 'lost busy generation'
pass 'Core preserves a released worker through failed backlog publication'
[ "$(TEST_CLAUDE_CTX=1 PATH="$fake:$PATH" bash "$ROOT/bin/fm-context-use.sh" example)" = 61% ] || fail 'Core Claude context'
line=$(TEST_CLAUDE_CTX=1 PATH="$fake:$PATH" bash "$ROOT/bin/fm-crew-state.sh" example)
case "$line" in 'state: '*' · source: '*' · ctx 61%') ;; *) fail "missing context: $line" ;; esac
pass 'Core Claude context with nonbreaking space appears in crew state'


if FM_CONTROL_EXIT_WAIT=1 FM_CONTROL_POLL=.05 FM_CONTROL_EXIT_RETRIES=1 PATH="$fake:$PATH" bash "$ROOT/bin/fm-control.sh" example exit > "$dir/output" 2>&1; then
  fail 'claimed exit with a live picker'
fi
{ [ "$(cat "$FM_HOME/submitted")" = /exit ] && grep -q 'exit=unconfirmed' "$dir/output"; } || fail "did not reach exit wait: $(cat "$dir/output")"
if grep -qx enter "$FM_HOME/keys" 2>/dev/null; then fail 'confirmed a Core picker'; fi
pass 'Core leaves the Claude exit picker untouched'

: > "$FM_HOME/submitted"
: > "$FM_HOME/keys"
rc=0
FM_SEND_RETRIES=2 FM_SEND_SLEEP=.01 PATH="$fake:$PATH" bash "$ROOT/bin/fm-send.sh" example /pending > "$dir/output" 2>&1 || rc=$?
{ [ "$rc" = 3 ] && [ "$(cat "$FM_HOME/keys")" = enter ] && grep -q 'do not retype' "$dir/output"; } || fail "pending exit $rc: $(cat "$dir/output")"
pass 'fm-send warns against retyping a command still pending after Enter'

task_tmp="$FM_HOME/state/.hc-temp-example"
[ "$(fm_meta_get "$FM_HOME/state/example.meta" tasktmp)" = "$task_tmp" ] && [ -d "$task_tmp/launch" ] || fail 'nonphysical task temp root'
ln -s "$FM_HOME" "$dir/alias"
mkdir "$FM_HOME/state/.hc-temp-neighbor"
"$TEST_QUEUE" start example --file "$FM_HOME/data/backlog.md" >/dev/null
: > "$FM_HOME/state/example.inbox/handled/${pending##*/}.read"
: > "$FM_HOME/submitted"
old_gen=$(fm_meta_get "$FM_HOME/state/example.meta" spawn_gen)
fm_backend_commit_transition herdr-core "$FM_HOME/state" hc "$(fm_transition_record lab:t1 "$old_gen" '' blocked '')"
fm_backend_commit_transition herdr-core "$FM_HOME/state" hc "$(fm_transition_record lab:t3 s999.1 '' blocked '')"
old_marker="$FM_HOME/state/.hc-blocked-hc_lab_t1"
watch_markers=(stale-since dead-reported paused paused-resurfaced)
for family in "${watch_markers[@]}"; do
  echo neighbor > "$FM_HOME/state/.$family-hc_lab_t3"
  echo wait > "$FM_HOME/state/.$family-hc_lab_t1"
done
printf 'dead %s' "$gen" > "$FM_HOME/state/.dead-reported-hc_lab_t1"
relaunch_core() {
  TEST_CORE_STATE=dead PATH="$fake:$PATH" bash "$ROOT/bin/fm-spawn.sh" example --relaunch > "$dir/output" 2>&1
}
if TEST_REFUSE_REMOVE=1 relaunch_core; then fail 'relaunched after refused removal'; fi
[ "$(cat "$FM_HOME/removals")" = hc:lab:t1 ] && [ "$(cat "$old_marker")" = "$old_gen" ] || fail "lost transition before removal: $(cat "$dir/output")"
for family in "${watch_markers[@]}"; do
  [ -f "$FM_HOME/state/.$family-hc_lab_t1" ] || fail "lost $family before removal"
done
relaunch_core || fail "Core relaunch: $(cat "$dir/output")"
[ "$(cat "$FM_HOME/polls")" = $'hc:lab:t1\nhc:lab:t2' ] && fm_task_inbox_delivery_pending "$pending" &&
  [ ! -e "$FM_HOME/state/example.inbox/.ring-state" ] && [ ! -e "$FM_HOME/state/example.inbox/.busy-state" ] ||
  fail 'watcher processed the expired receipt before the replacement brief'
[ "$(fm_meta_get "$FM_HOME/state/example.meta" window)" = hc:lab:t2 ] && [ ! -e "$old_marker" ] &&
  [ "$(cat "$FM_HOME/state/.hc-blocked-hc_lab_t3")" = s999.1 ] || fail 'relaunch did not clear exactly the retired transition'
for family in "${watch_markers[@]}"; do
  [ ! -e "$FM_HOME/state/.$family-hc_lab_t1" ] || fail "relaunch left $family"
  echo wait > "$FM_HOME/state/.$family-hc_lab_t2"
done
printf 'missing hc:lab:t2' > "$FM_HOME/state/.dead-reported-hc_lab_t2"
fm_backend_commit_transition herdr-core "$FM_HOME/state" hc "$(fm_transition_record lab:t2 s999.2 '' blocked '')"
pass 'Core relaunch clears old watcher markers only after confirmed removal'

echo 'Complete.' > "$FM_HOME/data/example/report.md"
echo 'done: fixture' > "$FM_HOME/state/example.status"
PATH="$fake:$PATH" bash "$ROOT/bin/fm-captain-hold.sh" complete example --none >/dev/null
teardown_core() {
  TEST_CORE_STATE=dead FM_HOME="$dir/alias" PATH="$fake:$PATH" bash "$ROOT/bin/fm-teardown.sh" example > "$dir/output" 2>&1
}
mv "$task_tmp" "$dir/saved"
ln -s "$FM_HOME/state/.hc-temp-neighbor" "$task_tmp"
if teardown_core; then fail 'removed a substituted task temp symlink'; fi
[ -L "$task_tmp" ] && [ -f "$FM_HOME/state/example.meta" ] || fail 'lost task on symlink refusal'
rm "$task_tmp"
mv "$dir/saved" "$task_tmp"
teardown_core || fail "alias teardown: $(cat "$dir/output")"
[ "$(cat "$FM_HOME/state/.hc-blocked-hc_lab_t2")" = s999.2 ] || fail 'removed a different generation marker'
for family in "${watch_markers[@]}"; do
  [ ! -e "$FM_HOME/state/.$family-hc_lab_t2" ] || fail "teardown left $family"
  [ "$(cat "$FM_HOME/state/.$family-hc_lab_t3")" = neighbor ] || fail "removed neighboring $family"
done
[ ! -e "$task_tmp" ] && [ ! -e "$FM_HOME/state/example.meta" ] && [ -d "$FM_HOME/state/.hc-temp-neighbor" ] || fail 'inexact task cleanup'
pass 'Core uses one physical task temp root across equivalent home paths'

# Idle screens as Core repaints them for each tool, read from live terminals:
# Pi's blank row between two rules, omp's bare row holding its startup key
# hint above the status row, and agy's separated prompt with its placeholder.
rule=$(printf '\xe2\x94\x80%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24)
core_screen() {
  case "$1" in
    pi) printf 'transcript\n%s\n\n%s\n footer\n' "$rule" "$rule" ;;
    omp) printf '\xe2\x9d\xaf \033[38;2;229;229;231m%60s\033[0m\033[38;2;0;180;255m\xe2\x87\xa7\xe2\x87\xa5\033[0m \033[3m\033[38;2;141;148;163mto change thinking effort\033[0m\n \xcf\x80 \xc2\xb7 \xe2\x97\x94 Qwen4 \xc2\xb7 \xe2\x97\xab 2.2%%/524K\n' '' ;;
    agy) printf 'transcript\n%s\n\033[38;2;138;180;248m> \033[0m\033[38;2;154;160;166mAuto mode: edits & safe commands auto-approved (shift+tab to cycle)\033[0m\n%s ctx 0%% \xe2\x94\x80\xe2\x94\x80\n? for shortcuts\n' "$rule$rule" "$(printf '\xe2\x94\x80%.0s' $(seq 38))" ;;
  esac
}
check_agy_home() {
  local observed
  observed=$(cat "$home/argv.home")
  if [ "$observed" = "$1" ] &&
    jq -e --arg wt "$dir/agy-copies/example/worktree" '.trustedWorkspaces | index($wt) != null' \
      "$observed/.gemini/antigravity-cli/settings.json" >/dev/null; then
    return 0
  else
    fail "Core agy launched with HOME=$observed instead of the registered home $1"
  fi
}
for harness in pi omp agy; do
  home="$dir/$harness"
  cp -R "$dir/template" "$home"
  mkdir "$home/server-home"
  expected_removals=hc:lab:t1
  printf '%s\n' "$dir/$harness-copies" > "$home/config/git-worktree-root"
  screen=$(core_screen "$harness")
  core() {
    FM_HOME="$home" FM_QUEUE_TEST_CLI="$TEST_QUEUE" TEST_CORE_AGENT="$harness" TEST_CORE_SCREEN="$screen" \
      PATH="$fake:$PATH" bash "$ROOT/bin/$1" example "${@:2}" > "$dir/output" 2>&1
  }
  spawn_args=("$home/projects/demo" --scout --backend herdr-core --harness "$harness")
  if [ "$harness" = pi ]; then
    mkdir "$dir/work account"
    touch "$dir/work account/work-login" "$home/trust"
    model=$(FM_TEST_AMBIENT_PI_CODING_AGENT_DIR="$dir/work account" HC_LAB_MODEL_PI=work/example \
      python3 -B - "$ROOT/tests/herdr-core-live.py" "$home/config" <<'PY'
from pathlib import Path
import runpy
import sys
print(runpy.run_path(sys.argv[1])["configure_probe"]("pi", Path(sys.argv[2])))
PY
    )
    spawn_args+=(--model "$model")
  fi
  if [ "$harness" = agy ]; then
    bad_home="$dir/untrusted"
    mkdir -p "$bad_home/.gemini/antigravity-cli"
    echo invalid > "$bad_home/.gemini/antigravity-cli/settings.json"
    if HOME="$bad_home" core fm-spawn.sh "${spawn_args[@]}"; then fail 'Core released an untrusted agy worker'; fi
    grep -q 'could not pre-register agy workspace trust' "$dir/output" &&
      [ ! -e "$home/state/example.meta" ] && [ ! -e "$home/poll-before-brief" ] &&
      [ ! -e "$home/argv" ] && [ ! -e "$home/submitted" ] || fail "Core agy trust refusal: $(cat "$dir/output")"
  fi
  core fm-spawn.sh "${spawn_args[@]}" || fail "Core $harness spawn: $(cat "$dir/output")"
  case "$harness" in
    pi)
      [ "$(cat "$home/trust-answers")" = "hc:lab:t1 fm-example" ] || fail 'Core Pi trust answer missing or repeated'
      [ "$(cat "$home/argv.root")" = "$dir/work account" ] || fail 'Core Pi switched accounts'
      args=(--provider work --model work/example -e "$home/state/example.pi-ext.ts") ;;
    omp) args=(--config "$ROOT/.omp/fm-worker-overlay.yml" --auto-approve
               --cwd "$dir/omp-copies/example/worktree" -e "$home/state/example.omp-ext.ts") ;;
    agy)
      check_agy_home "$HOME"
      args=(--dangerously-skip-permissions) ;;
  esac
  printf '%s\0' "$fake/$harness" "${args[@]}" | cmp - "$home/argv" || fail "Core $harness interactive launch argv"
  brief=$(cat "$home/data/example/launch-brief.md")
  [[ "$brief" == *"$(cat "$home/data/example/brief.md")"* ]] || fail "Core $harness omitted the fixture task"
  printf '\xe2\x81\xa3FIRSTMATE_OP: v1 launch-brief: %s' "$brief" | cmp - "$home/submitted" ||
    fail "Core $harness did not submit the encoded launch brief"
  [ "$(fm_meta_get "$home/state/example.meta" harness)" = "$harness" ] || fail "Core $harness binding"
  python3 -I "$ROOT/bin/backends/herdr_core.py" validate "$home" hc:lab:t1 fm-example || fail "Core refused the $harness binding"
  core fm-send.sh 'private steer' || fail "Core $harness steer: $(cat "$dir/output")"
  grep -q 'Firstmate instruction waiting' "$home/submitted" || fail "Core $harness steer did not ring the inbox doorbell"
  FM_CONTROL_EXIT_WAIT=1 FM_CONTROL_POLL=.05 core fm-control.sh exit || fail "Core $harness exit: $(cat "$dir/output")"
  { [ "$(cat "$home/submitted")" = /quit ] && grep -q "stopped example harness=$harness backend=herdr-core" "$dir/output"; } || fail "Core $harness exit was not /quit: $(cat "$dir/output")"
  if [ "$harness" = agy ]; then
    if HOME="$bad_home" TEST_CORE_STATE=dead core fm-spawn.sh --relaunch; then fail 'Core relaunched untrusted agy'; fi
    grep -q 'could not pre-register agy workspace trust' "$dir/output" &&
      [ ! -e "$home/removals" ] || fail "Core retired agy before trust: $(cat "$dir/output")"
    next_home="$dir/replacement's home"
    mkdir "$next_home"
    ln -s "$next_home" "$dir/agy-home"
    echo TEST_CORE_ARGV > "$home/config/launch-env-allowlist"
    rm "$home/argv" "$home/argv.home"
    HOME="$dir/agy-home" TEST_CORE_STATE=dead core fm-spawn.sh --relaunch || fail "Core agy relaunch: $(cat "$dir/output")"
    check_agy_home "$next_home"
    FM_CONTROL_EXIT_WAIT=1 FM_CONTROL_POLL=.05 core fm-control.sh exit || fail "Core agy replacement exit: $(cat "$dir/output")"
    expected_removals=$'hc:lab:t1\nhc:lab:t2'
  fi
  echo 'Complete.' > "$home/data/example/report.md"
  echo 'done: fixture' > "$home/state/example.status"
  FM_HOME="$home" PATH="$fake:$PATH" bash "$ROOT/bin/fm-captain-hold.sh" complete example --none >/dev/null
  TEST_CORE_STATE=dead core fm-teardown.sh || fail "Core $harness teardown: $(cat "$dir/output")"
  [ "$(cat "$home/removals")" = "$expected_removals" ] && [ ! -e "$home/state/example.meta" ] &&
    [ ! -e "$home/state/.hc-temp-example" ] || fail "Core $harness teardown left its binding"
  pass "Core launches, steers, exits and tears down $harness"
done
