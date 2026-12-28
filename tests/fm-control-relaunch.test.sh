#!/usr/bin/env bash
# fm-control.sh relaunch: the transactional replace-the-agent verb.
#
# Relaunch replaces durable runtime identity, so these
# tests pin the transaction itself, hermetically (stubbed session provider, no
# real agent):
#   1. A same-harness relaunch keeps every identity axis and reuses the SAME
#      endpoint and worktree - it replaces an agent, it never forks a task.
#   2. A harness switch is one ordinary relaunch: the record follows, the
#      previous harness's per-task wiring is cleared, and profile axes chosen
#      for the old harness do not silently carry to the new one.
#   3. The progress note is required where the replacement needs it, lands in
#      the instructions the replacement reads, and never rewrites a charter.
#   4. A refusal before the agent is stopped changes nothing.
#   5. A launch failure after the agent is stopped keeps the prior record,
#      reports the concrete state, and preserves the work.
#   6. fm-spawn --relaunch refuses on its own: a live agent, a contradicting
#      flag, an extra positional, or a backend that cannot prove the previous
#      agent exited.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-trace-context-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-tasks-axi-lib.sh"

CONTROL="$ROOT/bin/fm-control.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
PROMOTE="$ROOT/bin/fm-promote.sh"
BRIEF="$ROOT/bin/fm-brief.sh"
# fm_test_tmproot's own cleanup trap fires when its command substitution exits,
# so recreate the root before resolving it and clean it up from this file's trap.
TMP_ROOT=$(fm_test_tmproot fm-control-relaunch)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd)
# Simulate an independent writer preserving legacy private metadata. The Relay
# adapter is retired; the relaunch lock/rollback guarantees still apply.
META_WRITER="$TMP_ROOT/legacy-meta-writer.sh"
cat > "$META_WRITER" <<'SH'
#!/usr/bin/env bash
set -eu
. "$FM_ROOT_OVERRIDE/bin/fm-wake-lib.sh"
. "$FM_ROOT_OVERRIDE/bin/fm-backlog-transition-lib.sh"
state="$FM_HOME/state"
meta="$state/$1.meta"
shift
lock=$(fm_meta_lock_path "$meta")
fm_lock_acquire_wait "$lock"
trap 'fm_lock_release "$lock"' EXIT
pending=$(mktemp "$state/.legacy-meta.XXXXXX")
cat "$meta" > "$pending"
printf '%s\n' "$@" >> "$pending"
fm_backlog_atomic_transition publish "$pending" "$meta" "task record" "$state"
SH
chmod +x "$META_WRITER"
TASK_TMPS=()

relaunch_cleanup() {
  local d status=$?
  for d in "${TASK_TMPS[@]:-}"; do
    [ -z "$d" ] || fm_test_remove_tree "$d" || status=1
  done
  fm_test_cleanup || status=1
  exit "$status"
}
trap relaunch_cleanup EXIT

# The same lifecycle-modelling fake Herdr provider as tests/fm-control.test.sh:
# the stateful fake (tests/fixtures.sh) plus a hook whose model is files under
# $FM_FAKE_DIR. The harness's exit command stops the agent, a launch-brief
# literal starts the harness named in `becomes`, an empty `windows` file closes
# the task's pane, `cwd` is the pane's current directory, and `agent-unreadable`
# makes the agent read fail without a definitive answer.
make_provider_stub() {  # <dir>
  local fb="$1/fakebin"
  mkdir -p "$fb"
  fm_test_fake_herdr "$fb"
  cat > "$fb/.herdr-hook" <<'SH'
#!/usr/bin/env bash
set -u
D=$FM_FAKE_DIR
STATE="${0%/*}/.herdr-state.json"
resolve_staged() {  # <payload>: a `. '<file>'` line reads back as the staged file
  case "$1" in
    ". '"*"'") staged=${1#". '"}; staged=${staged%"'"}; if [ -f "$staged" ]; then cat "$staged"; return; fi ;;
  esac
  printf '%s' "$1"
}
case "${1:-} ${2:-}" in
  "pane send-text")
    payload=$(resolve_staged "${4:-}")
    printf '%s\n' "$payload" >> "$D/literal"
    printf '%s' "${4:-}" >> "$D/composer"
    case "$payload" in
      /exit|/quit)
        printf 'zsh' > "$D/command"
        [ -z "${FM_FAKE_EXIT_TRANSPORT_FAIL_AFTER_STOP:-}" ] || exit 1
        ;;
      *'encode launch-brief'* | *'Firstmate operational input waiting: read'*)
        cat "$D/becomes" > "$D/command"
        [ -z "${FM_FAKE_LAUNCH_TRANSPORT_FAIL_AFTER_START:-}" ] || exit 1
        ;;
    esac ;;
  "pane run")
    payload=${4:-}
    printf '%s\n' "$payload" >> "$D/keys"
    case "$payload" in
      'export GOTMPDIR='*)
        if [ -n "${FM_FAKE_TRACE_PREPARE:-}" ]; then
          : > "$FM_FAKE_TRACE_PREPARE"
          while [ ! -e "$FM_FAKE_TRACE_RELEASE" ]; do /bin/sleep 0.01; done
        fi
        ;;
      'export TRACEPARENT='*)
        [ -z "${FM_FAKE_TRACE_EXPORTED:-}" ] || : > "$FM_FAKE_TRACE_EXPORTED"
        ;;
    esac ;;
  "pane send-keys")
    case "${4:-}" in
      enter) key=Enter ;; escape) key=Escape ;; ctrl+c) key=C-c ;; ctrl+u) key=C-u ;; *) key=${4:-} ;;
    esac
    printf '%s\n' "$key" >> "$D/keys"
    case "$key" in Enter|C-u|C-c) : > "$D/composer" ;; esac ;;
  "pane read")
    [ -z "${FM_FAKE_COMPOSER_READ_FAIL:-}" ] || exit 1 ;;
  "pane get")
    if [ -n "${FM_FAKE_CWD_RACE_READY:-}" ]; then
      : > "$FM_FAKE_CWD_RACE_READY"
      /bin/sleep 1
    fi ;;
  "tab create")
    label=
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[$i]}" != --label ] || label=${args[$((i + 1))]:-}; done
    printf '%s\n' "$label" >> "$D/windows"
    printf '%s\n' "$label" >> "$D/created-windows" ;;
  "workspace create")
    printf '%s\n' "${FM_FAKE_DIR##*/}" >> "$D/created-sessions" ;;
esac
if [ -f "$D/agent-unreadable" ] && [ "${1:-} ${2:-}" = "agent get" ]; then
  printf '{"error":{"code":"agent_detection_failed","message":"agent state unavailable"}}\n'
  exit 1
fi
# Mirror the model into the panes the next call reads.
screen="$D/screen"
typed=$(cat "$D/composer" 2>/dev/null)
if [ -z "$typed" ]; then
  printf '╭────╮\n│    │\n╰────╯\n' > "$screen"
else
  rule=$(printf '%*s' "$((${#typed} + 2))" '' | sed 's/ /─/g')
  printf '╭%s╮\n│ %s │\n╰%s╯\n' "$rule" "$typed" "$rule" > "$screen"
fi
agent=$(cat "$D/command" 2>/dev/null)
case "$agent" in zsh|bash|sh|-zsh) agent='' ;; esac
if [ ! -s "$D/windows" ]; then
  jq '.tabs = []' "$STATE" > "$STATE.tmp.$$" && mv "$STATE.tmp.$$" "$STATE"
else
  jq --arg a "$agent" --arg c "$screen" --arg d "$(cat "$D/cwd" 2>/dev/null)" \
    '.tabs |= map(.agent = $a | .screen = $c | .cwd = $d)' \
    "$STATE" > "$STATE.tmp.$$" && mv "$STATE.tmp.$$" "$STATE"
fi
exit 0
SH
  chmod +x "$fb/.herdr-hook"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
[ -z "${FM_FAKE_LOCK_WAITING:-}" ] || : > "$FM_FAKE_LOCK_WAITING"
exit 0
SH
  chmod +x "$fb/sleep"
}

# new_case <name> [id] -> echoes a case dir with a live claude ship task.
new_case() {
  local id=${2:-t1} dir="$TMP_ROOT/$1-$RANDOM"
  mkdir -p "$dir/home/state" "$dir/home/data" "$dir/fake"
  : > "$dir/fake/literal"
  : > "$dir/fake/keys"
  printf 'claude' > "$dir/fake/command"
  printf 'claude' > "$dir/fake/becomes"
  printf '%s\n' "fm-$id" > "$dir/fake/windows"
  make_provider_stub "$dir"
  printf '%s\n' "$dir"
}

# add_ship_task <case-dir> <id> [harness] [session] [project-name]
add_ship_task() {
  local dir=$1 id=$2 harness=${3:-claude} ses=${4:-fmses}
  local home="$dir/home" proj="$dir/${5:-proj}" wt
  # A native task copy; $dir/wt names it for the assertions below.
  mkdir -p "$home/config"
  printf '%s\n' "$home.task-copies" > "$home/config/git-worktree-root"
  wt=$(fm_test_native_task_worktree "$home" "$id" "$proj" "task-$id") || fail "could not create the native copy for $id"
  ln -sfn "$wt" "$dir/wt"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
# Task
## Captain's intent
Exercise relaunch behavior for $id.

## Firstmate spec
Preserve the task while replacing its agent process.
EOF
  {
    echo "window=$ses:w$id:p1"
    echo "endpoint_task_id=$id"
    echo backend=herdr
    echo "herdr_session=$ses"
    echo "herdr_workspace_id=w$id"
    echo "herdr_tab_id=w$id:t1"
    echo "herdr_pane_id=w$id:p1"
    echo allocator=git
    echo "worktree=$wt"
    echo "project=$(cd "$proj" && pwd -P)"
    echo "harness=$harness"
    echo "kind=ship"
    echo "mode=no-mistakes"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "model=default"
    echo "effort=default"
  } > "$home/state/$id.meta"
  printf '%s\n' "fm-$id" > "$dir/fake/windows"
  printf '%s' "$wt" > "$dir/fake/cwd"
  fm_test_herdr_seed "$dir/fakebin" "$id" "" "$wt"
  TASK_TMPS+=("/tmp/fm-$id")
}

run_control() {  # <case-dir> <args...>
  local dir=$1; shift
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), and a relaunch reaches it through fm-control.sh, so this runs against a throwaway HOME;
  # without it this suite would write the developer's real ~/.claude.json.
  mkdir -p "$dir/user-home"
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_SESSION -u HERDR_SOCKET_PATH \
    -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID \
    PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' \
    FM_SPAWN_NO_GUARD=1 \
    FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
    FM_REAL_GIT="${FM_REAL_GIT:-}" FM_FAKE_GIT_FAILURE="${FM_FAKE_GIT_FAILURE:-}" \
    FM_REAL_MV="${FM_REAL_MV:-}" FM_FAKE_COMPLETE_JOURNAL_MV_FAIL="${FM_FAKE_COMPLETE_JOURNAL_MV_FAIL:-}" \
    FM_FAKE_META_PUBLISH_MV_FAIL="${FM_FAKE_META_PUBLISH_MV_FAIL:-}" \
    FM_FAKE_TRACE_PREPARE="${FM_FAKE_TRACE_PREPARE:-}" \
    FM_FAKE_TRACE_RELEASE="${FM_FAKE_TRACE_RELEASE:-}" \
    FM_FAKE_META_WRITER_READY="${FM_FAKE_META_WRITER_READY:-}" \
    FM_FAKE_TRACE_EXPORTED="${FM_FAKE_TRACE_EXPORTED:-}" \
    "$CONTROL" "$@" 2>&1
}

run_spawn() {  # <case-dir> <args...>
  local dir=$1; shift
  # A claude spawn pre-registers workspace trust in the launching user's own
  # store (bin/fm-claude-trust.sh), so it runs against a throwaway HOME;
  # without it this suite would write the developer's real ~/.claude.json.
  mkdir -p "$dir/user-home"
  env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_SESSION -u HERDR_SOCKET_PATH \
    -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID FM_BACKEND=herdr \
    PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' \
    FM_SPAWN_NO_GUARD=1 \
    "$SPAWN" "$@" 2>&1
}

meta_field() {  # <case-dir> <id> <key>
  grep "^$3=" "$1/home/state/$2.meta" | tail -1 | cut -d= -f2-
}

journal_field() {  # <case-dir> <id> <key>
  grep "^$3=" "$1/home/state/$2.control-relaunch" | tail -1 | cut -d= -f2-
}

make_git_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/git" <<'SH'
#!/usr/bin/env bash
case "${FM_FAKE_GIT_FAILURE:-}:$*" in
  head:*' rev-parse --verify HEAD'|head:*' symbolic-ref -q HEAD') exit 128 ;;
  status:*' status --porcelain') exit 128 ;;
esac
exec "$FM_REAL_GIT" "$@"
SH
  chmod +x "$1/fakebin/git"
}

make_mv_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/mv" <<'SH'
#!/usr/bin/env bash
if [ -n "${FM_TEST_NOTES_TARGET:-}" ] && [ ! -e "$FM_TEST_NOTES_TARGET.intent-edit" ]; then
  brief="${FM_TEST_NOTES_TARGET%/*}/brief.md"
  if [ "${!#}" = "$FM_TEST_NOTES_TARGET" ] || [ "${!#}" = "$brief" ]; then
    awk '/^## Firstmate spec$/ { print "Captain clarification during publication.\n" } { print }' "$brief" > "$brief.edit"
    "$FM_REAL_MV" "$brief.edit" "$brief" || exit 1
    : > "$FM_TEST_NOTES_TARGET.intent-edit"
  fi
fi
if [ -n "${FM_TEST_REFUSE_NOTES_PUBLISH:-}" ] && [ "${!#}" = "$FM_TEST_REFUSE_NOTES_PUBLISH" ]; then
  for path in "$@"; do
    if [ -f "$path" ] && grep -q '^Context rotation 1:' "$path"; then
      exit 1
    fi
  done
fi
if [ -n "${FM_FAKE_COMPLETE_JOURNAL_MV_FAIL:-}" ]; then
  for path in "$@"; do
    if [ -f "$path" ] && grep -Fqx 'phase=complete' "$path"; then
      exit 1
    fi
  done
fi
if [ -n "${FM_FAKE_META_PUBLISH_MV_FAIL:-}" ]; then
  for path in "$@"; do
    [ "$path" != "$FM_FAKE_META_PUBLISH_MV_FAIL" ] || exit 1
  done
fi
source_path=
target_path=
for path in "$@"; do
  source_path=$target_path
  target_path=$path
done
if [ -n "${FM_FAKE_META_WRITER_TARGET:-}" ] \
   && [ "$target_path" = "$FM_FAKE_META_WRITER_TARGET" ] \
   && grep -q '^x_request=' "$source_path" 2>/dev/null; then
  : > "$FM_FAKE_META_WRITER_READY"
  while [ ! -e "$FM_FAKE_META_WRITER_RELEASE" ]; do /bin/sleep 0.01; done
fi
exec "$FM_REAL_MV" "$@"
SH
  chmod +x "$1/fakebin/mv"
}

make_rm_failure_stub() {  # <case-dir>
  cat > "$1/fakebin/rm" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ -n "${FM_FAKE_RM_FAIL_PATH:-}" ] && [ "$arg" = "$FM_FAKE_RM_FAIL_PATH" ]; then
    exit 1
  fi
done
exec "$FM_REAL_RM" "$@"
SH
  chmod +x "$1/fakebin/rm"
}

# Give a case home a real backlog carrying <id>, so the relaunch path's paired
# backlog transition (bin/fm-backlog-transition-lib.sh) is live rather than
# skipped for want of a backlog file.
seed_backlog() {  # <case-dir> <id> <queued|in_flight>
  local dir=$1 id=$2 want=$3 file="$1/home/data/backlog.md"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$file"
  tasks-axi add "$id" "relaunch fixture task" --kind ship --file "$file" >/dev/null
  [ "$want" != in_flight ] || tasks-axi start "$id" --file "$file" >/dev/null
}

backlog_state() {  # <case-dir> <id>
  tasks-axi show "$2" --file "$1/home/data/backlog.md" 2>/dev/null |
    sed -n 's/^  state: *//p' | head -1
}

# Shadow tasks-axi so every `start` fails and every other verb is real. A
# relaunch that re-reads the row before acting never calls it; one that assumes
# it must re-run the transition trips over it.
break_tasks_axi_start() {  # <case-dir>
  local dir=$1 real
  real=$(command -v tasks-axi)
  cat > "$dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ]; then
  echo 'error: "start refused"' >&2
  exit 1
fi
exec "$real" "\$@"
SH
  chmod +x "$dir/fakebin/tasks-axi"
}

# --- 1. same-harness relaunch -----------------------------------------------

# One recovery scenario across two registered projects in the same home.
# Providers are the existing disposable Herdr fakes; Git copies are real fixtures.
test_two_project_recovery_preserves_independent_approval_and_work() {
  local alpha beta home out rc beta_before alpha_base beta_base
  alpha=$(new_case two-project-alpha alpha-recovery)
  beta=$(new_case two-project-beta beta-recovery)
  home="$alpha/home"
  rmdir "$beta/home/state" "$beta/home/data" "$beta/home"
  ln -s "$home" "$beta/home"
  add_ship_task "$alpha" alpha-recovery claude fmses alpha
  add_ship_task "$beta" beta-recovery claude fmses beta
  sed -i 's/mode=no-mistakes/mode=local-only/' "$home/state/alpha-recovery.meta"
  sed -i 's/mode=no-mistakes/mode=direct-PR/; s/yolo=off/yolo=on/' "$home/state/beta-recovery.meta"
  printf 'branch=task-alpha-recovery\n' >> "$home/state/alpha-recovery.meta"
  printf 'branch=task-beta-recovery\n' >> "$home/state/beta-recovery.meta"
  mkdir -p "$home/config"
  fm_test_tasks_toml "$home/.tasks.toml"
  cat > "$home/data/backlog.md" <<'MD'
# Backlog

## In flight

- [ ] alpha-recovery - Alpha recovery
- [ ] beta-recovery - Beta recovery

## Queued

## Done
MD
  cat > "$home/data/projects.md" <<'MD'
- alpha [local-only] - fixture
- beta [direct-PR +yolo] - fixture
MD
  alpha_base=$(git -C "$alpha/alpha" rev-parse HEAD)
  beta_base=$(git -C "$beta/beta" rev-parse HEAD)
  printf 'alpha private work\n' > "$alpha/wt/kept"
  printf 'beta private work\n' > "$beta/wt/kept"
  printf 'needs-decision [key=alpha-scope]: choose alpha scope\n' > "$home/state/alpha-recovery.status"
  printf 'working: beta remains independent\n' > "$home/state/beta-recovery.status"
  beta_before=$(cat "$home/state/beta-recovery.meta")
  out=$(run_control "$alpha" alpha-recovery relaunch --note 'recover alpha only'); rc=$?
  expect_code 0 "$rc" "two-project alpha recovery failed: $out"
  [ "$(cat "$home/state/beta-recovery.meta")" = "$beta_before" ] || fail "alpha recovery rewrote beta metadata"
  [ "$(cat "$beta/wt/kept")" = 'beta private work' ] || fail "alpha recovery lost beta work"
  [ "$(cat "$alpha/wt/kept")" = 'alpha private work' ] || fail "recovery lost alpha work"
  [ "$(meta_field "$alpha" alpha-recovery mode)" = local-only ] || fail "alpha changed delivery mode"
  [ "$(meta_field "$alpha" alpha-recovery yolo)" = off ] || fail "alpha borrowed beta approval"
  [ "$(meta_field "$alpha" alpha-recovery worktree)" = "$(cd "$alpha/wt" && pwd -P)" ] || fail "alpha recovered into another project"
  [ "$(git -C "$alpha/alpha" rev-parse HEAD)" = "$alpha_base" ] || fail "recovery landed alpha"
  [ "$(git -C "$beta/beta" rev-parse HEAD)" = "$beta_base" ] || fail "recovery landed beta"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-captain-hold.sh" hold alpha-recovery --reason 'Fixture approval required') \
    || fail "could not register the fixture approval gate: $out"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-merge-local.sh" alpha-recovery 2>&1); rc=$?
  [ "$rc" -ne 0 ] || fail "held alpha landed without its own approval"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-merge-local.sh" beta-recovery 2>&1); rc=$?
  [ "$rc" -ne 0 ] || fail "beta's direct-PR policy allowed a local landing"
  printf '%s\n' 'approved fixture landing' > "$alpha/approval.txt"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-captain-hold.sh" answer alpha-recovery --release --decision-file "$alpha/approval.txt") \
    || fail "fixture approval did not release alpha: $out"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-merge-local.sh" alpha-recovery 2>&1) \
    || fail "approved alpha could not land: $out"
  [ "$(git -C "$alpha/alpha" rev-parse HEAD)" = "$(git -C "$alpha/wt" rev-parse HEAD)" ] || fail "alpha landing missed its recovered head"
  [ "$(git -C "$beta/beta" rev-parse HEAD)" = "$beta_base" ] || fail "alpha approval landed beta"
  [ "$(cat "$home/state/beta-recovery.meta")" = "$beta_before" ] || fail "alpha landing changed beta policy"
  [ "$(cat "$home/state/beta-recovery.status")" = 'working: beta remains independent' ] || fail "alpha approval rewrote beta outcome"
  pass "two-project recovery preserves isolated work, separate policies and explicit approval"
}

test_same_harness_relaunch_keeps_identity_and_reuses_the_endpoint() {
  local dir out rc gen_before gen_after
  dir=$(new_case same rl1)
  add_ship_task "$dir" rl1 claude
  out=$(run_control "$dir" rl1 exit); rc=$?
  expect_code 0 "$rc" "exit before relaunch should succeed: $out"
  [ -n "$(meta_field "$dir" rl1 worker_stopped)" ] || fail "exit did not record its stop"
  gen_before=$("$ROOT/bin/fm-busy-event.sh" arm "$dir/home/state" rl1)
  printf 'busy_gen=%s\n' "$gen_before" >> "$dir/home/state/rl1.meta"
  out=$(run_control "$dir" rl1 relaunch --note "stopped mid-refactor"); rc=$?
  expect_code 0 "$rc" "a same-harness relaunch should succeed"$'\n'"$out"
  assert_contains "$out" "relaunched rl1 harness=claude from=claude" "the outcome should name the transition"
  [ "$(meta_field "$dir" rl1 window)" = "fmses:wrl1:p1" ] \
    || fail "the endpoint must be reused, not recreated"
  [ "$(meta_field "$dir" rl1 worktree)" = "$(cd "$dir/wt" && pwd -P)" ] \
    || fail "the worktree must be reused, not reallocated"
  [ "$(meta_field "$dir" rl1 kind)" = ship ] || fail "kind must survive the relaunch"
  [ "$(meta_field "$dir" rl1 project)" = "$dir/proj" ] || fail "project must survive the relaunch"
  [ -z "$(meta_field "$dir" rl1 worker_stopped)" ] || fail "replacement kept the old stop receipt"
  out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
    FM_ROOT_OVERRIDE="$dir/home" "$ROOT/bin/fm-send.sh" rl1 --key Enter 2>&1); rc=$?
  expect_code 0 "$rc" "replacement worker refused a typed key: $out"
  gen_after=$(meta_field "$dir" rl1 busy_gen)
  [ -n "$gen_after" ] && [ "$gen_after" != "$gen_before" ] \
    || fail "a relaunch must arm a fresh busy generation, got '$gen_after'"
  [ "$(journal_field "$dir" rl1 phase)" = complete ] \
    || fail "the transaction journal should end complete"
  assert_grep "/exit" "$dir/fake/literal" "the previous agent should have been exited"
  assert_grep "cd -- '$(cd "$dir/wt" && pwd -P)'" "$dir/fake/keys" "the replacement launch must enter the recorded worktree"
  assert_grep "Firstmate operational input waiting: read" "$dir/fake/literal" "the replacement should have been launched"
  pass "fm-control relaunch: a same-harness relaunch replaces the agent in the same endpoint and worktree"
}

test_native_relaunch_preserves_copy_and_reservation() {
  local dir wt before inventory out
  dir=$(new_case native rl-native)
  add_ship_task "$dir" rl-native claude
  wt=$(meta_field "$dir" rl-native worktree)
  printf 'unfinished work\n' > "$wt/user-work"
  before=$(cat "$dir/home/state/rl-native.git-worktree")
  inventory=$(git -C "$dir/proj" worktree list --porcelain)
  out=$(run_control "$dir" rl-native relaunch --note 'continue in the recorded native copy')
  expect_code 0 "$?" "native relaunch failed: $out"
  [ "$(meta_field "$dir" rl-native allocator)" = git ] || fail 'relaunch changed the recorded allocator'
  [ "$(meta_field "$dir" rl-native worktree)" = "$wt" ] || fail 'native relaunch changed copy'
  [ "$(cat "$wt/user-work")" = 'unfinished work' ] || fail 'native relaunch lost uncommitted work'
  [ "$(cat "$dir/home/state/rl-native.git-worktree")" = "$before" ] || fail 'native relaunch changed reservation'
  [ "$(git -C "$dir/proj" worktree list --porcelain)" = "$inventory" ] || fail 'native relaunch allocated another copy'
  pass 'native relaunch retains its copy, dirty work, reservation and recorded allocator'
}

test_relaunch_refuses_before_exit_when_the_composer_holds_pending_text() {
  local dir out rc
  dir=$(new_case pending-exit rl43)
  add_ship_task "$dir" rl43 claude
  printf 'i' > "$dir/fake/composer"

  out=$(run_control "$dir" rl43 relaunch --note "preserve the pending draft"); rc=$?

  expect_code 1 "$rc" "a relaunch must refuse before typing an exit command into pending composer text"
  assert_contains "$out" "composer visibly holds pending text" \
    "the refusal should name the pending composer text"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "a pending composer refusal must leave the old agent running"
  assert_no_grep "/exit" "$dir/fake/literal" \
    "the exit command must not be concatenated onto pending composer text"
  pass "fm-control relaunch: pending composer text refuses before the exit command is typed"
}

test_relaunch_refuses_before_exit_when_the_composer_state_is_unproven() {
  local dir out rc
  dir=$(new_case unproven-exit rl44)
  add_ship_task "$dir" rl44 claude

  out=$(FM_FAKE_COMPOSER_READ_FAIL=1 \
    run_control "$dir" rl44 relaunch --note "preserve on an unreadable composer"); rc=$?

  expect_code 1 "$rc" "a relaunch must refuse before typing an exit command when the composer state cannot be proven empty"
  assert_contains "$out" "not proven empty" \
    "the refusal should name the unproven composer state, not claim pending text"
  assert_not_contains "$out" "visibly holds pending text" \
    "an unreadable composer is not the same claim as observed pending text"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "an unproven composer refusal must leave the old agent running"
  assert_no_grep "/exit" "$dir/fake/literal" \
    "the exit command must not be typed when the composer state is not proven empty"
  pass "fm-control relaunch: an unreadable composer fails safe before the exit command is typed"
}

test_relaunch_from_linked_home_preserves_recorded_worktree() {
  local dir out rc head fetch_head
  dir=$(new_case linked-home rl42)
  add_ship_task "$dir" rl42 claude
  git -C "$dir/proj" worktree add --quiet --detach "$dir/linked-home" HEAD
  sed "s|^project=.*|project=$(cd "$dir/linked-home" && pwd -P)|" "$dir/home/state/rl42.meta" > "$dir/linked.meta"
  mv "$dir/linked.meta" "$dir/home/state/rl42.meta"
  # The task was allocated from the linked spawning home, so its reservation names it.
  sed "s|^project=.*|project=$(cd "$dir/linked-home" && pwd -P)|" "$dir/home/state/rl42.git-worktree" > "$dir/linked.reservation"
  mv "$dir/linked.reservation" "$dir/home/state/rl42.git-worktree"
  printf 'committed task work\n' > "$dir/wt/task.txt"
  git -C "$dir/wt" add task.txt
  git -C "$dir/wt" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm task-work
  head=$(git -C "$dir/wt" rev-parse HEAD)
  printf 'unfinished task work\n' >> "$dir/wt/task.txt"
  fetch_head=$(git -C "$dir/wt" rev-parse --git-path FETCH_HEAD)

  out=$(run_control "$dir" rl42 relaunch --note "continue from linked home"); rc=$?
  if [ "${FM_TEST_EVIDENCE:-0}" = 1 ]; then
    printf '# evidence begin: linked-home relaunch\n'
    printf '$ bin/fm-control.sh rl42 relaunch --note "continue from linked home"\n%s\nexit=%s\n' "$out" "$rc"
    printf 'worker HEAD before=%s after=%s\n' "$head" "$(git -C "$dir/wt" rev-parse HEAD)"
    printf 'saved task metadata:\n'; cat "$dir/home/state/rl42.meta"
    printf 'worker status:\n'; git -C "$dir/wt" status --short
    printf 'preserved task.txt:\n'; cat "$dir/wt/task.txt"
    if [ -e "$fetch_head" ]; then
      printf 'worker FETCH_HEAD:\n'; cat "$fetch_head"
    else
      printf 'worker FETCH_HEAD absent\n'
    fi
    printf '# evidence end\n'
  fi
  expect_code 0 "$rc" "a linked spawning home should relaunch its recorded copy"$'\n'"$out"
  [ "$(meta_field "$dir" rl42 worktree)" = "$(cd "$dir/wt" && pwd -P)" ] || fail "relaunch replaced the recorded copy"
  [ "$(meta_field "$dir" rl42 project)" = "$(cd "$dir/linked-home" && pwd -P)" ] || fail "relaunch replaced the linked spawning home"
  [ "$(git -C "$dir/wt" rev-parse HEAD)" = "$head" ] || fail "relaunch reset committed task work"
  assert_grep 'unfinished task work' "$dir/wt/task.txt" "relaunch discarded unfinished task work"
  [ ! -e "$fetch_head" ] || fail "relaunch fetched instead of preserving the recorded copy"
  pass "fm-control relaunch: a linked spawning home preserves committed and unfinished work in the recorded copy"
}

test_relaunch_preserves_durable_task_metadata() {
  local dir out rc
  dir=$(new_case durable-meta rl19)
  add_ship_task "$dir" rl19 claude
  {
    printf '%s\n' 'pr=https://github.com/example/repo/pull/19'
    printf '%s\n' 'pr_head=feature/relaunch'
    printf '%s\n' 'x_request=request-19'
    printf '%s\n' 'decisions_reviewed=1'
  } >> "$dir/home/state/rl19.meta"

  out=$(run_control "$dir" rl19 relaunch --note "continuing review work"); rc=$?
  expect_code 0 "$rc" "relaunch should preserve durable metadata"$'\n'"$out"
  [ "$(meta_field "$dir" rl19 pr)" = "https://github.com/example/repo/pull/19" ] \
    || fail "the task PR must survive relaunch"
  [ "$(meta_field "$dir" rl19 pr_head)" = "feature/relaunch" ] \
    || fail "the task PR head must survive relaunch"
  [ "$(meta_field "$dir" rl19 x_request)" = "request-19" ] \
    || fail "the task X request must survive relaunch"
  [ "$(meta_field "$dir" rl19 decisions_reviewed)" = 1 ] \
    || fail "the task decision state must survive relaunch"
  pass "fm-control relaunch: durable task metadata survives replacement launch publication"
}

test_relaunch_serializes_concurrent_durable_metadata_publication() {
  local dir control_pid link_pid rc i=0 traceparent prepare launch_release waiting ready release
  dir=$(new_case metadata-race rl28)
  add_ship_task "$dir" rl28 claude
  printf '%s\n' "$$" > "$dir/home/state/.lock"
  printf '%s on\n' "$$" > "$dir/home/state/.trace-context-effective"
  make_mv_failure_stub "$dir"
  prepare="$dir/trace-prepare"
  launch_release="$dir/trace-release"
  waiting="$dir/meta-writer-waiting"
  ready="$dir/meta-writer-ready"
  release="$dir/meta-writer-release"
  FM_REAL_MV=$(command -v mv) \
    FM_FAKE_TRACE_PREPARE="$prepare" \
    FM_FAKE_TRACE_RELEASE="$launch_release" \
    run_control "$dir" rl28 relaunch --note "continue after publication" > "$dir/control.out" &
  control_pid=$!
  while [ ! -e "$prepare" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$prepare" ] || {
    kill "$control_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "relaunch did not reach trace delivery"
  }
  env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    FM_REAL_MV="$(command -v mv)" \
    FM_FAKE_LOCK_WAITING="$waiting" \
    FM_FAKE_META_WRITER_TARGET="$dir/home/state/rl28.meta" \
    FM_FAKE_META_WRITER_READY="$ready" \
    FM_FAKE_META_WRITER_RELEASE="$release" \
    "$META_WRITER" rl28 x_request=request-28 x_followups=1 > "$dir/link.out" 2>&1 &
  link_pid=$!
  i=0
  while [ ! -e "$waiting" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$waiting" ] && [ ! -e "$ready" ] || {
    : > "$launch_release"
    : > "$release"
    wait "$link_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "a durable metadata writer was not blocked during relaunch delivery"
  }
  : > "$launch_release"
  i=0
  while [ ! -e "$ready" ] && [ "$i" -lt 500 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$ready" ] || {
    kill "$link_pid" "$control_pid" 2>/dev/null || true
    wait "$link_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "durable metadata writer did not resume after relaunch delivery committed"
  }
  : > "$release"
  wait "$link_pid"; rc=$?
  expect_code 0 "$rc" "concurrent X metadata publication should serialize"$'\n'"$(cat "$dir/link.out")"
  wait "$control_pid"; rc=$?
  expect_code 0 "$rc" "relaunch should complete before serialized metadata publication"$'\n'"$(cat "$dir/control.out")"
  [ "$(meta_field "$dir" rl28 x_request)" = request-28 ] \
    || fail "relaunch erased metadata published concurrently through the X interface"
  [ "$(meta_field "$dir" rl28 x_followups)" = 1 ] \
    || fail "relaunch erased the concurrent follow-up count"
  traceparent=$(meta_field "$dir" rl28 traceparent)
  fm_trace_context_valid "$traceparent" \
    || fail "concurrent metadata publication erased the replacement's trace carrier"
  pass "fm-control relaunch: delivery and concurrent task metadata publication serialize"
}

test_disabled_relaunch_clears_prior_trace_context() {
  local dir out rc
  dir=$(new_case trace-off rl33)
  add_ship_task "$dir" rl33 claude
  printf '%s\n' 'traceparent=00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01' \
    >> "$dir/home/state/rl33.meta"
  printf '%s\n' "$$" > "$dir/home/state/.lock"
  printf '%s off\n' "$$" > "$dir/home/state/.trace-context-effective"

  out=$(run_control "$dir" rl33 relaunch --note "crossing trace boundary"); rc=$?
  expect_code 0 "$rc" "disabled relaunch should succeed"$'\n'"$out"
  [ -z "$(meta_field "$dir" rl33 traceparent)" ] \
    || fail "disabled relaunch must remove the prior trace carrier from metadata"
  grep -q '^unset TRACEPARENT; .*claude' "$dir/fake/literal" \
    || fail "disabled relaunch must clear the pane carrier before replacement launch"
  ! grep -q '^export TRACEPARENT=' "$dir/fake/literal" \
    || fail "disabled relaunch must not export a replacement trace carrier"
  pass "fm-control relaunch: disabling tracing clears metadata and pane context"
}

test_relaunch_appends_the_progress_note_to_the_instructions() {
  local dir out rc brief notes launch_brief first_line role_line task_line
  dir=$(new_case note rl2)
  add_ship_task "$dir" rl2 claude
  cp "$ROOT/AGENTS.md" "$dir/wt/AGENTS.md"
  out=$(run_control "$dir" rl2 relaunch --note "reproduced the crash in parser.go"); rc=$?
  expect_code 0 "$rc" "relaunch should succeed"$'\n'"$out"
  brief="$dir/home/data/rl2/brief.md"
  assert_grep "Exercise relaunch behavior for rl2." "$brief" "the original instructions must survive"
  notes="$dir/home/data/rl2/$FM_CONTROL_RELAUNCH_NOTES_BASENAME"
  assert_grep "## Progress note" "$notes" "the note should be a dated section in the instructions"
  assert_no_grep "reproduced the crash in parser.go" "$brief" "relaunch rewrote the captain's brief"
  assert_grep "reproduced the crash in parser.go" "$dir/home/state/rl2.control-relaunch.note" \
    "the note should also be preserved beside the transaction record"
  launch_brief="$dir/home/data/rl2/launch-brief.md"
  first_line=$(sed -n '1p' "$launch_brief")
  [ "$first_line" = '# Current worker role contract' ] ||
    fail "a Firstmate-worktree relaunch did not establish the crewmate identity first"
  role_line=$(grep -n '^# Current worker role contract$' "$launch_brief" | cut -d: -f1)
  task_line=$(grep -n '^# Task$' "$launch_brief" | head -1 | cut -d: -f1)
  [ "$role_line" -lt "$task_line" ] || fail "the relaunched worker identity followed its task content"
  assert_grep "$dir/home/state/rl2.inbox" "$launch_brief" \
    "the Firstmate-worktree relaunch omitted the worker's exact steering inbox"
  assert_grep 'do not reject it as another home' "$launch_brief" \
    "the Firstmate-worktree relaunch did not distinguish its inbox from cross-home state"
  assert_grep 'handled/NNN.msg.read' "$launch_brief" \
    "the replacement worker did not get the read receipt rule"
  assert_grep 'reproduced the crash in parser.go' "$launch_brief" "the note text should reach the replacement"
  assert_grep 'Follow the receipt and completion instructions in the Current worker role contract' "$notes" \
    "the relaunch progress note did not refer the worker to its inbox procedure"
  pass "fm-control relaunch: progress and the Firstmate-worktree worker identity reach the replacement"
}

# Relaunch <id> as the watcher's automatic rotation number <n> would.
rotate_relaunch() {  # <case-dir> <id> <n>
  local dir=$1 id=$2 n=$3 gen
  printf 'checkpoint %s\n' "$n" > "$dir/home/data/$id/rotation-notes-$n.md"
  printf 'working [at=1]: context rotation ready\n' >> "$dir/home/state/$id.status"
  gen=$(meta_field "$dir" "$id" spawn_gen)
  FM_CONTROL_ROTATION_GENERATION="${gen:-legacy}" \
    run_control "$dir" "$id" relaunch \
    --note "Context rotation $n: read $dir/home/data/$id/rotation-notes-$n.md first ${4:-and continue from its next action. Open earlier rotation notes only for a detail it points to.}"
}

legacy_rotation_note() {
  local dir=$1 id=$2 n=$3
  cat <<EOF

## Progress note (2026-01-02T03:04:05Z)

This task was relaunched. Continue from here; the local copy and every
uncommitted change are exactly as the previous worker left them.

First, check your instruction inbox: list ${4:-$dir/home/state}/$id.inbox/*.msg.
Follow the receipt and completion instructions in the Current worker role contract
for each message in numeric order. A steer sent before the relaunch survives there.

Context rotation $n: read ${5:-$dir/home/data}/$id/rotation-notes-$n.md first and continue from its ${6:-next step.}
EOF
}

add_rotating_task() {  # <case-dir> <id>
  add_ship_task "$1" "$2" claude
  printf 'working [at=1]: implementing\n' > "$1/home/state/$2.status"
  # shellcheck disable=SC2016 # The stub expands this when it runs.
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${FM_TEST_CREW_STATE:-state: unknown · source: none · fixture}"\n' \
    > "$1/fakebin/fm-crew-state.sh"
  chmod +x "$1/fakebin/fm-crew-state.sh"
  export FM_CREW_STATE_BIN="$1/fakebin/fm-crew-state.sh"
}

test_ten_rotations_replay_only_the_latest_pointer() {
  local dir out rc n brief notes launch size='' first_size='' steer human
  dir=$(new_case tenrotations rl40)
  add_rotating_task "$dir" rl40
  brief="$dir/home/data/rl40/brief.md"
  notes="$dir/home/data/rl40/$FM_CONTROL_RELAUNCH_NOTES_BASENAME"
  launch="$dir/home/data/rl40/launch-brief.md"
  human='Context rotation 2: read rotation-notes-2.md first - a person wrote this, so it stays.'
  {
    legacy_rotation_note "$dir" rl40 91 ./state ../home/data
    legacy_rotation_note "$dir" rl40 92 state data
    printf '%s\n' "$FM_CONTROL_ROTATION_POINTER_START"
    legacy_rotation_note "$dir" rl40 93 ./state data
    printf '%s\n' "$FM_CONTROL_ROTATION_POINTER_END"
  } >> "$brief"
  for n in 1 2 3 4 5 6 7 8 9 10; do
    if [ "$n" = 10 ]; then
      out=$(rotate_relaunch "$dir" rl40 "$n" 'then continue from its current checkpoint.'); rc=$?
    else
      out=$(rotate_relaunch "$dir" rl40 "$n"); rc=$?
    fi
    expect_code 0 "$rc" "rotation $n should relaunch"$'\n'"$out"
    [ "$(grep -c '^Context rotation [0-9]*: read .*/rl40/rotation-notes-' "$launch")" = 1 ] \
      || fail "rotation $n: the launch does not carry exactly one automatic pointer"
    assert_grep "rotation-notes-$n.md first" "$launch" "rotation $n: the launch does not carry the latest pointer"
    assert_no_grep 'firstmate:rotation-pointer' "$launch" "rotation $n: the launch exposes the pointer markers"
    case "$n" in
      3)
        # Steering between rotations: an ask appended to the brief, an ordinary
        # relaunch note, and prose that merely looks like a pointer.
        printf '\nMid-task ask: also cover the empty input.\n%s\n' "$human" >> "$brief"
        # shellcheck disable=SC2016 # The invalid fence needs literal backticks.
        printf '%s\n' 'Firstmate note: keep the public name.' '```echo `date`' \
          '~~~~markdown' 'Unclosed Markdown excerpt.' > "$dir/manual-note"
        out=$(run_control "$dir" rl40 relaunch --note-file "$dir/manual-note"); rc=$?
        expect_code 0 "$rc" "an ordinary relaunch should succeed"$'\n'"$out"
        assert_grep 'rotation-notes-3.md first' "$launch" "an ordinary relaunch dropped the latest checkpoint pointer"
        ;;
      4) first_size=$(wc -c < "$launch") ;;
      9) size=$(wc -c < "$launch") ;;
    esac
  done
  # shellcheck disable=SC2016 # Match the fixture's backticks literally.
  for steer in 'Mid-task ask: also cover the empty input.' "$human" \
    'Firstmate note: keep the public name.' 'Exercise relaunch behavior for rl40.' \
    '```echo `date`' '~~~~markdown' 'Unclosed Markdown excerpt.'; do
    [ "$(grep -cxF -- "$steer" "$launch")" = 1 ] || fail "ten rotations lost or repeated steering: $steer"
  done
  assert_no_grep 'firstmate:relaunch-record:' "$launch" "launch leaked internal note framing"
  assert_no_grep 'firstmate:rotation-pointer:' "$notes" "new rotation history duplicated its record boundary"
  ! grep -qxF '```' "$launch" || fail "the invalid backtick opener produced a synthetic fence"
  grep -qxF '~~~~' "$launch" || fail "the unclosed note left later instructions inside its fence"
  [ "$size" = "$first_size" ] || fail "the launch still grows with each rotation: $first_size to $size bytes"
  [ "$(grep -c '^Context rotation [0-9]*: read .*/rl40/rotation-notes-' "$brief")" = 3 ] || fail "the brief lost legacy rotation history"
  [ "$(grep -c '^Context rotation [0-9]*: read ' "$notes")" = 10 ] || fail "the relaunch notes lost rotation history"
  for n in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$dir/home/data/rl40/rotation-notes-$n.md" ] || fail "rotation note $n was not kept on disk"
  done
  pass "fm-control relaunch: ten rotations replay one pointer and keep steering and history"
}

test_rotation_defers_at_a_pending_gate_without_touching_the_brief() {
  local dir out rc notes brief
  dir=$(new_case rotationgate rl41)
  add_rotating_task "$dir" rl41
  out=$(rotate_relaunch "$dir" rl41 1); rc=$?
  expect_code 0 "$rc" "the first rotation should relaunch"$'\n'"$out"
  notes="$dir/home/data/rl41/$FM_CONTROL_RELAUNCH_NOTES_BASENAME"
  brief="$dir/home/data/rl41/brief.md"
  make_mv_failure_stub "$dir"
  FM_REAL_MV=$(PATH=${PATH#"$dir/fakebin:"} command -v mv)
  export FM_REAL_MV
  cp "$notes" "$dir/notes-before"
  cp "$dir/home/data/rl41/launch-brief.md" "$dir/launch-before"
  out=$(FM_TEST_NOTES_TARGET="$notes" FM_TEST_CREW_STATE='state: parked · source: run-step · review gate' rotate_relaunch "$dir" rl41 2); rc=$?
  expect_code "$FM_CONTROL_ROTATION_DEFERRED_EXIT" "$rc" "a pending validation gate must defer the rotation"$'\n'"$out"
  cmp -s "$dir/notes-before" "$notes" || fail "a deferred rotation changed the notes"
  assert_grep "Captain clarification during publication." "$brief" "rotation rollback discarded concurrent intent"
  cmp -s "$dir/launch-before" "$dir/home/data/rl41/launch-brief.md" || fail "a deferred rotation changed the launch"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a deferred rotation stopped the worker"
  out=$(rotate_relaunch "$dir" rl41 2); rc=$?
  expect_code 0 "$rc" "the rotation should proceed once the gate clears"$'\n'"$out"
  assert_grep 'rotation-notes-2.md first' "$dir/home/data/rl41/launch-brief.md" "the resumed rotation lost its pointer"
  assert_no_grep 'rotation-notes-1.md first' "$dir/home/data/rl41/launch-brief.md" "the resumed rotation kept a stale pointer"
  assert_grep "Captain clarification during publication." "$dir/home/data/rl41/launch-brief.md" "the retry omitted concurrent intent"
  unset FM_REAL_MV
  pass "fm-control relaunch: a deferred rotation restores notes and preserves concurrent intent"
}

test_rotation_recovers_after_a_failed_launch_and_a_torn_pointer() {
  local dir out rc brief notes launch
  dir=$(new_case rotationcrash rl42)
  add_rotating_task "$dir" rl42
  brief="$dir/home/data/rl42/brief.md"
  notes="$dir/home/data/rl42/$FM_CONTROL_RELAUNCH_NOTES_BASENAME"
  launch="$dir/home/data/rl42/launch-brief.md"
  make_mv_failure_stub "$dir"
  FM_REAL_MV=$(PATH=${PATH#"$dir/fakebin:"} command -v mv)
  export FM_REAL_MV
  cp "$brief" "$dir/brief-before"
  out=$(FM_TEST_REFUSE_NOTES_PUBLISH="$notes" rotate_relaunch "$dir" rl42 1); rc=$?
  expect_code 1 "$rc" "a failed brief publication must refuse the rotation"$'\n'"$out"
  cmp -s "$dir/brief-before" "$brief" || fail "an unpublished pointer changed the brief"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "failed brief publication stopped the agent"
  out=$(FM_TEST_NOTES_TARGET="$notes" rotate_relaunch "$dir" rl42 1); rc=$?
  expect_code 0 "$rc" "the first rotation should relaunch"$'\n'"$out"
  out=$(FM_FAKE_META_PUBLISH_MV_FAIL="$dir/home/state/rl42.meta" rotate_relaunch "$dir" rl42 2); rc=$?
  expect_code 1 "$rc" "the replacement launch should fail"$'\n'"$out"
  assert_grep 'rotation-notes-2.md first' "$notes" "a failed launch lost its pointer"
  assert_grep 'Captain clarification during publication.' "$brief" "rotation publication discarded concurrent intent"
  {
    legacy_rotation_note "$dir" rl42 92 state data 'next action. Open earlier rotation notes only for a detail it points to.'
    printf '%s\n' "$FM_CONTROL_ROTATION_POINTER_START"
    legacy_rotation_note "$dir" rl42 91
    printf '%s\n\nText after a torn marker stays.\n' "$FM_CONTROL_ROTATION_POINTER_START"
  } >> "$brief"
  out=$(run_control "$dir" rl42 relaunch --note 'Context rotation 94: read data/rl42/rotation-notes-94.md first and continue from its next step.'); rc=$?
  expect_code 0 "$rc" "recovery should relaunch"$'\n'"$out"
  assert_grep 'rotation-notes-2.md first' "$launch" "recovery lost the latest checkpoint pointer"
  assert_no_grep 'rotation-notes-1.md first' "$launch" "recovery replayed a stale pointer"
  assert_no_grep 'rotation-notes-91.md first' "$launch" "recovery replayed the incomplete pointer"
  assert_grep 'rotation-notes-92.md first' "$launch" "recovery dropped a manual note using the new pointer wording"
  assert_grep 'Text after a torn marker stays.' "$launch" "a torn pointer hid later text"
  assert_grep 'rotation-notes-94.md first' "$launch" "recovery dropped a manual note using the old pointer wording"
  out=$(rotate_relaunch "$dir" rl42 3); rc=$?
  expect_code 0 "$rc" "rotation should continue after recovery"$'\n'"$out"
  assert_no_grep 'rotation-notes-2.md first' "$launch" "rotation after recovery replayed an old pointer"
  assert_grep 'rotation-notes-3.md first' "$launch" "rotation after recovery lost the latest pointer"
  assert_grep 'Captain clarification during publication.' "$launch" "recovery omitted concurrent intent"
  assert_grep 'Text after a torn marker stays.' "$launch" "rotation after recovery hid the torn text"
  assert_grep 'rotation-notes-94.md first' "$launch" "rotation after recovery lost the manual note"
  unset FM_REAL_MV
  pass "fm-control relaunch: a failed launch and a torn pointer lose no instructions"
}

test_relaunch_clears_pending_instruction_receipts() {
  local escalated_record=$1 dir state pending out rc window
  dir=$(new_case "inbox-receipts-$escalated_record" rl2)
  add_ship_task "$dir" rl2 claude
  state="$dir/home/state"
  pending=$(FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    completed=$(fm_task_inbox_write "$STATE" rl2 "completed instruction") || exit 1
    handled=${completed%/*}/handled
    : > "$handled/${completed##*/}.read" || exit 1
    mv "$completed" "$handled/" || exit 1
    pending=$(fm_task_inbox_write "$STATE" rl2 "pending instruction") || exit 1
    : > "$handled/${pending##*/}.read" || exit 1
    unread=$(fm_task_inbox_write "$STATE" rl2 "unread instruction") || exit 1
    mkdir "${unread%/*}/.ring-state" || exit 1
    fm_task_inbox_record_busy "$STATE" rl2 "$unread" >/dev/null || exit 1
    case "$2" in
      pending) fm_task_inbox_record_escalated "$STATE" rl2 "$pending" || exit 1 ;;
      unread) fm_task_inbox_record_escalated "$STATE" rl2 "$unread" || exit 1 ;;
    esac
    printf "%s\n" "$pending"
  ' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$escalated_record") || fail "could not prepare the steering inbox"

  out=$(run_control "$dir" rl2 relaunch --note "continue after replacement"); rc=$?
  expect_code 0 "$rc" "relaunch with a pending instruction should succeed"$'\n'"$out"
  [ -f "$pending" ] || fail "relaunch removed the pending instruction"
  [ ! -e "${pending%/*}/handled/${pending##*/}.read" ] || fail "relaunch kept the old pending receipt"
  [ -d "${pending%/*}/.ring-state" ] || fail "relaunch removed the unremovable ladder marker"
  [ "$(cut -f1 "${pending%/*}/.busy-state")" = 003.msg ] || fail "relaunch discarded unread busy state"
  case "$escalated_record" in
    pending)
      [ ! -e "${pending%/*}/.escalated" ] || fail "relaunch kept the unavailable-endpoint escalation for the expired receipt"
      ;;
    unread)
      [ "$(cat "${pending%/*}/.escalated")" = 003.msg ] || fail "relaunch discarded unread escalation state"
      ;;
  esac
  [ -f "$state/rl2.inbox/handled/001.msg" ] && [ -f "$state/rl2.inbox/handled/001.msg.read" ] \
    || fail "relaunch changed the completed instruction or its receipt"

  window=$(meta_field "$dir" rl2 window)
  rmdir "${pending%/*}/.ring-state" || fail "could not remove the fixture marker"
  # When the replacement is idle, it gets rung for the still-pending instruction.
  : > "$dir/fake/literal"
  "$ROOT/bin/fm-busy-event.sh" apply "$state" rl2 idle --current-gen \
    --source claude-hook --event stop >/dev/null \
    || fail "could not mark replacement idle"
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_STATE_OVERRIDE="$state" FM_FAKE_DIR="$dir/fake" \
    FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_RING_MAX=2 \
    bash -c '. "$1" && inbox_steer_check "$2" rl2' _ "$ROOT/bin/fm-watch.sh" "$window" \
    > "$dir/inbox-idle-check.out" 2>&1 || fail "replacement idle inbox check failed: $(cat "$dir/inbox-idle-check.out")"
  assert_grep 'Firstmate instruction waiting' "$dir/fake/literal" \
    "the idle replacement must be rung for the still-pending instruction"
  [ "$(cut -f1 "${pending%/*}/.ring-state")" = "${pending##*/}" ] \
    || fail "the replacement ring targeted a different instruction"

  # When the replacement is busy without reading, it still alerts stuck-busy.
  "$ROOT/bin/fm-busy-event.sh" apply "$state" rl2 busy --current-gen \
    --source claude-hook --event user-prompt-submit >/dev/null \
    || fail "could not mark replacement busy"
  PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_STATE_OVERRIDE="$state" FM_FAKE_DIR="$dir/fake" \
    FM_TASK_INBOX_GRACE_SECS=0 FM_TASK_INBOX_BUSY_MAX=1 \
    bash -c '. "$1" && inbox_steer_check "$2" rl2' _ "$ROOT/bin/fm-watch.sh" "$window" \
    > "$dir/inbox-check.out" 2>&1 || fail "replacement inbox check failed: $(cat "$dir/inbox-check.out")"
  assert_grep 'unread firstmate instruction: stuck-busy' "$state/.wake-queue" \
    "the busy replacement must alert for the instruction it has not read"
  pass "fm-control relaunch: pending receipts expire with escalation on the $escalated_record record"
}

test_relaunch_requires_a_note_for_a_ship_task() {
  local dir out rc before
  dir=$(new_case nonote rl3)
  add_ship_task "$dir" rl3 claude
  before=$(cat "$dir/home/data/rl3/brief.md")
  out=$(run_control "$dir" rl3 relaunch); rc=$?
  expect_code 1 "$rc" "a ship relaunch without a note should refuse"
  assert_contains "$out" "requires --note" "the refusal should name the missing note"
  [ "$(cat "$dir/home/data/rl3/brief.md")" = "$before" ] \
    || fail "a refused relaunch must not touch the instructions"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused relaunch must send nothing"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: a ship task refuses without the progress note its replacement needs"
}

# --- 2. harness switch -------------------------------------------------------

append_legacy_waits() {
  cat <<'EOF'

# Rules
   Follow the Definition of done for no-mistakes drive calls and their recovery.
   For other jobs that finish on their own and may outlast one tool call:
   - In Claude Code, use the Bash tool's `run_in_background`, declare the wait, and end your turn for the exit wake. While it runs, never poll or re-issue the wait.
   - In other harnesses, wait with one blocking tool call at the longest timeout your shell tool allows unless told to background it. If the wait times out, repeat the identical wait at once, with no intervening text, status append, or check.
   For a long-lived service, background its launcher and wait only for readiness. In Claude Code, background a separate readiness check and end your turn for the check's exit wake. After use, stop the service and verify its resources are released.
   - The `no-mistakes` daemon: stopping, restarting, or updating it kills other lanes' runs, so only firstmate manages it.
     Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status`.
     If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append `blocked [at=<epoch>]: {the daemon error}` and stop, even when the run record still says running or fixing.
     Otherwise, if the run is still running or fixing, reattach and keep going as directed by the Definition of done. A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.

# Waiting
Every turn you take resends your whole context, so a wait must cost no turns.
After you append `needs-decision:` or `blocked:`, end your turn at once and check nothing: the answer arrives as a terminal message that starts your next turn.
For external conditions, use rule 4 to run a command that returns when the state changes, such as `gh pr checks <pr> --watch` or `until <condition>; do sleep 30; done`.
Never spend turns on `sleep` followed by a status check, and never background a command in order to poll it.
For foreground waits, Pi needs a `timeout` of at most 2700 seconds and Claude Code allows a `timeout` of up to 600000 ms. If Codex yields a session, block on empty `write_stdin` polls of up to 300000 ms. Elsewhere assume at most 10 minutes.
Wait for the sandbox database to start before running the repro.

# Firstmate instruction inbox
Firstmate steers you through durable message files in '/home/old/state/task.inbox'.
When a terminal message says one is waiting, or at a natural checkpoint when you are unsure, handle its `*.msg` files in numeric order by the receipt steps in the Current worker role contract; an empty or absent inbox needs no action.
Do not poll or list the inbox while waiting; a waiting instruction rings.

# Definition of done
EOF
}

test_harness_switch_moves_the_record_and_clears_prior_wiring() {
  local dir out rc brief launch
  dir=$(new_case switch rl4)
  add_ship_task "$dir" rl4 claude
  brief="$dir/home/data/rl4/brief.md"
  launch="$dir/home/data/rl4/launch-brief.md"
  awk -v start="$FM_CONTROL_ROTATION_POINTER_START" -v end="$FM_CONTROL_ROTATION_POINTER_END" '
    /^## Firstmate spec$/ { print "~~~\n" start "\nLiteral marker reproduction\n" end "\n~~~\n" }
    { print }
  ' "$brief" > "$dir/intent-example.md"
  cat "$dir/intent-example.md" > "$brief"
  append_legacy_waits >> "$brief"
  cat >> "$brief" <<'EOF'
Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry.
In Claude Code, start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool's `run_in_background`, including reattachment calls. End your turn and read its return on the exit wake.
Do not poll the background task, re-issue a blocking wait, or start another drive while it runs.
For harnesses other than Claude Code:
Use one foreground drive call at a time. When starting `no-mistakes axi run`, set `--wait` (default 8m) below your command limit.
Do not substitute a timer for the drive.

When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - run `no-mistakes daemon status` and `no-mistakes axi status` once each. If rule 7 confirms daemon failure, report it and stop. Otherwise reattach at once by re-running `no-mistakes axi run` without flags, and never resend the same `respond`.
EOF
  : > "$dir/home/config/wait-no-turns"
  # Retire private wiring while preserving independent project settings.
  mkdir -p "$dir/wt/.claude"
  printf '{"project":"keep"}\n' > "$dir/wt/.claude/settings.local.json"
  printf '{"hooks":{}}\n' > "$dir/home/state/rl4.claude-settings.json"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" rl4 relaunch --harness codex --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "a harness switch should succeed"$'\n'"$out"
  assert_contains "$out" "harness=codex from=claude" "the outcome should name both harnesses"
  [ "$(meta_field "$dir" rl4 harness)" = codex ] || fail "the record should follow the switch"
  [ ! -e "$dir/home/state/rl4.claude-settings.json" ] \
    || fail "the previous harness's per-task wiring must be cleared on a switch"
  assert_grep '"project":"keep"' "$dir/wt/.claude/settings.local.json" "harness switching changed project settings"
  assert_grep "codex" "$dir/fake/literal" "the replacement launch should be the new harness"
  [ "$(grep -cx '# Waiting' "$launch")" = 1 ] || fail "the launch retained the legacy Waiting section"
  [ "$(grep -cF 'in numeric order' "$launch")" = 2 ] || fail "the launch retained duplicate legacy inbox instructions"
  [ "$(grep -cF 'Use one foreground drive call at a time.' "$launch")" = 1 ] || fail "the launch retained the legacy drive procedure"
  assert_no_grep 'run_in_background' "$launch" "the Codex launch retained legacy Claude waits"
  assert_grep 'never resend the same' "$launch" "the launch lost legacy drive recovery"
  assert_grep 'the run failed with a daemon error' "$launch" "the launch lost the legacy rule 7 recovery condition"
  assert_grep "$FM_CONTROL_ROTATION_POINTER_START" "$launch" "the launch dropped a literal opening marker in captain intent"
  assert_grep "$FM_CONTROL_ROTATION_POINTER_END" "$launch" "the launch dropped a literal closing marker in captain intent"
  assert_grep 'Wait for the sandbox database' "$launch" "the launch dropped task-specific wait instructions"
  assert_grep 'run_in_background' "$brief" "rendering rewrote the source brief's historical instructions"
  [ "$(journal_field "$dir" rl4 from_harness)" = claude ] || fail "the journal should record the origin harness"
  [ "$(journal_field "$dir" rl4 to_harness)" = codex ] || fail "the journal should record the target harness"
  pass "fm-control relaunch: switching harness is one ordinary relaunch, and the old wiring goes with the old agent"
}

test_legacy_scout_launch_drops_pipeline_recovery() {
  local dir brief launch out rc
  dir=$(new_case legacy-scout rl-scout)
  add_ship_task "$dir" rl-scout claude
  sed 's/^kind=ship$/kind=scout/; /^mode=/d' "$dir/home/state/rl-scout.meta" > "$dir/scout.meta"
  mv "$dir/scout.meta" "$dir/home/state/rl-scout.meta"
  brief="$dir/home/data/rl-scout/brief.md"
  launch="$dir/home/data/rl-scout/launch-brief.md"
  append_legacy_waits >> "$brief"
  out=$(run_control "$dir" rl-scout relaunch --note "continue scouting"); rc=$?
  expect_code 0 "$rc" "legacy scout should relaunch"$'\n'"$out"
  assert_no_grep 'no-mistakes axi status' "$launch" "scout launch retained pipeline recovery"
  assert_no_grep 'write_stdin' "$launch" "Claude scout launch retained Codex waits"
  assert_grep 'only firstmate manages it' "$launch" "scout launch lost daemon non-interference"
  assert_grep 'Wait for the sandbox database' "$launch" "scout launch lost task-specific instructions"
  pass "fm-control relaunch: a legacy scout gets its runtime wait without pipeline recovery"
}


append_older_waits() {
  cat <<'EOF'

# Rules
   Use `paused: {why}` - distinct from `blocked:` - when deliberately waiting for work or an external condition expected to clear on its own, including your own validation round.
   Before ending your turn with your own background shell or monitor still running, or before waiting on your own pipeline run or a long foreground command, append `paused [at=<epoch>]: {job and completion condition}` to the status file.
   Name what you are waiting for and what will let you resume; do not repeat the declaration on every poll.
   Wait on a long-running command, validation run, or queued resource lock with one blocking tool call at the longest timeout your shell tool allows (unless this brief says to background that job); make any paused declaration once before the first blocking wait; if that call times out, your very next tool call must be the identical wait (same command and arguments), with no text, status append, or other check in between, even if you forgot the initial paused declaration - never catch up on pause bookkeeping after a timeout; post no progress or "still waiting" text between waits; report once when the result arrives.
   In Claude Code, this brief says to background such a job: start any command expected to outlast one tool call - a resource-locked run, a validation or test suite, a GPU or other lock wait, including no-mistakes pipeline waits - with the Bash tool's `run_in_background`, append the `paused` line once, and end your turn; Claude Code wakes you when the command exits, so then read its output and continue, and never poll it or re-issue a blocking wait meanwhile.
   That exit wake fits only a job that finishes on its own (a suite, a build, a pipeline drive call); for a long-lived service you must use (a server, runtime, emulator, or anything else that keeps running until stopped), background its launcher, background-wait only until the service is ready (a readiness check such as its port answering), then use it, stop it, and verify its resources are released - never wait for such a service to exit.
   Do not declare active implementation or reasoning as a wait.
   Firstmate may still raise one first-sight alert; the declared wait then uses the existing long recheck cadence instead of repeated possible-wedge alarms.
   When you know when the wait clears, include `until <YYYY-MM-DDTHH:MMZ>` (UTC) for a recheck at that time.
   Follow the resolution rule below when the wait clears, then resume the task.
   Use `blocked:` when you are stuck and need help.
7. Never administer infrastructure that every lane shares. Two things are shared:
   - The `no-mistakes` daemon - one instance serving every lane/home, so stopping, restarting, or
     updating it kills other lanes' in-flight pipeline runs; only firstmate manages the daemon.
     Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and
     `no-mistakes axi status`. If the daemon socket refuses connections or is missing, append
     `blocked [at=<epoch>]: {the daemon error}` and stop even when the local run record still says running or
     fixing, because that record can be stale after the daemon exits. A run record failed with a
     daemon error is also a real block.
     Only after ruling out socket refusal, if the run is still running or fixing, reattach and keep
     going. A drive-call error, timeout, slow read, or generic unreachability is NOT a daemon error:
     the daemon accepts `respond` immediately and runs the round in the background, so a killed or
     timed-out call was only waiting for a read while the run kept working.
   - The task-copy root your own worktree came from, and the repository every lane's worktree
     shares. Never create, remove, prune, move, or reassign a worktree, and
     never write into a sibling worktree's directory. Rule 2 does not cover this: removing a worktree
     is administration rather than an edit outside your directory, and it lands on lanes that are
     running right now. The act is the rule and commands are only examples of it -
     `git worktree add|remove|move|prune` and the equivalent runtime-backend operations. A
     worktree that looks unused is not evidence that it is free, and removing your own worktree is
     firstmate's job at cleanup, not yours.
   If you genuinely need a second checkout or the daemon touched, append
   `blocked [at=<epoch>]: {what you need}` and stop; firstmate arranges it.

# Waiting
Every turn you take resends your whole context, so a wait must cost no turns.
After you append `needs-decision:` or `blocked:`, end your turn at once: do not check the inbox, the status file, or anything else, because the answer arrives as a terminal message that starts your next turn.
The Definition of done owns the CI-only handoff below; once confirmed, end the turn instead of reissuing a wait.
In harnesses other than Claude Code, wait on other external work - a pipeline gate, PR checks before handoff, a heavy-test slot - with ONE blocking shell command that returns when the state changes: `no-mistakes axi run` or `respond` with `--wait`, `gh pr checks <pr> --watch`, or `until <condition>; do sleep 30; done` for anything else.
Never spend turns on `sleep` followed by a status check, and never background a command in order to poll it.
In Claude Code, run any such command expected to outlast one tool call - the `until` loop included - with `run_in_background` and end your turn, as the status-reporting rule says, because Claude Code wakes you when it exits; never chain `sleep` ahead of a check to stay in the foreground.
Bound that command by what your harness lets one command run: in Pi pass the bash tool a `timeout` of at most 2700 seconds, because Pi sets none by default; in Claude Code pass the Bash tool its maximum `timeout` of 600000 ms, because its default is 2 minutes; in Codex keep waiting on a still-running command with empty `write_stdin` polls of up to 300000 ms; elsewhere pass your shell tool its largest timeout and assume at most 10 minutes.
Give any `--wait` a duration a little under that bound.
In harnesses other than Claude Code, when the bound passes with nothing changed, run the same blocking command again, with no status check in between other than the one that decides the CI-only handoff.
The one exception is `respond`: it sent its answer before it began waiting, so reattach with `no-mistakes axi run --wait` instead, and never send the same `respond` again, because it would answer whichever gate parks next without you reading it.
For foreground waits, a wait your shell can watch this way needs no `paused:` line, except your own pipeline run, a long foreground command, or your own validation round, which you declare once just before its blocking hold: append `paused:` once just before its first blocking command, then stay in the command, and never append it again as you reissue that command.
Preserve this extra wait constraint for the fixture.

# Firstmate instruction inbox
Firstmate steers you through durable message files in 'state/legacy.inbox'.
When a terminal message says an instruction is waiting there - and at any natural checkpoint when you are unsure - list 'state/legacy.inbox'/*.msg and follow the receipt and completion instructions in the Current worker role contract for each message in numeric order.
An empty or absent inbox needs no action.
Do not poll or list the inbox while waiting; a waiting instruction rings.

# Definition of done
EOF
  [ "$1" = scout ] && return 0
  cat <<'EOF'
In Claude Code, start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool's `run_in_background`, including reattachment calls.
Declare that wait using the brief's status-reporting rule once, then end your turn; Claude Code wakes you when the command exits.
Do not poll the background task or re-issue a blocking wait while it runs.
On wake, read the returned output and handle its gate or outcome using the rules below.
Only a drive call's return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.
If the call returned without a gate or outcome because its wait elapsed, or it was killed or timed out, run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach with `no-mistakes axi run` without flags using `run_in_background` again, never resend the same `respond`, and end your turn until its exit wake; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.

For harnesses other than Claude Code:
EOF
  if [ "$1" = foreground ]; then
    cat <<'EOF'
Drive the run with ONE foreground `no-mistakes axi run` and let it block.
It bounds its own hold for you: `--wait` (default 8m) exists precisely so a harness with a ten-minute command cap gets a structured return instead of being killed mid-hold.
Declare that wait using the brief's status-reporting rule before the foreground drive call.
Never background a wait, and never arm a timer to stand in for one: a backgrounded call returns in milliseconds, so it does not wait at all, and every timer left behind fires later as a paid wake for nothing.
Only a drive call's return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.
Whenever a drive call returns without a gate or an outcome - its own wait elapsed, or it was killed or timed out - that is not a failure: run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach at once by re-running `no-mistakes axi run` without flags, and issue the same foreground call again, one at a time, until a gate or outcome comes back; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.
EOF
  else
    cat <<'EOF'
One drive call blocks until the next gate or outcome, which routinely outlives what your harness lets a single command run: Claude Code kills a command at ten minutes maximum, while one fix round is capped around thirty minutes and up to three rounds chain.
So background the drive call instead of sitting in one blocking hold your harness will kill, and read its return when it finishes.
Declare that wait using the brief's status-reporting rule before waiting on the backgrounded drive call.
Where a harness's own command limit is not established, assume it bounds commands and use that same backgrounded shape.
Only a drive call's return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.
Whenever a drive call returns without a gate or an outcome - its own wait elapsed, or it was killed or timed out - run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach at once by re-running `no-mistakes axi run` without flags, backgrounded the same way; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.
EOF
  fi
  cat <<'EOF'

CI-only handoff (always enabled, independent of proactive mode or wait configuration): it qualifies when that status shows only CI still running and every preceding step completed (a skipped rebase is allowed).
EOF
}

test_older_briefs_get_only_current_wait_instructions() {
  local dir id variant launch out rc
  for variant in scout foreground background; do
    id="older-$variant"
    dir=$(new_case "$variant" "$id")
    add_ship_task "$dir" "$id" claude
    if [ "$variant" = scout ]; then
      sed 's/^kind=ship$/kind=scout/; /^mode=/d' "$dir/home/state/$id.meta" > "$dir/scout.meta"
      mv "$dir/scout.meta" "$dir/home/state/$id.meta"
    fi
    append_older_waits "$variant" >> "$dir/home/data/$id/brief.md"
    : > "$dir/home/config/wait-no-turns"
    printf 'codex' > "$dir/fake/becomes"
    out=$(run_control "$dir" "$id" relaunch --harness codex --note "continue the task"); rc=$?
    expect_code 0 "$rc" "$variant older brief should relaunch"$'\n'"$out"
    launch="$dir/home/data/$id/launch-brief.md"
    assert_no_grep 'run_in_background' "$launch" "$variant launch retained Claude waits"
    assert_no_grep '600000 ms' "$launch" "$variant launch retained Claude timeout guidance"
    assert_no_grep '# Firstmate instruction inbox' "$launch" "$variant launch retained the old inbox section"
    assert_grep 'Preserve this extra wait constraint' "$launch" "$variant launch dropped task-specific instructions"
    assert_grep 'only firstmate manages it' "$launch" "$variant launch dropped daemon protection"
    if [ "$variant" = scout ]; then
      assert_no_grep 'no-mistakes axi status' "$launch" "scout launch retained pipeline recovery"
      assert_no_grep 'CI-only handoff' "$launch" "scout launch retained a pipeline handoff"
    else
      assert_grep "read \`$dir/home/data/$id/pipeline-recovery.md\`" "$launch" "validation launch lost its drive recovery pointer"
      assert_grep 'never resend the same' "$dir/home/data/$id/pipeline-recovery.md" "validation relaunch lost drive recovery"
      assert_grep 'CI-only handoff (always enabled' "$dir/home/data/$id/pipeline-recovery.md" "validation relaunch lost the CI-only handoff"
    fi
  done
  pass "pre-shortening briefs replay only the selected runtime's wait procedures"
}

test_harness_switch_does_not_carry_the_old_profile_axes() {
  local dir out rc
  dir=$(new_case profile rl5)
  add_ship_task "$dir" rl5 claude
  sed 's/^model=default$/model=opus/; s/^effort=default$/effort=xhigh/' \
    "$dir/home/state/rl5.meta" > "$dir/home/state/rl5.meta.tmp"
  mv "$dir/home/state/rl5.meta.tmp" "$dir/home/state/rl5.meta"
  printf 'codex' > "$dir/fake/becomes"
  out=$(run_control "$dir" rl5 relaunch --harness codex --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "a harness switch should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl5 model)" = default ] \
    || fail "a model chosen for the old harness must not carry to a different one"
  [ "$(meta_field "$dir" rl5 effort)" = default ] \
    || fail "an effort chosen for the old harness must not carry to a different one"
  pass "fm-control relaunch: a harness switch resets model and effort unless they are named too"
}

test_harness_switch_resolves_a_prefixed_recorded_harness() {
  local dir out rc settings
  dir=$(new_case prefixcontrol rl32)
  add_ship_task "$dir" rl32 claude-latest
  printf 'claude-latest' > "$dir/fake/command"
  settings="$dir/home/state/rl32.claude-settings.json"
  printf '{}\n' > "$settings"

  out=$(run_control "$dir" rl32 relaunch --harness codex --note "switching runtime"); rc=$?
  expect_code 0 "$rc" "relaunch should resolve a prefixed recorded harness"$'\n'"$out"
  [ "$(sed -n '1p' "$dir/fake/literal")" = /exit ] \
    || fail "relaunch should stop a claude-prefixed task with claude's exit command"
  [ "$(meta_field "$dir" rl32 harness)" = codex ] \
    || fail "relaunch should publish the explicitly selected replacement harness"
  [ "$(journal_field "$dir" rl32 from_harness)" = claude-latest ] \
    || fail "relaunch should retain the recorded harness basename in its provenance"
  assert_contains "$out" "harness=codex from=claude-latest" \
    "relaunch should report the recorded-to-selected harness transition"
  [ ! -e "$settings" ] \
    || fail "relaunch should retire wiring owned by the prefixed prior harness"
  pass "fm-control relaunch: a prefixed recorded harness can switch adapters transactionally"
}

test_prefixed_recorded_harness_requires_explicit_replacement() {
  local dir out rc meta brief
  dir=$(new_case prefixrefuse rl34)
  add_ship_task "$dir" rl34 codex-cli
  printf 'codex-cli' > "$dir/fake/command"
  meta="$dir/home/state/rl34.meta"
  brief="$dir/home/data/rl34/brief.md"
  cp "$meta" "$dir/meta.before"
  cp "$brief" "$dir/brief.before"

  out=$(run_control "$dir" rl34 relaunch --note "continue safely"); rc=$?
  expect_code 1 "$rc" "implicit relaunch from a prefixed command should refuse"
  assert_contains "$out" "original launch command cannot be reconstructed from its recorded basename" \
    "the refusal should name the missing launch identity"
  assert_contains "$out" "would substitute the canonical adapter 'codex'" \
    "the refusal should name the unsafe substitution"
  assert_contains "$out" "Pass an explicit --harness" \
    "the refusal should name the deliberate replacement path"
  cmp -s "$meta" "$dir/meta.before" \
    || fail "a refused prefixed relaunch must leave metadata byte-identical"
  cmp -s "$brief" "$dir/brief.before" \
    || fail "a refused prefixed relaunch must leave instructions byte-identical"
  [ "$(cat "$dir/fake/command")" = codex-cli ] \
    || fail "a refused prefixed relaunch must leave the original agent alive"
  [ -z "$(cat "$dir/fake/literal")" ] && [ -z "$(cat "$dir/fake/keys")" ] \
    || fail "a refused prefixed relaunch must deliver no lifecycle input"
  [ ! -e "$dir/home/state/rl34.control-relaunch" ] \
    || fail "a refused prefixed relaunch must not create a durable journal"
  pass "fm-control relaunch: a prefixed command requires an explicit replacement harness"
}

test_same_harness_relaunch_keeps_the_profile_axes() {
  local dir out rc
  dir=$(new_case keepprofile rl6)
  add_ship_task "$dir" rl6 claude
  sed 's/^model=default$/model=opus/; s/^effort=default$/effort=high/' \
    "$dir/home/state/rl6.meta" > "$dir/home/state/rl6.meta.tmp"
  mv "$dir/home/state/rl6.meta.tmp" "$dir/home/state/rl6.meta"
  out=$(run_control "$dir" rl6 relaunch --note "same runtime"); rc=$?
  expect_code 0 "$rc" "a same-harness relaunch should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl6 model)" = opus ] || fail "the model should carry across a same-harness relaunch"
  [ "$(meta_field "$dir" rl6 effort)" = high ] || fail "the effort should carry across a same-harness relaunch"
  pass "fm-control relaunch: a same-harness relaunch keeps the profile axes it was running with"
}

test_native_ultra_relaunch_preserves_profile_and_rejects_before_stop() {
  local dir out rc id=rl-ultra
  dir=$(new_case native-ultra "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  sed 's|^model=default$|model=codex-native/gpt-6-astra|; s/^effort=default$/effort=ultra/' \
    "$dir/home/state/$id.meta" > "$dir/home/state/$id.meta.tmp"
  mv "$dir/home/state/$id.meta.tmp" "$dir/home/state/$id.meta"
  out=$(run_control "$dir" "$id" relaunch --model openai-codex/gpt-6-astra --note "invalid native effort transfer"); rc=$?
  expect_code 1 "$rc" "Ultra transferred to ordinary Pi"
  assert_contains "$out" "ultra effort requires pi" "model-aware relaunch refusal missing"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "invalid Ultra relaunch stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "invalid Ultra relaunch sent lifecycle input"
  out=$(run_control "$dir" "$id" relaunch --note "preserve explicit native effort"); rc=$?
  expect_code 0 "$rc" "native Ultra relaunch failed: $out"
  [ "$(meta_field "$dir" "$id" effort)" = ultra ] || fail "relaunch lost Ultra metadata"
  [ "$(meta_field "$dir" "$id" model)" = codex-native/gpt-6-astra ] || fail "relaunch lost native model"
  assert_contains "$(cat "$dir/fake/literal")" "--codex-effort 'ultra'" "relaunch lost native flag"
  assert_not_contains "$(cat "$dir/fake/literal")" "--thinking 'ultra'" "relaunch used an invalid Pi level"
  pass "native Ultra relaunch preserves its profile and rejects an unsupported model before stopping"
}

# A fake claude that answers `claude auth status` the way the real runner
# does: signed in only when the selected config root holds a stored login.
make_claude_auth_stub() {  # <case-dir>
  cat > "$1/fakebin/claude" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = auth ] && [ "${2:-}" = status ] || exit 0
[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ]
SH
  chmod +x "$1/fakebin/claude"
}

test_signed_out_worker_account_pin_refuses_before_stop() {
  local dir out rc id=rl-acct-out
  dir=$(new_case acct-out "$id")
  add_ship_task "$dir" "$id" claude
  make_claude_auth_stub "$dir"
  mkdir -p "$dir/home/config" "$dir/work"
  printf '%s\n' "$dir/work" > "$dir/home/config/claude-account"
  cp "$dir/home/state/$id.meta" "$dir/meta-before"
  out=$(run_control "$dir" "$id" relaunch --note "account signed out"); rc=$?
  expect_code 1 "$rc" "a relaunch under a signed-out account pin must refuse"
  assert_contains "$out" "config/claude-account pins Claude workers to $dir/work, which is not signed in" \
    "the refusal should name the pin and the signed-out root"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a signed-out pin must refuse before the running agent stops"
  [ ! -s "$dir/fake/literal" ] || fail "a signed-out pin must refuse before any lifecycle input is sent"
  cmp -s "$dir/meta-before" "$dir/home/state/$id.meta" || fail "a refused relaunch must leave the task record untouched"
  pass "fm-control relaunch: a signed-out worker account pin refuses before the old agent stops"
}

test_worker_account_pin_follows_the_relaunch() {
  local dir out rc id=rl-acct
  dir=$(new_case acct "$id")
  add_ship_task "$dir" "$id" claude
  make_claude_auth_stub "$dir"
  mkdir -p "$dir/home/config" "$dir/work"
  : > "$dir/work/.credentials.json"
  printf '%s\n' "$dir/work" > "$dir/home/config/claude-account"
  out=$(run_control "$dir" "$id" relaunch --note "pinned account"); rc=$?
  expect_code 0 "$rc" "a relaunch under a signed-in account pin should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" "$id" account)" = "$dir/work" ] || fail "the relaunched record should carry the pinned account"
  assert_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR='$dir/work'" \
    "the replacement should launch under the pinned root"
  rm "$dir/home/config/claude-account"
  : > "$dir/fake/literal"
  out=$(run_control "$dir" "$id" relaunch --note "pin removed"); rc=$?
  expect_code 0 "$rc" "a relaunch after the pin is removed should succeed"$'\n'"$out"
  assert_no_grep "account=" "$dir/home/state/$id.meta" "a relaunch without a pin must drop the previous account from the record"
  assert_not_contains "$(cat "$dir/fake/literal")" "CLAUDE_CONFIG_DIR=" \
    "an unpinned replacement must launch exactly as before"
  pass "fm-control relaunch: the replacement follows the home's current worker account pin"
}

test_pi_exclude_tools_follow_the_relaunch() {
  local dir out rc id=rl-pi-excl
  dir=$(new_case pi-exclude "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  mkdir -p "$dir/home/config"
  printf '%s\n' '# hide writes' 'mcp__srv__writeTool' 'mcp__srv__adminTool' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --note "keep exclusions"); rc=$?
  expect_code 0 "$rc" "a Pi relaunch with exclusions should succeed"$'\n'"$out"
  assert_contains "$(cat "$dir/fake/literal")" "--exclude-tools 'mcp__srv__writeTool,mcp__srv__adminTool'" \
    "the relaunched Pi worker must keep the home's tool exclusions"
  rm "$dir/home/config/crew-exclude-tools"
  : > "$dir/fake/literal"
  printf pi > "$dir/fake/command"
  out=$(run_control "$dir" "$id" relaunch --note "exclusions removed"); rc=$?
  expect_code 0 "$rc" "a Pi relaunch after the file is removed should succeed"$'\n'"$out"
  assert_not_contains "$(cat "$dir/fake/literal")" "--exclude-tools" \
    "a relaunch without the file must launch with no exclusions"
  pass "fm-control relaunch: a Pi replacement keeps the home's tool exclusions"
}

test_exclude_tools_refusals_happen_before_the_agent_stops() {
  local dir out rc id=rl-excl-refuse
  dir=$(new_case excl-refuse "$id")
  add_ship_task "$dir" "$id" pi
  printf pi > "$dir/fake/command"
  printf pi > "$dir/fake/becomes"
  printf '#!/usr/bin/env bash\nprintf "Options: --tui-mode\\n"\n' > "$dir/fakebin/pi"
  chmod +x "$dir/fakebin/pi"
  mkdir -p "$dir/home/config"
  printf '%s\n' 'two words' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --note "bad list"); rc=$?
  expect_code 1 "$rc" "a malformed exclusion list must refuse the relaunch"
  assert_contains "$out" "config/crew-exclude-tools has a malformed entry" "refusal must name the entry"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "a malformed exclusion list stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  printf '%s\n' 'mcp__srv__writeTool' > "$dir/home/config/crew-exclude-tools"
  out=$(run_control "$dir" "$id" relaunch --harness codex --note "switch runtime"); rc=$?
  expect_code 1 "$rc" "relaunching onto a runtime that cannot hide tools must refuse"
  assert_contains "$out" "config/crew-exclude-tools" "refusal must name the config file"
  [ "$(cat "$dir/fake/command")" = pi ] || fail "an unhonorable exclusion list stopped the running agent"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch sent lifecycle input"
  pass "fm-control relaunch: exclusion-list refusals happen before the running agent stops"
}

test_explicit_model_wins_over_the_recorded_one() {
  local dir out rc
  dir=$(new_case explicit rl7)
  add_ship_task "$dir" rl7 claude
  out=$(run_control "$dir" rl7 relaunch --model sonnet --effort low --note "dialling down"); rc=$?
  expect_code 0 "$rc" "relaunch with explicit axes should succeed"$'\n'"$out"
  [ "$(meta_field "$dir" rl7 model)" = sonnet ] || fail "an explicit model should be recorded"
  [ "$(meta_field "$dir" rl7 effort)" = low ] || fail "an explicit effort should be recorded"
  pass "fm-control relaunch: explicit model and effort win over the recorded ones"
}

test_relaunch_onto_an_unverified_harness_is_refused() {
  local dir out rc
  dir=$(new_case badharness rl8)
  add_ship_task "$dir" rl8 claude
  out=$(run_control "$dir" rl8 relaunch --harness someagent --note "x"); rc=$?
  expect_code 1 "$rc" "an unverified target harness should refuse"
  assert_contains "$out" "not a verified harness" "the refusal should name the unverified adapter"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: refuses to relaunch onto an adapter with no verified mechanics"
}

test_wiring_removal_failure_refuses_before_replacement_arm() {
  local dir hook out rc real_rm
  dir=$(new_case wiring-failure rl29)
  add_ship_task "$dir" rl29 claude
  hook="$dir/home/state/rl29.claude-settings.json"
  mkdir -p "${hook%/*}"
  printf '{}\n' > "$hook"
  real_rm=$(command -v rm)
  make_rm_failure_stub "$dir"
  out=$(FM_REAL_RM="$real_rm" FM_FAKE_RM_FAIL_PATH="$hook" \
    run_control "$dir" rl29 relaunch --note "retry after wiring cleanup"); rc=$?
  expect_code 1 "$rc" "an undeletable prior hook must fail closed"$'\n'"$out"
  assert_contains "$out" "could not retire claude wiring" \
    "the failure should identify prior wiring cleanup"
  [ -e "$hook" ] || fail "the fixture should retain the undeletable prior hook"
  assert_no_grep "Firstmate operational input waiting: read" "$dir/fake/literal" \
    "replacement launch must not be armed after wiring cleanup fails"
  [ "$(journal_field "$dir" rl29 phase)" = failed:launching ] \
    || fail "the transaction should record the partial launch failure"
  [ "$(journal_field "$dir" rl29 rollback)" = prior-record-kept ] \
    || fail "unpublished rollback should retain the live durable record"
  pass "fm-control relaunch: wiring cleanup failure refuses replacement arming"
}

test_ship_relaunch_ignores_the_crew_harness_config() {
  local dir out
  dir=$(new_case crewcfg rl20)
  add_ship_task "$dir" rl20 claude
  mkdir -p "$dir/home/config"
  printf 'codex\n' > "$dir/home/config/crew-harness"
  out=$(run_control "$dir" rl20 relaunch --note "same worker, same runtime")
  assert_contains "$out" "harness=claude from=claude" \
    "a ship relaunch must keep its recorded harness rather than re-reading crew config"
  [ "$(meta_field "$dir" rl20 harness)" = claude ] \
    || fail "a ship relaunch must not silently move onto the configured crew harness"
  pass "fm-control relaunch: a ship task keeps its recorded harness instead of re-reading crew config"
}

test_spawn_relaunch_without_a_harness_reuses_the_recorded_one() {
  local dir out
  dir=$(new_case spawnharness rl21)
  add_ship_task "$dir" rl21 claude
  mkdir -p "$dir/home/config"
  printf 'codex\n' > "$dir/home/config/crew-harness"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl21 --relaunch)
  [ "$(meta_field "$dir" rl21 harness)" = claude ] \
    || fail "fm-spawn --relaunch without --harness must reuse the recorded harness, got '$(meta_field "$dir" rl21 harness)'"
  assert_contains "$out" "spawned rl21 harness=claude" "the launch should report the recorded harness"
  pass "fm-spawn --relaunch: with no explicit harness it reuses the task's recorded one, never the crew default"
}

# A promoted scout records kind=ship and a custom ship branch in its meta, but
# its brief is the scout scaffold: it never gained a Ship branch line, and a
# relaunch cannot regenerate the brief (--branch-prefix is refused there). The
# recorded branch is authoritative, so the relaunch must proceed on it.
test_spawn_relaunch_of_promoted_scout_uses_the_recorded_branch() {
  local dir out
  dir=$(new_case promotebranch rl42)
  add_ship_task "$dir" rl42 claude
  printf 'branch=fix/rl42\n' >> "$dir/home/state/rl42.meta"
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl42 --relaunch)
  assert_contains "$out" "spawned rl42" "the relaunch should complete on the recorded branch"
  assert_contains "$out" "records no ship branch" "the brief gap should be reported, not silent"
  assert_contains "$out" "recorded branch fix/rl42" "the relaunch should name the branch it adopted"
  [ "$(meta_field "$dir" rl42 branch)" = "fix/rl42" ] \
    || fail "the recorded branch must survive the relaunch"
  pass "fm-spawn --relaunch: a promoted scout with a recorded custom branch relaunches on it instead of being refused"
}

test_promoted_scout_relaunch_receives_the_current_delivery_contract() {
  local dir home id brief launch out mode rule wt scout_line ship_line followup_line
  for mode in no-mistakes direct-PR local-only; do
    id="rl-promoted-${mode}"
    dir=$(new_case "promoted-scout-$mode" "$id")
    home="$dir/home"
    mkdir -p "$home/config"
    printf '%s\n' "$home.task-copies" > "$home/config/git-worktree-root"
    wt=$(fm_test_native_task_worktree "$home" "$id" "$dir/proj" "task-$id") \
      || fail "$mode: could not create the native copy"
    ln -sfn "$wt" "$dir/wt"
    FM_HOME="$home" "$BRIEF" "$id" firstmate --scout >/dev/null \
      || fail "$mode: could not scaffold the scout brief"
    brief="$home/data/$id/brief.md"
    sed 's/{TASK}/Fix the promotion relaunch contract./; s/{FIRSTMATE_SPEC}/Preserve the current delivery mode./' \
      "$brief" > "$brief.filled"
    mv "$brief.filled" "$brief"
    {
      echo "window=fmses:w$id:p1"
      echo "endpoint_task_id=$id"
      echo backend=herdr
      echo herdr_session=fmses
      echo "herdr_workspace_id=w$id"
      echo "herdr_tab_id=w$id:t1"
      echo "herdr_pane_id=w$id:p1"
      echo allocator=git
      echo "worktree=$wt"
      echo "project=$(cd "$dir/proj" && pwd -P)"
      echo "harness=claude"
      echo "kind=scout"
      echo "tasktmp=/tmp/fm-$id"
      echo "model=default"
      echo "effort=default"
    } > "$home/state/$id.meta"
    printf '%s\n' "fm-$id" > "$dir/fake/windows"
    printf '%s' "$wt" > "$dir/fake/cwd"
    fm_test_herdr_seed "$dir/fakebin" "$id" "" "$wt"

    printf '%s\n' 'Continue scouting and deliver a report only.' '' '- Repro' '' \
      '  ```sh' '  printf "example\n"' '' 'Continue with the API check.' > "$dir/scout-note"
    out=$(run_control "$dir" "$id" relaunch --note-file "$dir/scout-note") \
      || fail "$mode: scout relaunch should succeed before promotion: $out"
    ! grep -Eq '^ *```$' "$home/data/$id/$FM_CONTROL_RELAUNCH_NOTES_BASENAME" \
      || fail "$mode: replay repair was persisted in the raw note history"
    out=$(FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
      "$PROMOTE" "$id" --mode "$mode" --yolo off 2>&1) \
      || fail "$mode: scout promotion should succeed: $out"
    assert_grep 'This is a SCOUT task' "$brief" \
      "$mode: the reproduction fixture lost the original scout delivery text"
    assert_grep 'Never push to any remote and never open a PR' "$brief" \
      "$mode: the reproduction fixture lost the stale scout prohibition"

    printf 'zsh' > "$dir/fake/command"
    out=$(run_spawn "$dir" "$id" --relaunch) \
      || fail "$mode: promoted scout relaunch should succeed: $out"
    launch="$home/data/$id/launch-brief.md"
    scout_line=$(grep -nFx 'Continue scouting and deliver a report only.' "$launch" | cut -d: -f1)
    ship_line=$(grep -nFx '# Current delivery mode contract' "$launch" | cut -d: -f1)
    [ -n "$scout_line" ] && [ "$scout_line" -lt "$ship_line" ] \
      || fail "$mode: old scout note must precede the ship contract on direct relaunch"
    out=$(run_control "$dir" "$id" relaunch --note 'Continue the ship implementation from its last commit.') \
      || fail "$mode: ship relaunch should succeed after promotion: $out"
    scout_line=$(grep -nFx 'Continue scouting and deliver a report only.' "$launch" | cut -d: -f1)
    ship_line=$(grep -nFx '# Current delivery mode contract' "$launch" | cut -d: -f1)
    followup_line=$(grep -nFx 'Continue the ship implementation from its last commit.' "$launch" | cut -d: -f1)
    [ -n "$scout_line" ] && [ -n "$followup_line" ] &&
      [ "$scout_line" -lt "$ship_line" ] && [ "$ship_line" -lt "$followup_line" ] \
      || fail "$mode: replay reordered notes around the ship contract"
    assert_grep 'Continue with the API check.' "$launch" "$mode: replay lost the instruction after the list excerpt"
    ! grep -Eq '^ *```$' "$launch" \
      || fail "$mode: replay synthesized a fence after the list had ended"
    assert_no_grep 'firstmate:notes-before-promotion:' "$launch" "$mode: launch leaked internal promotion framing"
    assert_grep "This task is now kind=ship with mode=$mode" "$launch" \
      "$mode: the replacement launch did not receive the promoted task identity"
    assert_grep 'Any earlier "Never push" or scout-only delivery language in this file is superseded' "$launch" \
      "$mode: the replacement launch left the stale scout prohibition readable at face value"
    case "$mode" in
      direct-PR)
        rule="1. Never push to the default branch (push only your \`fm/$id\` branch). Never merge a PR." ;;
      local-only)
        rule="1. Never push to any remote and never open a PR. Work only on your \`fm/$id\` branch; firstmate handles the merge into local \`main\`." ;;
      *)
        rule='1. Never push to the default branch. Never merge a PR.' ;;
    esac
    assert_grep "$rule" "$launch" \
      "$mode: the replacement launch did not receive the current ship push and merge safety rule"
    assert_grep "git checkout -b fm/$id" "$launch" \
      "$mode: the replacement launch did not receive its promoted branch name"
    assert_grep 'Inventory this worktree' "$launch" \
      "$mode: the replacement launch did not receive the scratch-state inventory step"
    assert_grep 'Carry over only the intended fix changes' "$launch" \
      "$mode: the replacement launch did not receive the carry-over boundary"
    assert_grep "Delivery contract: mode=$mode" "$launch" \
      "$mode: the replacement launch did not receive the actual ship delivery mode"
  done
  pass "fm-promote/fm-spawn --relaunch: the current ship contract supersedes stale scout delivery text"
}

# fm-spawn arms per-task wiring on harness PREFIXES, because a task launched
# from a raw command records that command's basename rather than the exact
# adapter name. Retirement must resolve the same way, or a task recorded as
# `claude-latest` would have its generated settings armed and never retired.
test_prefixed_prior_harness_wiring_is_still_retired() {
  local dir settings
  dir=$(new_case prefixwiring rl30)
  add_ship_task "$dir" rl30 claude-latest
  settings="$dir/home/state/rl30.claude-settings.json"
  printf '{}\n' > "$settings"
  printf 'zsh' > "$dir/fake/command"
  run_spawn "$dir" rl30 --relaunch --harness codex >/dev/null
  [ ! -e "$settings" ] \
    || fail "a prefixed prior harness must still have its generated settings retired"
  pass "fm-spawn --relaunch: wiring armed under a prefixed harness name is still retired"
}

# --- 3 and 4. refusals before the agent is touched ---------------------------

test_missing_worktree_refuses_before_stopping_anything() {
  local dir out rc
  dir=$(new_case nowt rl10)
  add_ship_task "$dir" rl10 claude
  rm -rf "$(cd "$dir/wt" && pwd -P)"
  out=$(run_control "$dir" rl10 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "a missing worktree should refuse"
  assert_contains "$out" "recorded worktree" "the refusal should name the missing local copy"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "a refused relaunch must send nothing"
  pass "fm-control relaunch: an unaccountable local copy refuses before the agent is touched"
}

test_missing_instructions_refuse_before_stopping_anything() {
  local dir out rc
  dir=$(new_case nobrief rl11)
  add_ship_task "$dir" rl11 claude
  rm -f "$dir/home/data/rl11/brief.md"
  out=$(run_control "$dir" rl11 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "missing instructions should refuse"
  assert_contains "$out" "no instructions" "the refusal should name the missing instructions"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "a refused relaunch must not stop the agent"
  pass "fm-control relaunch: a worker with nothing to work from is never launched"
}

test_checkpoint_refusal_leaves_the_record_byte_identical() {
  local dir before after
  dir=$(new_case bytes rl12)
  add_ship_task "$dir" rl12 claude
  before=$(cat "$dir/home/state/rl12.meta")
  rm -rf "$dir/wt/.git"
  run_control "$dir" rl12 relaunch --note "x" >/dev/null 2>&1
  after=$(cat "$dir/home/state/rl12.meta")
  [ "$before" = "$after" ] || fail "a refused relaunch must leave the durable record byte-identical"
  pass "fm-control relaunch: a refusal before the agent is stopped leaves the durable record untouched"
}

test_checkpoint_refuses_uninspectable_head_and_status() {
  local dir out rc real_git
  real_git=$(command -v git)

  dir=$(new_case badhead rl22)
  add_ship_task "$dir" rl22 claude
  make_git_failure_stub "$dir"
  out=$(FM_REAL_GIT="$real_git" FM_FAKE_GIT_FAILURE=head \
    run_control "$dir" rl22 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "an uninspectable HEAD should refuse"
  assert_contains "$out" "HEAD cannot be inspected" "the refusal should name the failed HEAD proof"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "HEAD inspection failure must not stop the agent"

  dir=$(new_case badstatus rl23)
  add_ship_task "$dir" rl23 claude
  make_git_failure_stub "$dir"
  out=$(FM_REAL_GIT="$real_git" FM_FAKE_GIT_FAILURE=status \
    run_control "$dir" rl23 relaunch --note "x"); rc=$?
  expect_code 1 "$rc" "an uninspectable worktree status should refuse"
  assert_contains "$out" "status cannot be inspected" "the refusal should name the failed dirty-state proof"
  [ "$(cat "$dir/fake/command")" = claude ] || fail "status inspection failure must not stop the agent"
  pass "fm-control relaunch: checkpoint inspection failures refuse before stopping"
}

# --- 5. failure after the agent is stopped -----------------------------------

test_launch_failure_keeps_the_prior_record_and_reports_it() {
  local dir out rc before
  dir=$(new_case rollback rl13)
  add_ship_task "$dir" rl13 claude
  before=$(cat "$dir/home/state/rl13.meta")
  # The endpoint's shell is not in the recorded worktree, so the launch owner
  # refuses AFTER the previous agent has already been stopped.
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  out=$(run_control "$dir" rl13 relaunch --harness codex --note "carry this forward"); rc=$?
  expect_code 1 "$rc" "a failed launch should fail closed"$'\n'"$out"
  assert_contains "$out" "no agent is running" "the failure should say no agent is running"
  assert_contains "$out" "$(cd "$dir/wt" && pwd -P)" "the failure should say where the work is preserved"
  [ "$(cat "$dir/home/state/rl13.meta")" = "$before" ] \
    || fail "a failed launch must keep the prior durable record"
  [ "$(journal_field "$dir" rl13 phase)" = "failed:launching" ] \
    || fail "the journal should record the failed phase, got '$(journal_field "$dir" rl13 phase)'"
  [ "$(journal_field "$dir" rl13 rollback)" = "prior-record-kept" ] \
    || fail "the journal should record what the rollback did"
  assert_grep "carry this forward" "$dir/home/data/rl13/$FM_CONTROL_RELAUNCH_NOTES_BASENAME" \
    "the progress note must survive so a later recovery still has it"
  pass "fm-control relaunch: a launch failure after the stop keeps the prior record and reports the real state"
}

test_prepublication_failure_keeps_concurrent_durable_metadata() {
  local dir control_pid link_out rc i=0
  dir=$(new_case rollback-race rl30)
  add_ship_task "$dir" rl30 claude
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  FM_FAKE_CWD_RACE_READY="$dir/cwd-race-ready" \
    run_control "$dir" rl30 relaunch --harness codex --note "preserve concurrent metadata" \
      > "$dir/control.out" &
  control_pid=$!
  while [ ! -e "$dir/cwd-race-ready" ] && [ "$i" -lt 200 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$dir/cwd-race-ready" ] || {
    kill "$control_pid" 2>/dev/null || true
    wait "$control_pid" 2>/dev/null || true
    fail "relaunch did not reach its pre-publication endpoint check"
  }
  link_out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$ROOT" \
    "$META_WRITER" rl30 x_request=request-30 x_followups=2 2>&1); rc=$?
  expect_code 0 "$rc" "concurrent durable metadata publication should succeed"$'\n'"$link_out"
  wait "$control_pid"; rc=$?
  expect_code 1 "$rc" "the staged pre-publication launch failure should fail closed"
  [ "$(meta_field "$dir" rl30 x_request)" = request-30 ] \
    || fail "rollback erased the concurrent X request"
  [ "$(meta_field "$dir" rl30 x_followups)" = 2 ] \
    || fail "rollback erased the concurrent follow-up count"
  [ "$(journal_field "$dir" rl30 rollback)" = prior-record-kept ] \
    || fail "pre-publication rollback should leave the live record untouched"
  pass "fm-control relaunch: unpublished rollback keeps concurrent durable metadata"
}

test_post_publication_launch_failure_keeps_the_new_record() {
  local dir out rc
  dir=$(new_case published rl24)
  add_ship_task "$dir" rl24 claude
  printf 'codex' > "$dir/fake/becomes"
  out=$(FM_FAKE_LAUNCH_TRANSPORT_FAIL_AFTER_START=1 \
    run_control "$dir" rl24 relaunch --harness codex --note "keep the published record"); rc=$?
  expect_code 1 "$rc" "a post-publication launch failure should fail closed"$'\n'"$out"
  [ "$(meta_field "$dir" rl24 harness)" = codex ] \
    || fail "a published replacement record must not be rewritten to the prior harness"
  [ -n "$(meta_field "$dir" rl24 control_relaunch_tx)" ] \
    || fail "the published replacement record should identify its relaunch transaction"
  [ "$(journal_field "$dir" rl24 rollback)" = none-new-record-kept ] \
    || fail "the journal should record that the published replacement record was kept"
  pass "fm-control relaunch: post-publication failure keeps the new durable record"
}

test_stop_transport_failure_reconciles_a_dead_agent() {
  local dir out rc
  dir=$(new_case stopfail rl25)
  add_ship_task "$dir" rl25 claude
  out=$(FM_FAKE_EXIT_TRANSPORT_FAIL_AFTER_STOP=1 \
    run_control "$dir" rl25 relaunch --note "preserve this after stop"); rc=$?
  expect_code 1 "$rc" "a stop transport failure should fail closed"$'\n'"$out"
  [ "$(cat "$dir/fake/command")" = zsh ] || fail "the fixture should stop the old agent before reporting transport failure"
  [ "$(journal_field "$dir" rl25 phase)" = failed:stopping ] \
    || fail "the journal should retain the pre-stop phase on a partial stop"
  [ "$(journal_field "$dir" rl25 rollback)" = prior-record-kept-agent-dead ] \
    || fail "rollback should reconcile the observed dead agent"
  assert_contains "$out" "no agent is running" "the failure should report the reconciled dead state"
  assert_grep "preserve this after stop" "$dir/home/data/rl25/$FM_CONTROL_RELAUNCH_NOTES_BASENAME" \
    "the progress note should survive once the old agent has stopped"
  pass "fm-control relaunch: partial stop reconciles actual agent state"
}

test_complete_journal_failure_rolls_back_from_durable_phase() {
  local dir out rc real_mv
  dir=$(new_case completejournal rl27)
  add_ship_task "$dir" rl27 claude
  printf 'codex' > "$dir/fake/becomes"
  real_mv=$(command -v mv)
  make_mv_failure_stub "$dir"
  out=$(FM_REAL_MV="$real_mv" FM_FAKE_COMPLETE_JOURNAL_MV_FAIL=1 \
    run_control "$dir" rl27 relaunch --harness codex --note "keep durable phase honest"); rc=$?
  expect_code 1 "$rc" "a failed complete journal replacement should fail closed"$'\n'"$out"
  [ "$(journal_field "$dir" rl27 phase)" = failed:launching ] \
    || fail "rollback should start from the last durable launching phase"
  [ "$(journal_field "$dir" rl27 rollback)" = none-new-agent-confirmed ] \
    || fail "rollback should retain the confirmed-running replacement"
  [ "$(meta_field "$dir" rl27 harness)" = codex ] \
    || fail "journal failure must not rewrite the published replacement record"
  assert_contains "$out" "replacement is running" \
    "journal failure should report the confirmed-running replacement"
  assert_not_contains "$out" "no running agent could be confirmed" \
    "journal failure should not contradict the confirmed agent state"
  pass "fm-control relaunch: failed journal replacement preserves durable phase"
}

test_prepublication_abort_retires_replacement_wiring_and_busy_state() {
  local dir out rc real_mv meta
  dir=$(new_case prepublishcleanup rl28)
  add_ship_task "$dir" rl28 claude
  meta="$dir/home/state/rl28.meta"
  real_mv=$(command -v mv)
  make_mv_failure_stub "$dir"
  out=$(FM_REAL_MV="$real_mv" FM_FAKE_META_PUBLISH_MV_FAIL="$meta" \
    run_control "$dir" rl28 relaunch --note "clean partial replacement state"); rc=$?
  expect_code 1 "$rc" "a failed metadata publication should fail closed"$'\n'"$out"
  [ "$(meta_field "$dir" rl28 harness)" = claude ] \
    || fail "a failed publication should retain the prior durable record"
  [ ! -e "$dir/home/state/rl28.claude-settings.json" ] \
    || fail "an aborted replacement should remove its harness wiring"
  [ ! -e "$dir/home/state/rl28.busy-gen" ] \
    || fail "an aborted replacement should retire its busy generation"
  [ ! -e "$dir/home/state/rl28.busy-state" ] \
    || fail "an aborted replacement should remove its seeded busy record"
  [ "$(journal_field "$dir" rl28 rollback)" = prior-record-kept ] \
    || fail "the journal should record the unpublished replacement rollback"
  pass "fm-spawn relaunch: prepublication abort removes replacement state"
}

test_journal_records_the_checkpoint_it_proved() {
  local dir head
  dir=$(new_case journal rl14)
  add_ship_task "$dir" rl14 claude
  printf 'scratch\n' > "$dir/wt/uncommitted.txt"
  head=$(git -C "$dir/wt" rev-parse HEAD)
  run_control "$dir" rl14 relaunch --note "keeping the scratch file" >/dev/null
  [ "$(journal_field "$dir" rl14 worktree_head)" = "$head" ] \
    || fail "the checkpoint should record the head it preserved"
  [ "$(journal_field "$dir" rl14 worktree_dirty)" = yes ] \
    || fail "the checkpoint should record that uncommitted work was present"
  [ -f "$dir/wt/uncommitted.txt" ] || fail "uncommitted work must survive a relaunch"
  pass "fm-control relaunch: the checkpoint records the exact unlanded work it preserved"
}

# --- concurrency safety ----------------------------------------------------

test_concurrent_relaunch_is_refused() {
  local dir out rc lock holder i
  dir=$(new_case lock rl19)
  add_ship_task "$dir" rl19 claude
  lock="$dir/home/state/.control-rl19.lock"
  # A live holder of this task's control lock, taken through the same lock
  # library fm-control uses.
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  i=0
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || { kill "$holder" 2>/dev/null; fail "could not stage a held control lock"; }
  printf 'held\n' > "$dir/home/state/rl19.composer-dialog"
  out=$(run_control "$dir" rl19 relaunch --note "concurrent"); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "a second concurrent control action should refuse"
  assert_contains "$out" "another lifecycle action is already running" \
    "the refusal should name the concurrent action"
  [ "$(cat "$dir/fake/command")" = claude ] \
    || fail "a refused concurrent relaunch must not stop the agent"
  [ "$(cat "$dir/home/state/rl19.composer-dialog" 2>/dev/null)" = held ] \
    || fail "a refused concurrent relaunch must not remove the lock holder's dialog file"
  pass "fm-control relaunch: two control actions on one task serialize instead of interleaving"
}

test_direct_spawn_relaunch_participates_in_the_lifecycle_lock() {
  local dir out rc lock holder i=0
  dir=$(new_case spawnlock rl26)
  add_ship_task "$dir" rl26 claude
  printf 'zsh' > "$dir/fake/command"
  lock="$dir/home/state/.control-rl26.lock"
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || fail "could not stage the lifecycle lock"
  out=$(run_spawn "$dir" rl26 --relaunch --harness claude); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "direct relaunch spawn should refuse a held lifecycle lock"
  assert_contains "$out" "another lifecycle action is already running" \
    "direct relaunch spawn should name lifecycle contention"
  [ -z "$(cat "$dir/fake/literal")" ] || fail "contended direct relaunch spawn must deliver no launch bytes"
  pass "fm-spawn relaunch: direct entry participates in lifecycle serialization"
}

test_promotion_participates_in_the_lifecycle_lock_before_metadata_resolution() {
  local dir out rc lock holder i=0
  dir=$(new_case promotelock rl29)
  add_ship_task "$dir" rl29 claude
  lock="$dir/home/state/.control-rl29.lock"
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    sleep 30
  ) &
  holder=$!
  while [ ! -e "$lock" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$lock" ] || fail "could not stage the promotion lifecycle lock"
  out=$(FM_HOME="$dir/home" "$PROMOTE" rl29 --mode direct-PR --yolo on 2>&1); rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  expect_code 1 "$rc" "promotion should refuse a concurrent lifecycle action"
  assert_contains "$out" "another lifecycle action is already running" \
    "promotion should lock before interpreting the task metadata"
  [ "$(meta_field "$dir" rl29 kind)" = ship ] \
    || fail "a contended promotion must leave task metadata unchanged"
  pass "fm-promote: promotion participates in lifecycle serialization"
}

# --- 6. fm-spawn --relaunch's own refusals -----------------------------------

test_spawn_relaunch_refuses_a_live_agent() {
  local dir out rc
  dir=$(new_case live rl15)
  add_ship_task "$dir" rl15 claude
  out=$(run_spawn "$dir" rl15 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching into a live endpoint should refuse"
  assert_contains "$out" "positively agent-free endpoint" "the refusal should demand an agent-free endpoint"
  assert_contains "$out" "fm-control.sh rl15 exit" "the refusal should point at the way to stop it"
  pass "fm-spawn --relaunch: refuses to launch a second agent into a live endpoint"
}

test_spawn_relaunch_refuses_a_symlinked_task_record_before_inspection() {
  local dir meta target out rc
  dir=$(new_case symlink-meta rl37)
  add_ship_task "$dir" rl37 claude
  meta="$dir/home/state/rl37.meta"
  target="$dir/foreign-task-record"
  mv "$meta" "$target"
  ln -s "$target" "$meta"
  mv "$dir/fakebin/.herdr-hook" "$dir/fakebin/.herdr-hook-real"
  cat > "$dir/fakebin/.herdr-hook" <<SH
#!/usr/bin/env bash
: > "$dir/relaunch-endpoint-inspected"
exec "$dir/fakebin/.herdr-hook-real" "\$@"
SH
  chmod +x "$dir/fakebin/.herdr-hook"

  out=$(run_spawn "$dir" rl37 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching from symlinked metadata should refuse"
  assert_contains "$out" "task record resolves outside its authorized directory" \
    "relaunch did not identify the unsafe task record"
  [ -L "$meta" ] || fail "relaunch replaced or removed the symlinked record"
  assert_present "$target" "relaunch removed the foreign record target"
  assert_absent "$dir/relaunch-endpoint-inspected" \
    "relaunch inspected or acted on an endpoint from unsafe metadata"
  pass "fm-spawn --relaunch: symlinked records refuse before inspection"
}

test_spawn_relaunch_keeps_its_early_meta_lock_continuous() {
  local dir lock out rc
  dir=$(new_case continuous-meta-lock rl38)
  add_ship_task "$dir" rl38 claude
  printf 'zsh' > "$dir/fake/command"
  lock="$dir/home/state/.meta-rl38.lock"
  mv "$dir/fakebin/.herdr-hook" "$dir/fakebin/.herdr-hook-real"
  cat > "$dir/fakebin/.herdr-hook" <<SH
#!/usr/bin/env bash
if [ -d "$lock" ]; then
  if [ ! -e "$dir/lock-observation-started" ]; then
    : > "$dir/lock-observation-started"
    : > "$lock/continuity-sentinel"
  elif [ ! -e "$lock/continuity-sentinel" ]; then
    : > "$dir/meta-lock-was-recreated"
  fi
fi
exec "$dir/fakebin/.herdr-hook-real" "\$@"
SH
  chmod +x "$dir/fakebin/.herdr-hook"

  out=$(run_spawn "$dir" rl38 --relaunch --harness claude); rc=$?
  expect_code 0 "$rc" "relaunch with one continuous meta lock should succeed"$'\n'"$out"
  assert_present "$dir/lock-observation-started" \
    "test did not observe the relaunch-held meta lock"
  assert_absent "$dir/meta-lock-was-recreated" \
    "relaunch released or recreated its already-held meta lock"
  pass "fm-spawn --relaunch: keeps its early meta lock continuous"
}

test_spawn_relaunch_refuses_a_pending_authoritative_close() {
  local dir meta marker out rc
  dir=$(new_case pending-close rl36)
  add_ship_task "$dir" rl36 claude
  meta="$dir/home/state/rl36.meta"
  printf 'spawn_gen=spawn-pending\n' >> "$meta"
  cp "$meta" "$dir/meta.before"
  mkdir -p "$dir/wt/.claude"
  printf 'prior wiring\n' > "$dir/home/state/rl36.claude-settings.json"
  marker="$dir/home/state/rl36.backlog-close"
  printf 'id=rl36\ndata=%s\nspawn_gen=spawn-pending\narg=--note\narg=local%%20main\n' \
    "$dir/home/data" > "$marker"
  printf 'zsh' > "$dir/fake/command"

  out=$(run_spawn "$dir" rl36 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "relaunching over a pending close should refuse"
  assert_contains "$out" "pending authoritative backlog close" \
    "the refusal should identify the close that still owns the task"
  cmp -s "$dir/meta.before" "$meta" \
    || fail "pending-close refusal replaced the task incarnation"
  assert_grep 'prior wiring' "$dir/home/state/rl36.claude-settings.json" \
    "pending-close refusal cleared the prior worker wiring"
  assert_present "$marker" "pending-close refusal discarded the authoritative close"
  pass "fm-spawn --relaunch: pending closes refuse before replacement begins"
}

test_spawn_relaunch_refuses_contradicting_flags() {
  local dir out rc
  dir=$(new_case flags rl16)
  add_ship_task "$dir" rl16 claude
  printf 'zsh' > "$dir/fake/command"
  out=$(run_spawn "$dir" rl16 --relaunch --backend herdr); rc=$?
  expect_code 1 "$rc" "--backend should be refused alongside --relaunch"
  assert_contains "$out" "recorded backend" "the refusal should name the recorded backend rule"
  out=$(run_spawn "$dir" rl16 --relaunch --scout); rc=$?
  expect_code 1 "$rc" "--scout should be refused alongside --relaunch"
  assert_contains "$out" "recorded kind" "the refusal should name the recorded kind rule"
  out=$(run_spawn "$dir" rl16 "$dir/proj" --relaunch); rc=$?
  expect_code 1 "$rc" "a project positional should be refused alongside --relaunch"
  assert_contains "$out" "takes the task id only" "the refusal should name the positional rule"
  pass "fm-spawn --relaunch: every identity axis comes from the record, and a contradicting flag refuses"
}

test_spawn_relaunch_refuses_an_unrecorded_task() {
  local dir out rc
  dir=$(new_case norecord rl17)
  add_ship_task "$dir" rl17 claude
  out=$(run_spawn "$dir" nosuchtask --relaunch); rc=$?
  expect_code 1 "$rc" "an unrecorded task should refuse"
  assert_contains "$out" "needs an existing task record" "the refusal should name the missing record"
  pass "fm-spawn --relaunch: an unrecorded task is refused"
}

test_spawn_relaunch_refuses_a_pane_outside_the_worktree() {
  local dir out rc
  dir=$(new_case wrongcwd rl18)
  add_ship_task "$dir" rl18 claude
  printf 'zsh' > "$dir/fake/command"
  printf '%s' "$dir/proj" > "$dir/fake/cwd"
  out=$(run_spawn "$dir" rl18 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "a pane outside the worktree should refuse"
  assert_contains "$out" "did not return to its recorded worktree" "the refusal should name the wrong location"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch must launch nothing in the pane"
  pass "fm-spawn --relaunch: refuses to start a replacement outside the copy holding its work"
}

# --- 7. reclaiming a task whose endpoint is gone ----------------------------
#
# Before this, `missing` was a terminal state: fm-spawn --relaunch accepted only
# `dead` and told the caller to stop the agent first, while fm-control exit
# refused `missing` outright and told the caller to reconcile the task first -
# and there is no reconcile verb. Each command named the other as its
# prerequisite, so a task whose pane or workspace was destroyed could not be
# reclaimed by anything, and any no-mistakes approval it was parked on had no
# seat left to answer it.

test_reclaim_refuses_an_unreadable_endpoint() {
  local dir out rc
  dir=$(new_case gone-unreadable rl63)
  add_ship_task "$dir" rl63 claude
  # The agent read itself fails non-definitively. That is not evidence of
  # absence, and reading it as one is exactly how two agents end up in one
  # endpoint.
  : > "$dir/fake/agent-unreadable"

  out=$(run_spawn "$dir" rl63 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "an unreadable endpoint must still refuse"
  assert_contains "$out" "positively agent-free endpoint" \
    "only a POSITIVELY proven agent-free endpoint may be relaunched into"
  assert_absent "$dir/fake/created-windows" \
    "a refused relaunch must not create an endpoint"
  [ ! -s "$dir/fake/literal" ] || fail "a refused relaunch must launch nothing"
  pass "reclaim: an unclassifiable endpoint is still refused, so two agents cannot share one"
}

# --- herdr: a stopped server is not a destroyed endpoint --------------------
#
# Stopping and restarting a named Herdr server preserves workspace, tab, pane
# and label ids; only the harness processes and their registrations die
# (docs/herdr-backend.md "Restart and liveness behavior"). The recovery-grade
# classifier still reads a stopped server as `missing`, so a reclaim that
# believed that verdict would abandon a pane that was about to come back and
# open a second tab beside it.
#
# Canned/stateful fake only - never a real herdr session.
make_herdr_stub() {  # <case-dir>
  local fb="$1/fakebin"
  mkdir -p "$fb"
  # The herdr server-ensure poll must actually wait between reads, so this case
  # keeps the real sleep rather than the other cases' instant stub.
  rm -f "$fb/sleep"
  cat > "$fb/herdr" <<'SH'
#!/usr/bin/env bash
set -u
D=$FM_FAKE_DIR
printf '%s\n' "$*" >> "$D/herdr-log"
if [ "${1:-}" = status ] && [ "${2:-}" = --json ]; then
  if [ -f "$D/herdr-stopped" ]; then
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":false}}\n'
  else
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":true}}\n'
  fi
  exit 0
fi
if [ "${1:-}" = server ]; then
  rm -f "$D/herdr-stopped"
  exit 0
fi
if [ -f "$D/herdr-stopped" ]; then
  # Every operational call against a stopped server fails at the transport,
  # with no JSON body to classify.
  echo 'error: could not connect to the herdr server' >&2
  exit 1
fi
case "${1:-} ${2:-}" in
  'pane get')
    if [ -f "$D/herdr-pane-response" ]; then
      cat "$D/herdr-pane-response"
      exit 1
    fi
    if [ "${3:-}" = "$(cat "$D/herdr-pane")" ]; then
      printf '{"result":{"pane":{"pane_id":"%s","foreground_cwd":"%s"}}}\n' \
        "${3:-}" "$(cat "$D/cwd")"
    else
      # Only the pane this case says survived can be read back. Any other pane
      # id is structurally gone, which is herdr's `pane_not_found`.
      printf '{"error":{"code":"pane_not_found"}}\n'
    fi
    exit 0 ;;
  'agent get')
    if [ -f "$D/herdr-agent-registration" ]; then
      cat "$D/herdr-agent-registration"
    elif [ -f "$D/herdr-agent-live" ]; then
      # The agent came back with its server. Nothing here is reclaimable.
      printf '{"result":{"agent":{"agent_status":"idle"}}}\n'
    else
      # A pane that comes back holding no agent is the adoptable state.
      printf '{"error":{"code":"agent_not_found"}}\n'
    fi
    exit 0 ;;
  'pane process-info')
    # A retained registration with a shell-only pane models an exited agent
    # whose Herdr status authority still belongs to its previous session.
    if [ -f "$D/herdr-agent-registration" ]; then
      printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":4242,"foreground_processes":[]}}}\n' \
        "$(cat "$D/herdr-pane")"
    else
      printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":4242,"foreground_processes":[{"pid":4243,"name":"claude","argv":["claude"],"cmdline":"claude"}]}}}\n' \
        "$(cat "$D/herdr-pane")"
    fi
    exit 0 ;;
  'pane send-text')
    # Mirrors the shared provider's `becomes`: delivering the launch brief is what
    # makes an agent exist on this pane, so the control plane's alive-wait can
    # observe the replacement come up. A launch arrives as a short line sourcing
    # the staged launch file rather than the literal command, so read that file
    # back before deciding what was delivered - exactly as the provider above
    # and tests/fixtures.sh do.
    payload=${4:-}
    case "$payload" in
      ". '"*"'") staged=${payload#". '"}; staged=${staged%"'"}; [ ! -f "$staged" ] || payload=$(cat "$staged") ;;
    esac
    case "$payload" in
      *'encode launch-brief'* | *'Firstmate operational input waiting: read'*)
        printf '%s\n' "$payload" > "$D/launched-command"
        : > "$D/herdr-agent-live" ;;
    esac
    exit 0 ;;
  'workspace list')
    printf '{"result":{"workspaces":[]}}\n'
    exit 0 ;;
  'workspace create')
    if [ -f "$D/herdr-workspace-create-fails" ]; then
      echo 'error: workspace create failed' >&2
      exit 1
    fi
    printf '{"result":{"workspace":{"workspace_id":"wsnew"},"tab":{"tab_id":"seedtab"}}}\n'
    exit 0 ;;
  'tab list')
    printf '{"result":{"tabs":[]}}\n'
    exit 0 ;;
  'tab create')
    # The re-created endpoint. Recording it lets a case prove the pane the
    # record ends up naming is the one this call minted.
    printf '%s\n' "$*" >> "$D/herdr-created-tabs"
    printf '{"result":{"tab":{"tab_id":"tabnew"},"root_pane":{"pane_id":"%%9"}}}\n'
    # From here on the new pane is the one that reads back.
    printf '%s' '%9' > "$D/herdr-pane"
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/herdr"
  cat > "$fb/ps" <<'SH'
#!/usr/bin/env bash
if [ -f "$FM_FAKE_DIR/herdr-agent-registration" ]; then
  case "$*" in
    '-axo pid=,ppid=,comm=') printf '4242 1 bash\n' ;;
    '-p 4242 -o args=') printf 'bash\n' ;;
    *) exec /bin/ps "$@" ;;
  esac
else
  exec /bin/ps "$@"
fi
SH
  chmod +x "$fb/ps"
}

# add_herdr_ship_task <case-dir> <id> [session] [surviving-pane]: a ship task
# recorded on the herdr backend, with its server stopped so its endpoint
# classifies `missing`. <surviving-pane> is the pane id the fake will answer for
# once that server is back; default is the recorded one (it survived the
# restart). Pass a different id to model a pane that genuinely did not.
add_herdr_ship_task() {  # <case-dir> <id> [session] [surviving-pane]
  local dir=$1 id=$2 ses=${3:-fmlab} survivor=${4:-'%7'}
  local home="$dir/home" proj="$dir/proj" wt
  mkdir -p "$home/config"
  printf '%s\n' "$home.task-copies" > "$home/config/git-worktree-root"
  wt=$(fm_test_native_task_worktree "$home" "$id" "$proj" "task-$id") || fail "could not create the native copy for $id"
  ln -sfn "$wt" "$dir/wt"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<EOF
# Task
## Captain's intent
Exercise a herdr reclaim safely.

## Firstmate spec
Keep the recorded endpoint when it outlives its server.
EOF
  {
    echo "window=$ses:%7"
    echo "endpoint_task_id=$id"
    echo allocator=git
    echo "worktree=$wt"
    echo "project=$(cd "$proj" && pwd -P)"
    echo "harness=claude"
    echo "kind=ship"
    echo "mode=no-mistakes"
    echo "yolo=off"
    echo "tasktmp=/tmp/fm-$id"
    echo "model=default"
    echo "effort=default"
    echo "backend=herdr"
    echo "herdr_session=$ses"
    echo "herdr_workspace_id=ws1"
    echo "herdr_tab_id=tab1"
    echo "herdr_pane_id=%7"
  } > "$home/state/$id.meta"
  printf '%s' "$wt" > "$dir/fake/cwd"
  printf '%s' "$survivor" > "$dir/fake/herdr-pane"
  : > "$dir/fake/herdr-log"
  : > "$dir/fake/herdr-stopped"
  TASK_TMPS+=("/tmp/fm-$id")
}

# Sets HERDR_CASE_DIR rather than echoing it, so callers invoke it as a plain
# statement. A `dir=$(herdr_case_or_skip ...)` would run add_herdr_ship_task in
# a command-substitution subshell, where its TASK_TMPS registration would
# mutate a discarded copy and the EXIT trap would never remove the
# out-of-tmproot /tmp/fm-<id> root the spawn creates.
HERDR_CASE_DIR=
herdr_case_or_skip() {  # <name> <id> [session] [surviving-pane]
  HERDR_CASE_DIR=
  command -v jq >/dev/null 2>&1 || return 1
  HERDR_CASE_DIR=$(new_case "$1" "$2")
  add_herdr_ship_task "$HERDR_CASE_DIR" "$2" "${3:-fmlab}" "${4:-%7}"
  make_herdr_stub "$HERDR_CASE_DIR"
  return 0
}

test_herdr_relaunch_resumes_only_the_registered_pi_session() {
  local dir out rc=0 command registered
  for registered in pi claude; do
    herdr_case_or_skip "resume-$registered" "resume-$registered" || {
      echo "skip - herdr relaunch needs jq (the herdr adapter parses JSON with it)"
      return 0
    }
    dir=$HERDR_CASE_DIR
    rm -f "$dir/fake/herdr-stopped"
    sed -i 's/^harness=claude$/harness=pi/' "$dir/home/state/resume-$registered.meta"
    # Keep the pane's status authority registered to an existing Pi session,
    # while process-info proves that its previous agent has exited.
    printf '{"result":{"agent":{"agent":"%s","agent_status":"idle","agent_session":{"kind":"path","value":"/tmp/pi-bound-session.jsonl"}}}}\n' \
      "$registered" > "$dir/fake/herdr-agent-registration"
    out=$(run_spawn "$dir" "resume-$registered" --relaunch --harness pi) || rc=$?
    expect_code 0 "$rc" "Herdr Pi relaunch should complete ($registered registration)"$'\n'"$out"
    command=$(cat "$dir/fake/launched-command")
    if [ "$registered" = pi ]; then
      assert_contains "$command" "--session '/tmp/pi-bound-session.jsonl'" \
        "the replacement Pi must resume the session that owns Herdr status authority"
    else
      assert_not_contains "$command" "--session" \
        "a Pi replacement must not resume a foreign adapter's conversation"
    fi
    rc=0
  done
  pass "fm-spawn --relaunch: resumes the bound Pi session only for a Pi registration"
}

test_herdr_reclaim_adopts_a_pane_that_outlived_its_server() {
  local dir out rc=0 log stray
  herdr_case_or_skip gone-herdr rl68 || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_spawn "$dir" rl68 --relaunch --harness claude) || rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 0 "$rc" "a pane that outlived its stopped server is adoptable"$'\n'"$out"$'\n'"$log"

  assert_contains "$log" "server --session fmlab" \
    "the reclaim must bring the RECORDED session's server back before deciding anything"
  assert_contains "$log" "agent get %7 --session fmlab" \
    "the reclaim must re-read the recorded pane once its server is running"
  assert_not_contains "$log" "workspace create" \
    "adopting a preserved pane must not create a workspace"
  assert_not_contains "$log" "tab create" \
    "adopting a preserved pane must not open a second tab beside it"
  # Every call belongs to the session the record names. A rebind resolves its
  # container from the ambient session instead, which is how the preserved pane
  # ends up orphaned in a workspace nothing points at.
  stray=$(printf '%s\n' "$log" | grep -v -- '--session fmlab$' | grep -v '^status --json$' || true)
  [ -z "$stray" ] || fail "a herdr reclaim touched a session the record does not name: $stray"
  assert_contains "$out" "window=fmlab:%7" "the reclaim should report the adopted endpoint"
  [ "$(meta_field "$dir" rl68 herdr_pane_id)" = '%7' ] \
    || fail "the adopted record's pane id changed, got $(meta_field "$dir" rl68 herdr_pane_id)"
  [ "$(meta_field "$dir" rl68 herdr_tab_id)" = tab1 ] \
    || fail "the adopted record's tab id changed, got $(meta_field "$dir" rl68 herdr_tab_id)"
  [ "$(meta_field "$dir" rl68 window)" = 'fmlab:%7' ] \
    || fail "the adopted record's endpoint moved, got $(meta_field "$dir" rl68 window)"
  assert_contains "$log" "pane send-text %7 " \
    "the replacement's launch brief must be delivered into the adopted pane"
  pass "reclaim: a herdr pane that outlived its stopped server is adopted, never orphaned beside a new tab"
}

test_herdr_exit_reports_already_stopped_when_the_pane_outlived_its_server() {
  local dir out rc=0 selector
  herdr_case_or_skip gone-herdr-exit rl72 || {
    echo "skip - herdr exit needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_control "$dir" rl72 exit) || rc=$?
  expect_code 0 "$rc" "a pane that outlived its stopped server holds no agent, which is success"$'\n'"$out"
  assert_contains "$out" "already-stopped" \
    "the endpoint is there and idle, which is the ordinary already-stopped outcome"
  assert_not_contains "$out" "endpoint-gone" \
    "a pane that survived its server's restart was never gone"
  [ "$(meta_field "$dir" rl72 window)" = 'fmlab:%7' ] \
    || fail "exit must leave the recorded endpoint exactly as it found it"
  for selector in rl72 'fmlab:%7'; do
    out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
      FM_ROOT_OVERRIDE="$dir/home" "$ROOT/bin/fm-send.sh" "$selector" 'pwd > result.txt' 2>&1); rc=$?
    if [ "$selector" = rl72 ]; then
      expect_code 0 "$rc" "stopped Herdr worker lost its inbox steer: $out"
    else
      expect_code 1 "$rc" "stopped Herdr endpoint accepted typed text: $out"
      assert_contains "$out" "confirmed-stop receipt" "Herdr text refusal did not name the stop"
    fi
    out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" FM_FAKE_DIR="$dir/fake" \
      FM_ROOT_OVERRIDE="$dir/home" "$ROOT/bin/fm-send.sh" "$selector" --key Enter 2>&1); rc=$?
    expect_code 1 "$rc" "stopped Herdr worker accepted a raw key: $out"
    assert_contains "$out" "confirmed-stop receipt" "Herdr key refusal did not name the stop"
  done
  if grep -E 'pane send-(text|key)' "$dir/fake/herdr-log" >/dev/null; then
    fail "stopped Herdr worker received typed input"
  fi
  pass "fm-control exit: a herdr pane that outlived its stopped server is already-stopped, not gone"
}

test_herdr_rebind_stays_in_the_recorded_session() {
  local dir out rc=0 log
  # The record names session `fmlab`; this seat has no ambient HERDR_SESSION, so
  # the adapter's own default is `default`. The recorded pane does NOT come back
  # with the server, so this reclaim really does rebind - and the rebind must
  # land in `fmlab`, never in `default`.
  herdr_case_or_skip gone-herdr-pin rl73 fmlab '%none' || {
    echo "skip - herdr rebind needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR

  out=$(run_spawn "$dir" rl73 --relaunch --harness claude) || rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 0 "$rc" "a herdr pane that did not survive its server should be rebound"$'\n'"$out"$'\n'"$log"

  assert_contains "$log" "tab create" "a destroyed pane must be replaced by a fresh tab"
  [ -z "$(grep -v -- '--session fmlab$' <<<"$log" | grep -v '^status --json$' || true)" ] \
    || fail "the rebind used a herdr session the record does not name: $log"
  [ "$(meta_field "$dir" rl73 herdr_session)" = fmlab ] \
    || fail "the rebound record left its recorded herdr session, got $(meta_field "$dir" rl73 herdr_session)"
  [ "$(meta_field "$dir" rl73 window)" = 'fmlab:%9' ] \
    || fail "the rebound endpoint should be the new pane in the recorded session, got $(meta_field "$dir" rl73 window)"
  [ "$(meta_field "$dir" rl73 herdr_pane_id)" = '%9' ] \
    || fail "the rebound record should name the pane the reclaim minted, got $(meta_field "$dir" rl73 herdr_pane_id)"
  pass "reclaim: a herdr rebind is created in the session the record names, never the ambient one"
}

test_herdr_reclaim_refuses_an_agent_that_came_back() {
  local dir out rc log
  herdr_case_or_skip gone-herdr-alive rl74 || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  # The server was stopped, so the first read says `missing` - but starting it
  # brings the pane AND its agent back. A rebind here would put a second agent
  # in this task's worktree, which is the whole reason absence is re-proven.
  : > "$dir/fake/herdr-agent-live"

  out=$(run_spawn "$dir" rl74 --relaunch --harness claude); rc=$?
  log=$(cat "$dir/fake/herdr-log")
  expect_code 1 "$rc" "a returning agent must refuse, never be duplicated"$'\n'"$out"$'\n'"$log"
  assert_contains "$out" "alive" "the refusal should name the state it actually read"
  assert_not_contains "$log" "tab create" "a refused reclaim must not mint a second tab"
  assert_not_contains "$log" "workspace create" "a refused reclaim must not create a workspace"
  [ "$(meta_field "$dir" rl74 herdr_pane_id)" = '%7' ] \
    || fail "a refused reclaim rewrote the record's pane id"
  pass "reclaim: a herdr agent that came back with its server refuses, so one worktree keeps one agent"
}

test_herdr_reclaim_keeps_the_task_whole() {
  local dir out rc=0 head_before
  herdr_case_or_skip gone-herdr-work rl75 fmlab '%none' || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  printf 'landed on the branch\n' > "$dir/wt/committed.txt"
  git -C "$dir/wt" add committed.txt
  git -C "$dir/wt" -c user.email=t@example.com -c user.name=t commit -qm "work in progress"
  head_before=$(git -C "$dir/wt" rev-parse HEAD)
  printf 'never committed\n' > "$dir/wt/dirty.txt"

  # A reclaim rebinds the ENDPOINT and nothing else. Everything that identifies
  # the task must come through untouched: a record row the reclaim does not
  # own, the armed watcher check and the private binding that authorizes it,
  # and the status log the supervisor reads.
  printf '%s\n' "pr=https://example.invalid/pr/7" >> "$dir/home/state/rl75.meta"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$dir/home/state/rl75.check.sh"
  chmod 0700 "$dir/home/state/rl75.check.sh"
  FM_HOME="$dir/home" "$ROOT/bin/fm-check-register.sh" rl75 >/dev/null \
    || fail "could not arm a custom check for the reclaim fixture"
  printf 'working: parked on an approval nobody can answer\n' >> "$dir/home/state/rl75.status"

  out=$(run_control "$dir" rl75 relaunch --note "the pane was destroyed; pick the work back up") || rc=$?
  expect_code 0 "$rc" "the owning seat should be able to reclaim a task whose pane is gone"$'\n'"$out"

  [ "$(git -C "$dir/wt" rev-parse HEAD)" = "$head_before" ] \
    || fail "a reclaim moved the worktree's HEAD"
  [ "$(git -C "$dir/wt" rev-parse --abbrev-ref HEAD)" = "task-rl75" ] \
    || fail "a reclaim changed the worktree's branch"
  assert_contains "$(cat "$dir/wt/dirty.txt")" "never committed" \
    "a reclaim destroyed or rewrote an uncommitted change"
  assert_present "$dir/wt/committed.txt" "a reclaim destroyed committed work"

  [ "$(meta_field "$dir" rl75 worktree)" = "$(cd "$dir/wt" && pwd -P)" ] \
    || fail "a reclaim must keep the recorded worktree"
  [ "$(meta_field "$dir" rl75 pr)" = "https://example.invalid/pr/7" ] \
    || fail "a reclaim dropped a record row it does not own"
  assert_present "$dir/home/state/rl75.check.sh" "a reclaim retired the task's armed check"
  assert_present "$dir/home/state/rl75.check-trust" "a reclaim broke the armed check's registration"
  assert_contains "$(cat "$dir/home/state/rl75.status")" "parked on an approval nobody can answer" \
    "a reclaim truncated the status log"
  assert_contains "$(cat "$dir/home/data/rl75/$FM_CONTROL_RELAUNCH_NOTES_BASENAME")" "the pane was destroyed" \
    "the replacement must inherit the progress note"
  [ "$(journal_field "$dir" rl75 exit_result)" = endpoint-gone ] \
    || fail "the transaction should record that the endpoint was already gone"
  pass "reclaim: a herdr reclaim rebinds the endpoint and leaves the whole rest of the task alone"
}

test_herdr_rebind_failure_from_a_plain_shell_names_the_real_cause() {
  local dir out rc
  # No HERDR_* env at all, which is how an operator reclaims from ssh or cron.
  # The adapter's ambient session then reads `default` while the record names
  # `fmlab`, but the cross-session launcher guard was never consulted - this
  # seat claims no launcher pane, so placement fell back to the recorded
  # session's labeled container and the container failed for its own reason.
  herdr_case_or_skip gone-herdr-plain rl77 fmlab '%none' || {
    echo "skip - herdr reclaim needs jq (the herdr adapter parses JSON with it)"
    return 0
  }
  dir=$HERDR_CASE_DIR
  : > "$dir/fake/herdr-workspace-create-fails"

  out=$(run_spawn "$dir" rl77 --relaunch --harness claude); rc=$?
  expect_code 1 "$rc" "a container that cannot be ensured must refuse"$'\n'"$out"
  assert_contains "$out" "fmlab" "the refusal should name the session the reclaim was targeting"
  assert_not_contains "$out" "this seat is running in herdr session" \
    "a seat with no launcher pane never hit the cross-session guard, so the refusal must not blame one"
  assert_not_contains "$out" "a reclaim never moves a task to another session" \
    "the operator must not be sent to re-run from another seat when that would not help"
  pass "reclaim: a rebind refused from a plain shell reports the real cause, not a fabricated session mismatch"
}

test_relaunch_reverifies_an_already_in_flight_item_instead_of_rewriting_it() {
  local dir out rc=0
  command -v tasks-axi >/dev/null 2>&1 || {
    pass "skipped: tasks-axi is not installed, so the backlog transition is inert"
    return 0
  }
  fm_tasks_axi_compatible || {
    pass "skipped: native queue or Python is unavailable, so dispatch refuses automatic backlog transitions"
    return 0
  }
  dir=$(new_case reverify rl40)
  add_ship_task "$dir" rl40 claude
  seed_backlog "$dir" rl40 in_flight
  break_tasks_axi_start "$dir"

  out=$(run_control "$dir" rl40 relaunch --note "picking the work back up") || rc=$?
  expect_code 0 "$rc" "a relaunch must not re-run a transition the row already reflects"$'\n'"$out"
  [ "$(backlog_state "$dir" rl40)" = in_flight ] \
    || fail "a relaunch changed an already In-flight item to $(backlog_state "$dir" rl40)"
  pass "relaunch re-reads the backlog item instead of blindly re-running the transition"
}

test_relaunch_moves_a_drifted_item_back_in_flight() {
  local dir out rc=0
  command -v tasks-axi >/dev/null 2>&1 || {
    pass "skipped: tasks-axi is not installed, so the backlog transition is inert"
    return 0
  }
  fm_tasks_axi_compatible || {
    pass "skipped: native queue or Python is unavailable, so dispatch refuses automatic backlog transitions"
    return 0
  }
  dir=$(new_case drifted rl41)
  add_ship_task "$dir" rl41 claude
  seed_backlog "$dir" rl41 queued

  out=$(run_control "$dir" rl41 relaunch --note "picking the work back up") || rc=$?
  expect_code 0 "$rc" "a relaunch onto a drifted item should succeed"$'\n'"$out"
  [ "$(backlog_state "$dir" rl41)" = in_flight ] \
    || fail "a relaunch left its item at $(backlog_state "$dir" rl41)"
  pass "relaunch heals an item that drifted out of In flight while the task stayed live"
}

test_exit_and_relaunch_remove_the_dialog_file() {
  local dir out rc
  dir=$(new_case dialog-file-exit rl70)
  add_ship_task "$dir" rl70 claude
  out=$(run_control "$dir" rl70 exit); rc=$?
  expect_code 0 "$rc" "exit should stop the agent"$'\n'"$out"
  [ ! -e "$dir/home/state/rl70.composer-dialog" ] \
    || fail "exit should remove the dialog file"

  dir=$(new_case dialog-file-relaunch rl71)
  add_ship_task "$dir" rl71 claude
  out=$(run_control "$dir" rl71 relaunch --note "replace the agent"); rc=$?
  expect_code 0 "$rc" "relaunch should replace the agent"$'\n'"$out"
  [ ! -e "$dir/home/state/rl71.composer-dialog" ] \
    || fail "relaunch should remove the dialog file"
  pass "fm-control removes the dialog file after exit and after relaunch"
}

# The lock release removes paths at or under the control lock with rm, so a
# recording rm sees the state directory at the moment of release without a
# second overlapping command.
test_exit_removes_the_dialog_file_before_releasing_the_lock() {
  local dir out rc lock sink trace
  dir=$(new_case dialog-file-order rl72)
  add_ship_task "$dir" rl72 claude
  lock="$dir/home/state/.control-rl72.lock"
  sink="$dir/home/state/rl72.composer-dialog"
  trace="$dir/fake/rm-trace"
  cat > "$dir/fakebin/rm" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in
    "$lock"|"$lock"/*)
      if [ -e "$sink" ]; then echo present; else echo absent; fi >> "$trace"
      break
      ;;
  esac
done
exec "$(command -v rm)" "\$@"
SH
  chmod +x "$dir/fakebin/rm"
  out=$(run_control "$dir" rl72 exit); rc=$?
  expect_code 0 "$rc" "exit should stop the agent"$'\n'"$out"
  [ ! -e "$lock" ] || fail "exit should release the control lock"
  [ "$(tail -n 1 "$trace" 2>/dev/null)" = absent ] \
    || fail "the dialog file must be gone when the control lock is released, got: $(cat "$trace" 2>/dev/null)"
  pass "fm-control exit removes the dialog file before it releases the control lock"
}

test_relaunch_recomputes_codex_default_service() {
  local dir out
  dir=$(new_case codex-service rl-service)
  add_ship_task "$dir" rl-service codex
  printf 'launch_service_control=unverified\n' >> "$dir/home/state/rl-service.meta"
  printf 'codex' > "$dir/fake/command"
  printf 'codex' > "$dir/fake/becomes"
  out=$(FM_FAKE_PANE_RUNNER=/bin/sh run_control "$dir" rl-service relaunch --model gpt-6 --note 'recheck service for replacement')
  expect_code 0 "$?" "codex relaunch failed: $out"
  [ "$(meta_field "$dir" rl-service launch_service_control)" = codex-default ] || fail "relaunch retained stale service control"
  assert_contains "$out" "service_control=codex-default " "relaunch profile must report codex-default"
  pass 'relaunch recomputes default Codex service, preserving task identity'
}

test_relaunch_recomputes_codex_default_service

test_exit_and_relaunch_remove_the_dialog_file
test_exit_removes_the_dialog_file_before_releasing_the_lock
test_two_project_recovery_preserves_independent_approval_and_work
test_same_harness_relaunch_keeps_identity_and_reuses_the_endpoint
test_native_relaunch_preserves_copy_and_reservation
test_relaunch_refuses_before_exit_when_the_composer_holds_pending_text
test_relaunch_refuses_before_exit_when_the_composer_state_is_unproven
test_relaunch_from_linked_home_preserves_recorded_worktree
test_relaunch_preserves_durable_task_metadata
test_relaunch_serializes_concurrent_durable_metadata_publication
test_disabled_relaunch_clears_prior_trace_context
test_relaunch_appends_the_progress_note_to_the_instructions
test_ten_rotations_replay_only_the_latest_pointer
test_rotation_defers_at_a_pending_gate_without_touching_the_brief
test_rotation_recovers_after_a_failed_launch_and_a_torn_pointer
test_relaunch_clears_pending_instruction_receipts pending
test_relaunch_clears_pending_instruction_receipts unread
test_relaunch_requires_a_note_for_a_ship_task
test_harness_switch_moves_the_record_and_clears_prior_wiring
test_legacy_scout_launch_drops_pipeline_recovery
test_older_briefs_get_only_current_wait_instructions
test_harness_switch_does_not_carry_the_old_profile_axes
test_harness_switch_resolves_a_prefixed_recorded_harness
test_prefixed_recorded_harness_requires_explicit_replacement
test_same_harness_relaunch_keeps_the_profile_axes
test_native_ultra_relaunch_preserves_profile_and_rejects_before_stop
test_signed_out_worker_account_pin_refuses_before_stop
test_worker_account_pin_follows_the_relaunch
test_pi_exclude_tools_follow_the_relaunch
test_exclude_tools_refusals_happen_before_the_agent_stops
test_explicit_model_wins_over_the_recorded_one
test_relaunch_onto_an_unverified_harness_is_refused
test_wiring_removal_failure_refuses_before_replacement_arm
test_ship_relaunch_ignores_the_crew_harness_config
test_spawn_relaunch_without_a_harness_reuses_the_recorded_one
test_spawn_relaunch_of_promoted_scout_uses_the_recorded_branch
test_promoted_scout_relaunch_receives_the_current_delivery_contract
test_prefixed_prior_harness_wiring_is_still_retired
test_missing_worktree_refuses_before_stopping_anything
test_missing_instructions_refuse_before_stopping_anything
test_checkpoint_refusal_leaves_the_record_byte_identical
test_checkpoint_refuses_uninspectable_head_and_status
test_launch_failure_keeps_the_prior_record_and_reports_it
test_prepublication_failure_keeps_concurrent_durable_metadata
test_post_publication_launch_failure_keeps_the_new_record
test_stop_transport_failure_reconciles_a_dead_agent
test_complete_journal_failure_rolls_back_from_durable_phase
test_prepublication_abort_retires_replacement_wiring_and_busy_state
test_journal_records_the_checkpoint_it_proved
test_concurrent_relaunch_is_refused
test_direct_spawn_relaunch_participates_in_the_lifecycle_lock
test_promotion_participates_in_the_lifecycle_lock_before_metadata_resolution
test_spawn_relaunch_refuses_a_live_agent
test_spawn_relaunch_refuses_a_symlinked_task_record_before_inspection
test_spawn_relaunch_keeps_its_early_meta_lock_continuous
test_spawn_relaunch_refuses_a_pending_authoritative_close
test_spawn_relaunch_refuses_contradicting_flags
test_spawn_relaunch_refuses_an_unrecorded_task
test_spawn_relaunch_refuses_a_pane_outside_the_worktree
test_reclaim_refuses_an_unreadable_endpoint
test_herdr_relaunch_resumes_only_the_registered_pi_session
test_herdr_reclaim_adopts_a_pane_that_outlived_its_server
test_herdr_exit_reports_already_stopped_when_the_pane_outlived_its_server
test_herdr_rebind_stays_in_the_recorded_session
test_herdr_reclaim_refuses_an_agent_that_came_back
test_herdr_reclaim_keeps_the_task_whole
test_herdr_rebind_failure_from_a_plain_shell_names_the_real_cause
test_relaunch_reverifies_an_already_in_flight_item_instead_of_rewriting_it
test_relaunch_moves_a_drifted_item_back_in_flight
