#!/usr/bin/env bash
# Regression tests for cleanup endpoint identity validation and the shared
# project-copy lock that serializes native task-copy allocation and removal.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TEARDOWN="$ROOT/bin/fm-teardown.sh"
TMP_ROOT=$(fm_test_tmproot fm-teardown-endpoint-safety)

# make_case <name> [task-id]: a home whose task <task-id> (default
# fixture-task) owns a clean native copy of a committed project, with a fake
# herdr that has no pane for it - the endpoint of a worker that already exited.
# $case/worktree links to the copy, and its committed `sentinel` file proves the
# copy was left alone. Every fake herdr call is logged to $case/runtime.log.
make_case() {  # <name> [task-id]
  local dir="$TMP_ROOT/$1" id=${2:-fixture-task} wt
  mkdir -p "$dir/home/state" "$dir/home/data" "$dir/home/config" "$dir/fakebin"
  fm_git_init_commit "$dir/project"
  : > "$dir/project/sentinel"
  git -C "$dir/project" add sentinel
  git -C "$dir/project" -c user.name=test -c user.email=test@example.invalid commit -qm sentinel
  wt=$(fm_test_native_reservation "$dir/home" "$id" "$dir/project") || return 1
  git -C "$dir/project" worktree add --quiet --detach "$wt"
  ln -s "$wt" "$dir/worktree"
  fm_test_fake_herdr "$dir/fakebin"
  : > "$dir/runtime.log"
  printf '%s\n' "$dir"
}

# write_task_meta <case> <id> [key=value...]: a native Herdr task record for
# <id>'s copy; extra fields follow the endpoint identity.
write_task_meta() {
  local dir=$1 id=$2
  shift 2
  fm_test_write_herdr_meta "$dir/home/state/$id.meta" "$id" allocator=git \
    "worktree=$(readlink "$dir/worktree")" "project=$(cd "$dir/project" && pwd -P)" \
    kind=ship mode=local-only "spawn_gen=test-$id" "$@"
}

run_case() {  # <case> <id>
  local dir=$1 id=$2
  FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$ROOT" \
  FM_FAKE_HERDR_LOG="$dir/runtime.log" PATH="$dir/fakebin:$PATH" \
    "$TEARDOWN" "$id"
}

assert_refused_without_mutation() {  # <case> <id> <description>
  local dir=$1 id=$2 description=$3 rc
  set +e
  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "$description: teardown unexpectedly succeeded"
  assert_present "$dir/home/state/$id.meta" "$description: metadata changed before refusal"
  assert_present "$dir/worktree/sentinel" "$description: worktree changed before refusal"
  [ ! -s "$dir/runtime.log" ] || fail "$description: runtime command ran before refusal: $(cat "$dir/runtime.log")"
}

# invalid_meta <case> <id> <window-or-NONE> [key=value...]: a native record
# whose endpoint identity is deliberately broken in the named way.
invalid_meta() {
  local dir=$1 id=$2 window=$3 wt project
  shift 3
  wt=$(readlink "$dir/worktree")
  project=$(cd "$dir/project" && pwd -P)
  {
    [ "$window" = NONE ] || printf 'window=%s\n' "$window"
    printf '%s\n' "$@" backend=herdr herdr_session=fm-test herdr_workspace_id=w1 \
      herdr_tab_id=w1:t1 herdr_pane_id=w1:p1 allocator=git "worktree=$wt" \
      "project=$project" kind=ship mode=local-only "spawn_gen=test-$id"
  } > "$dir/home/state/$id.meta"
}

test_invalid_endpoint_records_refuse_before_mutation() {
  local dir id=endpoint-a

  dir=$(make_case missing "$id")
  invalid_meta "$dir" "$id" NONE "endpoint_task_id=$id"
  assert_refused_without_mutation "$dir" "$id" "missing endpoint"

  dir=$(make_case empty "$id")
  invalid_meta "$dir" "$id" "" "endpoint_task_id=$id"
  assert_refused_without_mutation "$dir" "$id" "empty endpoint"

  dir=$(make_case malformed "$id")
  invalid_meta "$dir" "$id" ambient-current-window "endpoint_task_id=$id"
  assert_refused_without_mutation "$dir" "$id" "malformed endpoint"

  dir=$(make_case mismatched "$id")
  invalid_meta "$dir" "$id" fm-test:w1:p1 endpoint_task_id=other-task
  assert_refused_without_mutation "$dir" "$id" "task-mismatched endpoint"

  dir=$(make_case empty-binding "$id")
  invalid_meta "$dir" "$id" fm-test:w1:p1 endpoint_task_id=
  assert_refused_without_mutation "$dir" "$id" "empty task binding"

  dir=$(make_case duplicate-binding "$id")
  invalid_meta "$dir" "$id" fm-test:w1:p1 "endpoint_task_id=$id" "endpoint_task_id=$id"
  assert_refused_without_mutation "$dir" "$id" "duplicate task binding"

  # A legacy record from the removed tmux backend (no backend= line) is
  # preserved rather than cleaned up.
  dir=$(make_case legacy-tmux "$id")
  fm_write_meta "$dir/home/state/$id.meta" \
    "window=firstmate:fm-$id" "endpoint_task_id=$id" \
    "worktree=$(readlink "$dir/worktree")" "project=$dir/project" kind=ship
  assert_refused_without_mutation "$dir" "$id" "legacy tmux record"

  pass "fm-teardown: missing, empty, malformed, ambiguous, task-mismatched, and removed-backend endpoints refuse before every mutation or runtime call"
}

test_supported_backend_endpoint_records_validate() {
  local dir id out rc
  dir=$(make_case valid-backends)
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-backend.sh"

  id=herdr-task
  fm_write_meta "$dir/home/state/$id.meta" \
    "window=lab:w1:p2" "endpoint_task_id=$id" "worktree=$dir/worktree" "project=$dir/project" \
    "backend=herdr" "herdr_session=lab" "herdr_workspace_id=w1" "herdr_tab_id=w1:t2" "herdr_pane_id=w1:p2"
  fm_backend_validate_task_endpoint "$dir/home/state/$id.meta" "$id" || fail "valid Herdr endpoint refused"
  [ "$FM_BACKEND_VALIDATED_BACKEND:$FM_BACKEND_VALIDATED_TARGET" = "herdr:lab:w1:p2" ] \
    || fail "Herdr endpoint validation returned the wrong identity"

  # A record left by a removed backend - an explicit one, or a legacy tmux
  # record with no backend line - is refused with the switch instruction
  # rather than an unknown-backend error.
  id=zellij-task
  fm_write_meta "$dir/home/state/$id.meta" \
    "window=lab:7" "endpoint_task_id=$id" "worktree=$dir/worktree" "project=$dir/project" \
    "backend=zellij" "zellij_session=lab" "zellij_tab_id=3" "zellij_pane_id=7"
  out=$(fm_backend_validate_task_endpoint "$dir/home/state/$id.meta" "$id" 2>&1) \
    && fail "a removed-backend endpoint record validated"
  assert_contains "$out" "removed 'zellij' backend" "the removed-backend refusal did not name the backend"
  assert_contains "$out" "herdr" "the removed-backend refusal did not name the replacement backend"

  id=tmux-task
  fm_write_meta "$dir/home/state/$id.meta" \
    "window=firstmate:fm-$id" "worktree=$dir/worktree" "project=$dir/project"
  out=$(fm_backend_validate_task_endpoint "$dir/home/state/$id.meta" "$id" 2>&1) \
    && fail "a legacy tmux endpoint record validated"
  assert_contains "$out" "removed 'tmux' backend" "the legacy tmux refusal did not name the backend"

  set +e
  fm_backend_kill herdr "" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "herdr generic kill accepted an empty target"
  pass "cleanup identity: valid Herdr records validate, removed-backend records refuse, and an empty Herdr target refuses"
}

test_control_lock_contention_refuses_before_mutation() {
  local dir id=locked-task lock holder i=0 rc
  dir=$(make_case control-lock "$id")
  write_task_meta "$dir" "$id"
  lock="$dir/home/state/.control-$id.lock"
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
  [ -e "$lock" ] || {
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    fail "could not stage a held lifecycle lock"
  }
  invalid_meta "$dir" "$id" "fm-test:w$id:p1" endpoint_task_id=other-task

  set +e
  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "teardown unexpectedly succeeded under lifecycle lock contention"
  assert_present "$dir/home/state/$id.meta" "contended teardown removed task metadata"
  assert_present "$dir/worktree/sentinel" "contended teardown changed the worktree"
  assert_present "$lock" "contended teardown removed another action's lock"
  [ ! -s "$dir/runtime.log" ] \
    || fail "contended teardown reached the runtime: $(cat "$dir/runtime.log")"
  assert_contains "$(cat "$dir/stderr")" "another lifecycle action is already running" \
    "contended teardown should serialize before reading mutable task metadata"
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  pass "fm-teardown: a concurrent lifecycle action refuses before mutation"
}

test_teardown_ignores_task_set_lock() {
  local dir id=publication-task lock ready holder i=0
  dir=$(make_case task-set-lock "$id")
  write_task_meta "$dir" "$id"
  lock="$dir/home/state/.task-set.lock"
  ready="$dir/task-set-lock-ready"
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    trap 'fm_lock_release "$lock"' EXIT
    : > "$ready"
    sleep 30
  ) &
  holder=$!
  while [ ! -e "$ready" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$ready" ] || {
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    fail "could not stage an in-progress task publication"
  }

  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr" \
    || fail "teardown was blocked by an unrelated task publication: $(cat "$dir/stderr")"
  assert_absent "$dir/home/state/$id.meta" "teardown left task metadata"
  assert_absent "$dir/worktree/sentinel" "teardown left the native copy"
  assert_present "$lock" "teardown removed the publisher's lock"
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  pass "fm-teardown: native copy cleanup ignores unrelated task publication locks"
}

test_metadata_lock_serializes_destructive_cleanup() {
  local dir id=metadata-locked-task lock ready release holder teardown_pid i=0 rc
  dir=$(make_case metadata-lock "$id")
  write_task_meta "$dir" "$id"
  lock="$dir/home/state/.meta-$id.lock"
  ready="$dir/meta-lock-ready"
  release="$dir/meta-lock-release"
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_lock_try_acquire "$lock" || exit 1
    trap 'fm_lock_release "$lock"' EXIT
    : > "$ready"
    while [ ! -e "$release" ]; do
      sleep 0.01
    done
  ) &
  holder=$!
  while [ ! -e "$ready" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$ready" ] || {
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    fail "could not stage a held metadata lock"
  }

  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr" &
  teardown_pid=$!
  sleep 0.2
  if ! kill -0 "$teardown_pid" 2>/dev/null; then
    : > "$release"
    wait "$holder" 2>/dev/null || true
    wait "$teardown_pid" 2>/dev/null || true
    fail "teardown did not wait for the shared metadata writer lock"
  fi
  assert_present "$dir/home/state/$id.meta" "metadata-lock contention removed task metadata"
  assert_present "$dir/worktree/sentinel" "metadata-lock contention changed the worktree"
  [ ! -s "$dir/runtime.log" ] \
    || fail "metadata-lock contention reached the runtime: $(cat "$dir/runtime.log")"

  : > "$release"
  wait "$holder" || fail "metadata lock holder failed"
  wait "$teardown_pid"; rc=$?
  expect_code 0 "$rc" "teardown should complete after the metadata writer releases"
  assert_absent "$dir/home/state/$id.meta" \
    "serialized teardown left a task record that a completed writer could resurrect"
  pass "fm-teardown: destructive cleanup serializes with metadata writers"
}

test_retained_finished_endpoint_closes_with_receipt() (
  local dir id=1 state meta lock teardown_pid watch_pid i rc git_bin
  dir=$(make_case retained-finished "$id")
  state="$dir/home/state"
  local FM_STATE_OVERRIDE=$state
  meta="$state/$id.meta"
  write_task_meta "$dir" "$id" harness=claude
  printf 'done: ready for cleanup\n' > "$dir/home/state/$id.status"
  : > "$dir/worktree/inspect-me"
  "$dir/fakebin/herdr" workspace create --session fm-test >/dev/null \
    || fail "could not create the idle fixture pane"
  cat > "$dir/fakebin/.herdr-hook" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  'agent get')
    if [ -n "${FM_TEST_HANDOFF_WATCH:-}" ]; then
      dir=$FM_TEST_HANDOFF_WATCH
      if [ -e "$dir/probe-resumed" ]; then
        : > "$dir/probe-repolled"
      elif [ -e "$dir/probe-first" ]; then
        : > "$dir/probe-held"
        for ((i=0; i<150; i++)); do
          [ ! -e "$dir/probe-release" ] || break
          sleep 0.1
        done
        : > "$dir/probe-resumed"
      else
        : > "$dir/probe-first"
      fi
    fi
    ;;
  'pane close')
    awk -F= '$1 == "worker_stopped" {stop=$2} $1 == "spawn_gen" {gen=$2}
      END {exit !(gen != "" && stop == gen)}' "$FM_HOME/state/1.meta" || exit 1
    ;;
esac
SH
  chmod +x "$dir/fakebin/.herdr-hook"

  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-wake-lib.sh"
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-backend.sh"
  lock=$(fm_meta_lock_path "$meta")
  git_bin=$(command -v git)
  cat > "$dir/fakebin/git" <<'SH'
#!/usr/bin/env bash
if [ -n "${FM_TEST_HANDOFF_TEARDOWN:-}" ] && [ "${3:-} ${4:-} ${5:-}" = 'remote get-url origin' ]; then
  dir=$FM_TEST_HANDOFF_TEARDOWN
  : > "$dir/teardown-handoff"
  for ((i=0; i<150; i++)); do
    [ ! -e "$dir/teardown-release" ] || break
    sleep 0.1
  done
fi
exec "$FM_TEST_HANDOFF_GIT" "$@"
SH
  chmod +x "$dir/fakebin/git"
  export FM_TEST_HANDOFF_GIT=$git_bin
  fm_wake_status_mark_current "$state" "$state/$id.status" || fail "could not mark the prior completion as seen"
  fm_test_track_watcher_state "$state"
  FM_HOME="$dir/home" FM_STATE_OVERRIDE="$state" FM_ROOT_OVERRIDE="$ROOT" \
    FM_TEST_HANDOFF_WATCH="$dir" FM_FAKE_HERDR_LOG="$dir/watch-runtime.log" PATH="$dir/fakebin:$PATH" \
    FM_POLL=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 FM_BACKEND_HERDR_EVENTS_FORCE=0 \
    "$ROOT/bin/fm-watch.sh" > "$dir/watch.out" 2> "$dir/watch.err" &
  watch_pid=$!
  for ((i=0; i<100; i++)); do
    [ ! -e "$dir/probe-held" ] || break
    kill -0 "$watch_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -e "$dir/probe-held" ] || fail "watcher did not reach its recovery recheck: $(cat "$dir/watch.out" "$dir/watch.err"); $(tail -n 12 "$dir/watch-runtime.log" 2>/dev/null)"
  fm_lock_try_acquire "$lock" || fail "could not stage a contended stop receipt"
  FM_TEST_HANDOFF_TEARDOWN="$dir" run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr" &
  teardown_pid=$!
  fm_test_track_process "$teardown_pid"
  for ((i=0; i<100; i++)); do
    [ ! -e "$dir/teardown-handoff" ] || break
    kill -0 "$teardown_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -e "$dir/teardown-handoff" ] || fail "teardown was refused during the watcher probe: $(cat "$dir/stderr")"
  [ -z "$(fm_meta_get "$meta" worker_stopped)" ] || fail "stop receipt bypassed the metadata lock"
  : > "$dir/probe-release"
  for ((i=0; i<100; i++)); do
    [ ! -e "$dir/probe-repolled" ] || break
    kill -0 "$watch_pid" 2>/dev/null || break
    sleep 0.1
  done
  [ -e "$dir/probe-repolled" ] && [ ! -s "$dir/watch.out" ] && [ ! -s "$state/.wake-queue" ] \
    || fail "watcher queued recovery during the stop handoff: $(cat "$dir/watch.out")"
  : > "$dir/teardown-release"
  fm_lock_release "$lock"
  rc=0
  wait "$teardown_pid" || rc=$?
  expect_code 1 "$rc" "untracked leftovers should retain the copy"
  assert_contains "$(cat "$dir/stderr")" "closed the idle endpoint" "teardown did not close the idle pane"
  assert_present "$dir/worktree/inspect-me" "teardown removed the leftover"
  [ "$(fm_meta_get "$meta" worker_stopped)" = "test-$id" ] || fail "retained task lacks its stop receipt"
  if "$dir/fakebin/herdr" pane get w1:p1 --session fm-test >/dev/null; then
    fail "the retained task's pane is still present"
  fi
  local beat
  beat=$(fm_path_mtime "$state/.last-watcher-beat")
  for ((i=0; i<100; i++)); do
    kill -0 "$watch_pid" 2>/dev/null || break
    if [ "$(fm_path_mtime "$state/.last-watcher-beat")" -gt "$((beat + 1))" ]; then
      break
    fi
    sleep 0.1
  done
  kill -0 "$watch_pid" 2>/dev/null && [ "$i" -lt 100 ] && [ ! -s "$dir/watch.out" ] && [ ! -s "$state/.wake-queue" ] \
    || fail "watcher did not keep polling silently after the retained endpoint closed: $(cat "$dir/watch.out")"
  kill "$watch_pid"
  wait "$watch_pid" || true
  rc=0
  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr" || rc=$?
  expect_code 1 "$rc" "a retry should still retain the leftover"
  assert_contains "$(cat "$dir/stderr")" "finished worker stopped through task control: endpoint-gone" \
    "task control did not use teardown's held lock on the uncontended retry"
  pass "teardown publishes the stop receipt across a live watcher poll and closes the retained endpoint without waking firstmate"
)

test_recorded_process_identity_cleanup_is_exact() {
  local dir target_pid control_pid target_record control_record live_command
  dir=$(make_case recorded-process)
  sleep 30 &
  control_pid=$!
  sleep 30 &
  target_pid=$!
  printf '%s\n' "$control_pid" > "$dir/control.pid"
  printf '%s\n' "$target_pid" > "$dir/target.pid"
  target_record=$(cat "$dir/target.pid")
  control_record=$(cat "$dir/control.pid")
  [ "$target_record" = "$target_pid" ] && [ "$control_record" = "$control_pid" ] \
    || fail "recorded process identity changed before cleanup"
  live_command=$(ps -p "$target_record" -o comm= 2>/dev/null | tr -d '[:space:]')
  case "$live_command" in sleep) ;; *) fail "recorded target pid no longer belongs to the expected child" ;; esac
  kill -TERM "$target_record"
  wait "$target_record" 2>/dev/null || true
  kill -0 "$target_record" 2>/dev/null && fail "exact target pid survived cleanup"
  kill -0 "$control_record" 2>/dev/null || fail "independent control process was disturbed"
  kill -TERM "$control_record"
  wait "$control_record" 2>/dev/null || true
  pass "process cleanup: creation-time PID identity removes only the exact child and preserves the control child"
}

test_bare_relative_origin_shares_project_lock_with_clone() {
  local dir second_project primary_lock clone_lock
  dir=$(make_case bare-relative-origin-lock)
  git -C "$dir/project" -c user.name=test -c user.email=test@example.invalid \
    commit --allow-empty -qm lock-fixture
  mkdir -p "$dir/project/remotes"
  git clone -q --bare "$dir/project" "$dir/project/remotes/origin.git"
  git -C "$dir/project" remote add origin remotes/origin.git
  second_project="$dir/second-project"
  git clone -q "$dir/project/remotes/origin.git" "$second_project"

  primary_lock=$(FM_HOME="$dir/home" bash -c \
    '. "$1"; fm_project_copy_lock_path "$2"' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$dir/project") \
    || fail "could not resolve the primary project's bare-origin lock"
  clone_lock=$(FM_HOME="$dir/home" bash -c \
    '. "$1"; fm_project_copy_lock_path "$2"' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$second_project") \
    || fail "could not resolve the clone project's absolute-origin lock"
  [ "$primary_lock" = "$clone_lock" ] \
    || fail "bare and absolute forms of the same local origin resolved different project locks"

  pass "project-copy locking resolves a bare local origin against its source project, matching the provisioned clone"
}

# --- Project-copy lock anchoring across home layouts ---------------------------
#
# The lock is anchored at the local root home, so every home on this machine
# that can allocate copies of the same project must derive the identical file.
# A remote parent binding terminates that walk at the home holding it: its
# parent is on another machine and can neither hold nor observe a lock taken
# here.

write_local_parent_record() {  # <home> <parent-home>
  cat > "$1/.fm-secondmate-parent" <<REC
schema=fm-secondmate-parent.v1
route=local
parent_home=$2
REC
}

write_remote_parent_record() {  # <home>
  cat > "$1/.fm-secondmate-parent" <<'REC'
schema=fm-secondmate-parent.v1
route=remote
parent_host=machine-a
REC
}

make_home() {  # <path>
  mkdir -p "$1/state" "$1/data" "$1/config" "$1/projects"
}

resolve_project_lock() {  # <home> <project>
  FM_HOME="$1" bash -c '. "$1"; fm_project_copy_lock_path "$2"' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$2"
}

test_project_lock_anchors_at_the_local_root_across_home_layouts() {
  local dir main_home main_project local_mate remote_mate remote_child
  local main_lock mate_lock remote_lock child_lock orphan_lock rc
  dir=$(make_case project-lock-anchoring)
  git -C "$dir/project" -c user.name=test -c user.email=test@example.invalid \
    commit --allow-empty -qm anchor-fixture

  # Main-home layout: a root home and a local secondmate beneath it.
  main_home="$dir/home"
  main_project="$main_home/projects/project"
  make_home "$main_home"
  git clone -q "$dir/project" "$main_project"
  local_mate="$dir/local-mate"
  make_home "$local_mate"
  write_local_parent_record "$local_mate" "$main_home"
  git clone -q "$dir/project" "$local_mate/projects/project"

  # Remote layout: a home seeded from another machine, plus its own local child.
  remote_mate="$dir/remote-mate"
  make_home "$remote_mate"
  write_remote_parent_record "$remote_mate"
  git clone -q "$dir/project" "$remote_mate/projects/project"
  remote_child="$dir/remote-mate-child"
  make_home "$remote_child"
  write_local_parent_record "$remote_child" "$remote_mate"
  git clone -q "$dir/project" "$remote_child/projects/project"

  main_lock=$(resolve_project_lock "$main_home" "$main_project") \
    || fail "the root home could not resolve its project lock"
  mate_lock=$(resolve_project_lock "$local_mate" "$local_mate/projects/project") \
    || fail "a local secondmate home could not resolve its project lock"
  remote_lock=$(resolve_project_lock "$remote_mate" "$remote_mate/projects/project") \
    || fail "a remote-seeded secondmate home could not resolve its project lock"
  child_lock=$(resolve_project_lock "$remote_child" "$remote_child/projects/project") \
    || fail "a local child of a remote-seeded home could not resolve its project lock"

  [ "$main_lock" = "$mate_lock" ] \
    || fail "the root home and its local secondmate derived different project locks"
  [ "$remote_lock" = "$child_lock" ] \
    || fail "a remote-seeded home and its local child derived different project locks"
  case "$remote_lock" in
    "$remote_mate/state/"*) ;;
    *) fail "a remote-seeded home anchored its project lock outside its own state: $remote_lock" ;;
  esac

  # An origin-less local-only project still resolves, keyed on its worktree top.
  git init -q "$remote_mate/projects/local-only"
  orphan_lock=$(resolve_project_lock "$remote_mate" "$remote_mate/projects/local-only") \
    || fail "an origin-less local-only project could not resolve its lock in a remote-seeded home"
  [ "$orphan_lock" != "$remote_lock" ] \
    || fail "an origin-less project shared the lock identity of an unrelated origin"

  # Everything other than a remote route still fails closed.
  printf 'schema=fm-secondmate-parent.v1\nroute=sideways\n' \
    > "$remote_child/.fm-secondmate-parent"
  set +e
  resolve_project_lock "$remote_child" "$remote_child/projects/project" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "an unsupported parent route resolved a project lock instead of refusing"

  pass "project-copy locking anchors at the local root for main-home, local-secondmate, and remote-seeded layouts"
}

test_remote_layout_homes_serialize_on_one_project_lock() {
  local dir id=remote-serialize child_home child_project lock holder rc waited=0
  dir=$(make_case remote-lock-exclusion "$id")
  write_remote_parent_record "$dir/home"
  child_home="$dir/child-home"
  child_project="$child_home/projects/project"
  make_home "$child_home"
  write_local_parent_record "$child_home" "$dir/home"
  git clone -q "$dir/project" "$child_project"
  write_task_meta "$dir" "$id"

  # The local child takes the lock its own home derives and stays alive holding
  # it, standing in for a task-copy allocation running in that home right now.
  lock=$(resolve_project_lock "$child_home" "$child_project") \
    || fail "the local child could not resolve the shared project lock"
  FM_HOME="$child_home" bash -c \
    '. "$1"; fm_lock_try_acquire "$2" || exit 1; : > "$3"; exec sleep 30' _ \
    "$ROOT/bin/fm-wake-lib.sh" "$lock" "$dir/lock-held" &
  holder=$!
  while [ ! -e "$dir/lock-held" ] && [ "$waited" -lt 100 ]; do
    kill -0 "$holder" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  [ -e "$dir/lock-held" ] || fail "the local child never took the shared project lock"

  set +e
  run_case "$dir" "$id" > "$dir/stdout" 2> "$dir/stderr"
  rc=$?
  set -e
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true

  [ "$rc" -ne 0 ] \
    || fail "a remote-seeded home removed a task copy while its local child held the shared lock"
  assert_present "$dir/home/state/$id.meta" "contended remote-layout teardown removed the task record"
  assert_present "$dir/worktree/sentinel" "contended remote-layout teardown removed the copy"
  [ ! -s "$dir/runtime.log" ] \
    || fail "contended remote-layout teardown reached the runtime: $(cat "$dir/runtime.log")"
  assert_contains "$(cat "$dir/stderr")" "another task-copy allocation or removal is in progress" \
    "the refusal should name the shared project lock, not some unrelated check"

  pass "project-copy locking still serializes two homes across the remote-seeded boundary"
}

test_invalid_endpoint_records_refuse_before_mutation
test_control_lock_contention_refuses_before_mutation
test_teardown_ignores_task_set_lock
test_metadata_lock_serializes_destructive_cleanup
test_retained_finished_endpoint_closes_with_receipt
test_supported_backend_endpoint_records_validate
test_recorded_process_identity_cleanup_is_exact
test_bare_relative_origin_shares_project_lock_with_clone
test_project_lock_anchors_at_the_local_root_across_home_layouts
test_remote_layout_homes_serialize_on_one_project_lock
