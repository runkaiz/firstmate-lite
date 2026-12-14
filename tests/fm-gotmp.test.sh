#!/usr/bin/env bash
# Behavior tests for per-task GOTMPDIR support (fm-gotmp).
#
# fm-spawn gives each task a temp root /tmp/fm-<id>/ with Go's build temp nested at
# gotmp/, exports GOTMPDIR into the crewmate pane, and records tasktmp= in the task's
# meta. fm-teardown reads tasktmp= and removes the whole root on cleanup.
#
# These tests exercise the real fm-teardown as a subprocess against a temporary
# home on a fake herdr.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TEARDOWN="$ROOT/bin/fm-teardown.sh"
TMP_ROOT=$(fm_test_tmproot fm-gotmp)

# make_case <id> [tasktmp]: a home whose task <id> is a finished Herdr worker
# (its pane is already gone) on a native copy that no longer exists, so
# teardown runs straight to the temp-root cleanup and record removal. Without
# <tasktmp> the record carries no tasktmp= line. Prints the home.
make_case() {
  local id=$1 tasktmp=${2-} home fakebin wt
  home="$TMP_ROOT/$id/home"
  fakebin=$(fm_fakebin "$TMP_ROOT/$id")
  fm_test_fake_herdr "$fakebin"
  mkdir -p "$home/state" "$home/data" "$home/config"
  fm_test_spawn_project "$TMP_ROOT/$id/project"
  wt=$(fm_test_native_reservation "$home" "$id" "$TMP_ROOT/$id/project")
  fm_write_meta "$home/state/$id.meta" "window=fm-test:w1:p1" "backend=herdr" "allocator=git" \
    "herdr_session=fm-test" "herdr_workspace_id=w1" "herdr_tab_id=w1:t1" "herdr_pane_id=w1:p1" "endpoint_task_id=$id" \
    "worktree=$wt" "project=$TMP_ROOT/$id/project" "harness=claude" "kind=ship" \
    "mode=local-only" "yolo=off" "spawn_gen=s-$id" ${tasktmp:+"tasktmp=$tasktmp"}
  printf '%s' "$home"
}

run_teardown() {  # <home> <id>
  fm_test_in_herdr FM_HOME="$1" PATH="$TMP_ROOT/$2/fakebin:$PATH" bash "$TEARDOWN" "$2"
}

test_teardown_removes_tasktmp_dir() {
  local id=td-rm-z2 task_tmp home out
  task_tmp="$TMP_ROOT/fm-$id"
  mkdir -p "$task_tmp/gotmp"
  printf 'leftover\n' > "$task_tmp/gotmp/build-artifact"
  home=$(make_case "$id" "$task_tmp")
  [ -d "$task_tmp/gotmp" ] || fail "precondition: gotmp missing before teardown"
  out=$(run_teardown "$home" "$id" 2>&1) || fail "teardown exited non-zero with a valid tasktmp: $out"
  [ ! -e "$task_tmp" ] \
    || fail "teardown did not remove the tasktmp dir ($task_tmp still exists)"
  pass "fm-teardown removes the dir pointed to by tasktmp= in meta"
}

test_teardown_skips_gracefully_without_tasktmp() {
  # Backward compat: a meta from a pre-fix task has no tasktmp= line. Teardown must
  # not error and must not remove anything.
  local id=td-absent-z3 home out
  home=$(make_case "$id")
  out=$(run_teardown "$home" "$id" 2>&1) || fail "teardown exited non-zero when tasktmp= was absent: $out"
  pass "fm-teardown skips gracefully when tasktmp= is absent (backward compat)"
}

test_teardown_skips_gracefully_when_dir_missing() {
  # tasktmp= points to a path that does not exist. Teardown must not error.
  local id=td-missing-z4 task_tmp home out
  task_tmp="$TMP_ROOT/never-created-fm-$id"
  [ ! -e "$task_tmp" ] || fail "precondition: task_tmp should not exist yet"
  home=$(make_case "$id" "$task_tmp")
  out=$(run_teardown "$home" "$id" 2>&1) || fail "teardown exited non-zero when tasktmp dir was missing: $out"
  [ ! -e "$task_tmp" ] || fail "teardown created/left the tasktmp dir unexpectedly"
  pass "fm-teardown skips gracefully when tasktmp= points to a nonexistent dir"
}

test_teardown_removes_tasktmp_dir
test_teardown_skips_gracefully_without_tasktmp
test_teardown_skips_gracefully_when_dir_missing
