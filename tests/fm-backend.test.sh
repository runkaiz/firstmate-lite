#!/usr/bin/env bash
# tests/fm-backend.test.sh - runtime-backend selection, metadata, and dispatch
# conformance for bin/fm-backend.sh. Herdr is the single runtime backend:
#
#   1. Unit-tests bin/fm-backend.sh's selection, meta, and dispatch helpers.
#   2. Asserts a removed backend (tmux, zellij, cmux, orca) is refused with a
#      plain switch-to-herdr message wherever it can still be named: config,
#      FM_BACKEND, --backend, and a legacy task record with no backend= line.
#   3. Asserts the `--backend`/`FM_BACKEND` selection refuses unknown backends
#      and the retired `codex-app` backend loudly.
#
# Herdr adapter behavior itself is owned by tests/fm-backend-herdr.test.sh.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
fm_git_identity fmtest fmtest@example.invalid

# shellcheck source=/dev/null
. "$ROOT/bin/fm-backend.sh"

TMP_ROOT=$(fm_test_tmproot fm-backend-tests)

# --- fm-backend.sh unit tests ------------------------------------------------

test_backend_name_precedence() {
  local dir cfg
  dir="$TMP_ROOT/name-precedence"; cfg="$dir/config"
  mkdir -p "$cfg"

  # fm_backend_name reads FM_BACKEND_CONFIG_DIR (bound once, at fm-backend.sh
  # source time, from FM_CONFIG_OVERRIDE); a later FM_CONFIG_OVERRIDE=... prefix
  # on the function call itself does not re-bind it, so these calls set
  # FM_BACKEND_CONFIG_DIR directly. An explicit value is returned verbatim so
  # validation can refuse a removed or unknown name loudly.
  printf 'bogus\n' > "$cfg/backend"
  [ "$(FM_BACKEND='' FM_BACKEND_CONFIG_DIR="$cfg" fm_backend_name)" = bogus ] \
    || fail "fm_backend_name should read config/backend"

  printf 'herdr\n' > "$cfg/backend"
  [ "$(FM_BACKEND=tmux FM_BACKEND_CONFIG_DIR="$cfg" fm_backend_name)" = tmux ] \
    || fail "FM_BACKEND env should win over config/backend"

  pass "fm_backend_name: FM_BACKEND env > config/backend, returned verbatim"
}

# With nothing configured, Herdr is the backend whatever the environment, so the
# result never depends on what this machine has installed or runs inside.
test_backend_name_default_is_herdr() {
  local dir cfg empty errfile out
  dir="$TMP_ROOT/name-default"; cfg="$dir/config-empty"; empty="$dir/empty-path"
  mkdir -p "$cfg" "$empty"
  errfile="$dir/err.txt"

  : > "$errfile"
  out=$(unset HERDR_ENV; PATH="$empty" FM_BACKEND='' FM_BACKEND_CONFIG_DIR="$cfg" fm_backend_name 2>"$errfile")
  [ "$out" = herdr ] || fail "fm_backend_name should default to herdr, got '$out'"
  [ ! -s "$errfile" ] || fail "the Herdr default must stay silent"$'\n'"$(cat "$errfile")"

  out=$(TMUX='fake,1,0' HERDR_ENV=1 FM_BACKEND='' FM_BACKEND_CONFIG_DIR="$cfg" fm_backend_name)
  [ "$out" = herdr ] || fail "an ambient tmux marker must not select a removed backend, got '$out'"

  pass "fm_backend_name: Herdr is the default, silent and independent of ambient multiplexer markers"
}

# fm_backend_detect: environment-marker runtime auto-detection (mirrors
# fm-harness.sh's detect_own layer). Only Herdr's own marker is recognized.
test_backend_detect_precedence() {
  local out

  if out=$(unset HERDR_ENV; fm_backend_detect); then
    fail "fm_backend_detect should return 1 (undetected) with no marker set, got '$out'"
  fi
  if out=$(unset HERDR_ENV; TMUX='fake,1,0' fm_backend_detect); then
    fail "fm_backend_detect must not report a removed tmux backend, got '$out'"
  fi

  out=$(HERDR_ENV=1 fm_backend_detect) \
    || fail "fm_backend_detect should succeed when HERDR_ENV=1"
  [ "$out" = herdr ] || fail "fm_backend_detect should report herdr for HERDR_ENV=1, got '$out'"

  pass "fm_backend_detect: HERDR_ENV=1 -> herdr; no marker or a tmux marker -> undetected"
}

test_backend_validate_refuses_unknown() {
  fm_backend_validate herdr 2>/dev/null || fail "fm_backend_validate should accept herdr"
  local out
  out=$(fm_backend_validate bogus 2>&1) && fail "fm_backend_validate should refuse bogus (no such adapter)"
  assert_contains "$out" "unknown backend 'bogus'" "fm_backend_validate did not name the rejected backend"
  out=$(fm_backend_validate codex-app 2>&1) && fail "fm_backend_validate should refuse codex-app"
  assert_contains "$out" "unknown backend 'codex-app'" "fm_backend_validate accepted codex-app"
  out=$(fm_backend_validate "herdr herdr" 2>&1) && fail "fm_backend_validate should refuse a multi-token backend name"
  assert_contains "$out" "unknown backend 'herdr herdr'" "fm_backend_validate accepted a multi-token backend name"
  pass "fm_backend_validate: herdr accepted, unknown and retired codex-app backends refused loudly"
}

# A home still configured for a backend Firstmate removed gets a plain message
# naming the replacement (tests/fm-bootstrap.test.sh covers the session-start
# report).
test_removed_backend_names_the_switch() {
  local name out
  for name in tmux zellij cmux orca; do
    out=$(fm_backend_validate_spawn "$name" 2>&1) && fail "fm_backend_validate_spawn should refuse removed backend $name"
    assert_contains "$out" "'$name' runtime backend was removed" "the $name refusal did not say the backend was removed"
    assert_contains "$out" "switch to herdr" "the $name refusal did not name the replacement backend"
  done

  pass "a removed backend selection gets a plain switch-to-herdr message"
}

test_backend_source_shell_portable() {
  local out status stub probe
  # zsh does not word-split unquoted expansions; sourcing fm-backend.sh from
  # an interactive zsh session must still recognize known backend names.
  # The claim is name matching and the sibling precheck only: the adapters
  # find their own siblings through BASH_SOURCE, so zsh is not a full load.
  if command -v zsh >/dev/null 2>&1; then
    zsh -c "cd '$ROOT' && source bin/fm-backend.sh && fm_backend_source herdr" >/dev/null 2>&1 \
      || fail "zsh: fm_backend_source herdr should accept the known backend name and find its sibling libraries"
    out=$(zsh -c "cd '$ROOT' && source bin/fm-backend.sh && fm_backend_source bogus" 2>&1) \
      && fail "zsh: fm_backend_source bogus should fail"
    assert_contains "$out" "unknown backend 'bogus'" \
      "zsh: fm_backend_source did not reject bogus with the expected error"
    pass "zsh: fm_backend_source recognizes known backends and rejects unknown ones"

    # zsh ties the lowercase `path` array to PATH; a backend loaded while
    # fm_backend_source clobbers PATH cannot resolve external commands.
    stub="$TMP_ROOT/zsh-source-path"
    probe="$stub/probe"
    mkdir -p "$stub/backends"
    printf 'command -v dirname > "%s"\n' "$probe" > "$stub/backends/herdr.sh"
    for sibling in fm-composer-lib.sh fm-transition-lib.sh fm-agent-process-lib.sh fm-session-lock-lib.sh; do
      : > "$stub/$sibling"
    done
    zsh -c "cd '$ROOT' && source bin/fm-backend.sh && FM_BACKEND_LIB_DIR='$stub' && fm_backend_source herdr" >/dev/null 2>&1 \
      || fail "zsh: fm_backend_source herdr should load a stub adapter"
    [ -s "$probe" ] \
      || fail "zsh: fm_backend_source clobbered PATH while loading a backend adapter"
    pass "zsh: fm_backend_source keeps PATH intact while loading a backend adapter"
  else
    pass "zsh: shell-portable backend matching skipped (zsh not found)"
  fi

  bash -c "cd '$ROOT' && source bin/fm-backend.sh && fm_backend_source herdr && declare -F fm_backend_herdr_capture >/dev/null" 2>/dev/null \
    || fail "bash: fm_backend_source herdr should load the adapter when sourced"
  out=$(bash -c "cd '$ROOT' && source bin/fm-backend.sh && fm_backend_source bogus" 2>&1) \
    && fail "bash: fm_backend_source bogus should fail"
  assert_contains "$out" "unknown backend 'bogus'" \
    "bash: fm_backend_source did not reject bogus with the expected error"
  pass "bash: fm_backend_source recognizes known backends and rejects unknown ones"
}

test_backend_source_requires_adapter_file() {
  local dir adapter exit_status continuation out rc condition test_bash
  dir="$TMP_ROOT/adapter-precheck"
  adapter="$dir/backends/herdr.sh"
  test_bash=${FM_TEST_BASH:-${BASH:-bash}}
  mkdir -p "$dir/backends"

  for condition in missing unreadable; do
    if [ "$condition" = unreadable ]; then
      printf ':\n' > "$adapter"
      chmod 000 "$adapter"
      if [ -r "$adapter" ]; then
        pass "fm_backend_source: unreadable adapter case skipped (this user can read mode-000 files)"
        continue
      fi
    fi
    exit_status="$dir/$condition.exit"
    continuation="$dir/$condition.continued"
    # shellcheck disable=SC2016 # The child Bash expands $1..$4 and $? at runtime.
    out=$("$test_bash" -c '
      . "$1"
      FM_BACKEND_LIB_DIR=$2
      trap '\''printf "%s\n" "$?" > "$3"'\'' EXIT
      set -e
      fm_backend_source herdr
      : > "$4"
    ' _ "$ROOT/bin/fm-backend.sh" "$dir" "$exit_status" "$continuation" 2>&1)
    rc=$?
    [ "$rc" -ne 0 ] || fail "fm_backend_source returned success for a $condition adapter: $out"
    [ -f "$exit_status" ] || fail "fm_backend_source did not record the $condition adapter exit status"
    [ "$(cat "$exit_status")" -ne 0 ] || fail "fm_backend_source lost the $condition adapter failure at EXIT"
    [ ! -e "$continuation" ] || fail "fm_backend_source continued the lifecycle after a $condition adapter"
    pass "fm_backend_source: $condition adapter fails before lifecycle continuation"
  done
}

test_backend_validate_spawn_accepts_known() {
  local out
  fm_backend_validate_spawn herdr 2>/dev/null || fail "fm_backend_validate_spawn should accept herdr"
  out=$(fm_backend_validate_spawn bogus 2>&1) && fail "fm_backend_validate_spawn should still refuse unknown backends"
  assert_contains "$out" "unknown backend 'bogus'" "fm_backend_validate_spawn did not preserve unknown-backend validation"
  out=$(fm_backend_validate_spawn codex-app 2>&1) && fail "fm_backend_validate_spawn should refuse codex-app"
  assert_contains "$out" "unknown backend 'codex-app'" "fm_backend_validate_spawn accepted codex-app"
  pass "fm_backend_validate_spawn: herdr is spawn-supported"
}

# A record with no backend= line predates Herdr-only Firstmate and was written
# for a tmux task, so it is reported as tmux and refused by its consumers rather
# than guessed onto a Herdr endpoint.
test_meta_get_and_backend_of_meta() {
  local meta=$TMP_ROOT/meta-get.meta edge=$TMP_ROOT/meta-get-edge.meta
  fm_write_meta "$meta" "window=firstmate:fm-x1" "harness=claude"
  [ "$(fm_meta_get "$meta" window)" = "firstmate:fm-x1" ] || fail "fm_meta_get did not read window="
  [ "$(fm_meta_get "$meta" missing)" = "" ] || fail "fm_meta_get should print nothing for an absent key"
  [ "$(fm_backend_of_meta "$meta")" = tmux ] || fail "fm_backend_of_meta should report a backend-less legacy record as tmux"

  printf 'backend=herdr\n' >> "$meta"
  [ "$(fm_backend_of_meta "$meta")" = herdr ] || fail "fm_backend_of_meta should read an explicit backend=herdr"

  printf 'token=first\ntoken=last=value' > "$edge"
  [ "$(fm_meta_get "$edge" token)" = "last=value" ] \
    || fail "fm_meta_get did not preserve last-value or no-final-newline semantics"

  pass "fm_meta_get / fm_backend_of_meta: read last key=value; a backend-less legacy record reads as tmux"
}

test_worker_kind_uses_last_value() {
  local meta=$TMP_ROOT/worker-kind.meta
  fm_meta_is_worker "$meta" || fail "missing metadata should keep the default worker kind"
  printf 'backend=herdr\n' > "$meta"
  fm_meta_is_worker "$meta" || fail "a record without kind should be eligible"
  printf 'kind=ship\nkind=legacy' > "$meta"
  if fm_meta_is_worker "$meta"; then
    fail "a later unsupported kind should override ship"
  fi
  printf '\nkind=scout' >> "$meta"
  fm_meta_is_worker "$meta" || fail "a later scout kind should restore eligibility"
  printf '\nkind=' >> "$meta"
  fm_meta_is_worker "$meta" || fail "a later empty kind should use the default worker kind"
  pass "worker eligibility uses the last kind even without a trailing newline"
}

test_resolve_selector_three_forms() {
  local state=$TMP_ROOT/resolve-state out
  mkdir -p "$state"
  fm_write_meta "$state/task1.meta" "window=default:wT:p1" "backend=herdr"
  fm_write_meta "$state/dotfiles-d6.meta" "window=default:wA:p2" "backend=herdr"
  fm_write_meta "$state/fm-turnend-all-harnesses-v9.meta" "window=default:wB:p3" "backend=herdr"

  [ "$(fm_backend_resolve_selector 'sess:win' "$state")" = "sess:win" ] \
    || fail "explicit session:pane should be used as-is"

  [ "$(fm_backend_resolve_selector 'dotfiles-d6' "$state")" = "default:wA:p2" ] \
    || fail "bare non-fm task id should resolve through exact metadata"
  [ "$(fm_backend_of_selector 'dotfiles-d6' 'default:wA:p2' "$state")" = herdr ] \
    || fail "bare non-fm task id should use its recorded backend"
  [ "$(fm_backend_expected_label_of_selector 'dotfiles-d6' "$state")" = "fm-dotfiles-d6" ] \
    || fail "bare non-fm task id should report the spawned fm-<id> label"

  [ "$(fm_backend_resolve_selector 'fm-turnend-all-harnesses-v9' "$state")" = "default:wB:p3" ] \
    || fail "exact fm-* task id should resolve through its exact metadata"
  [ "$(fm_backend_of_selector 'fm-turnend-all-harnesses-v9' 'default:wB:p3' "$state")" = herdr ] \
    || fail "exact fm-* task id should use exact metadata without stripping fm-"
  [ "$(fm_backend_expected_label_of_selector 'fm-turnend-all-harnesses-v9' "$state")" = "fm-fm-turnend-all-harnesses-v9" ] \
    || fail "exact fm-* task id should report the spawned fm-<id> label"

  [ "$(fm_backend_resolve_selector 'fm-task1' "$state")" = "default:wT:p1" ] \
    || fail "fm-<id> label should resolve through <id>.meta's window="
  [ "$(fm_backend_expected_label_of_selector 'fm-task1' "$state")" = "fm-task1" ] \
    || fail "fm-<id> label should preserve its backend label"

  out=$(fm_backend_resolve_selector 'fm-missing' "$state" 2>&1) && fail "fm-<id> with no meta should fail"
  assert_contains "$out" "no metadata for fm-missing" "missing-meta error text changed"

  pass "fm_backend_resolve_selector: session:pane literal, exact task id first, fm-<id> label fallback, fm-* miss refused"
}

test_backend_of_selector_matches_explicit_target_meta() {
  local state=$TMP_ROOT/backend-selector-state
  mkdir -p "$state"
  fm_write_meta "$state/herdr-task.meta" "window=default:w1:p2" "backend=herdr"
  fm_write_meta "$state/legacy-task.meta" "window=firstmate:fm-legacy-task"
  fm_write_meta "$state/custom-window-task.meta" "window=custom-window" "backend=herdr"

  [ "$(fm_backend_of_selector 'fm-herdr-task' 'default:w1:p2' "$state")" = herdr ] \
    || fail "fm-<id> selector should use its recorded backend"
  [ "$(fm_backend_resolve_selector 'custom-window' "$state")" = custom-window ] \
    || fail "raw window selector matching metadata should resolve without a live lookup"
  [ "$(fm_backend_of_selector 'default:w1:p2' 'default:w1:p2' "$state")" = herdr ] \
    || fail "explicit backend target matching metadata should use that task's backend"
  [ "$(fm_backend_of_selector 'firstmate:fm-legacy-task' 'firstmate:fm-legacy-task' "$state")" = tmux ] \
    || fail "explicit target matching a backend-less legacy record should report tmux for refusal"
  [ "$(fm_backend_of_selector 'manual:outside' 'manual:outside' "$state")" = herdr ] \
    || fail "explicit target with no matching metadata should use herdr"

  pass "fm_backend_of_selector: matching metadata decides the backend; unmatched explicit targets use herdr"
}

# --- symlinked project prefix must not false-refuse the isolation guard -----
#
# When the project itself lives under a symlinked prefix (e.g. macOS's
# /tmp -> /private/tmp), fm-spawn.sh's PROJ_ABS - a logical `cd && pwd` -
# differs string-for-string from the physically resolved paths git and the
# pane report. The native copy must still pass the isolation guard, so this
# fails loudly if the PROJ_ABS/PROJ_ABS_REAL canonicalization in
# bin/fm-spawn.sh ever regresses.
test_spawn_symlinked_project_prefix_avoids_false_refusal() {
  local real_root link_root proj home id fb out rc wt
  real_root="$TMP_ROOT/symlink-real"; link_root="$TMP_ROOT/symlink-link"
  mkdir -p "$real_root"
  ln -s "$real_root" "$link_root"
  fm_test_spawn_project "$real_root/proj"
  proj="$link_root/proj"
  home="$TMP_ROOT/symlink-home"
  id=spawnsymlink
  fm_test_spawn_home "$home" claude
  fm_test_spawn_brief "$home" "$id"
  fb=$(fm_test_make_spawn_fakebin "$TMP_ROOT/symlink-fake")
  wt=$(fm_test_native_wt "$home" "$id")

  out=$(fm_test_run_spawn "$home" "$wt" "$fb" "$id" "$proj" claude --mode no-mistakes --yolo off 2>&1)
  rc=$?
  expect_code 0 "$rc" "fm-spawn.sh should succeed for a project reached through a symlinked prefix"$'\n'"$out"
  assert_contains "$out" "worktree=" "fm-spawn.sh did not report the allocated copy"
  assert_not_contains "$out" "isolated worktree" "a symlinked-prefix project tripped the isolation guard"
  pass "fm-spawn.sh: a project reached through a symlinked prefix (e.g. macOS /tmp -> /private/tmp) does not trip the isolation guard's false refusal"
}

# --- a Herdr same-identity restart reclaim adopts the recorded native copy ---
# A fresh spawn of a task whose record already exists reaches Herdr's
# presentation restart reclaim only when presentation spaces are on and an
# exact version 2 journal binds it; native allocation must then adopt the
# task's recorded copy instead of refusing the existing record, and every other
# shape keeps the refusal. Each case asserts the copy, its uncommitted work and
# its reservation are left exactly as they were.

reclaim_fixture() {  # <name> <id> -> sets RC_HOME RC_PROJ RC_WT RC_FB
  local name=$1 id=$2
  RC_HOME="$TMP_ROOT/reclaim-$name-home"
  RC_PROJ="$TMP_ROOT/reclaim-$name-proj"
  fm_test_spawn_home "$RC_HOME" claude
  : > "$RC_HOME/config/herdr-presentation-spaces"
  fm_test_spawn_brief "$RC_HOME" "$id"
  fm_test_spawn_project "$RC_PROJ"
  RC_WT=$(fm_test_native_task_worktree "$RC_HOME" "$id" "$RC_PROJ" "fm/$id") \
    || fail "could not seed the $name reclaim copy"
  printf 'unlanded work\n' > "$RC_WT/in-progress.txt"
  fm_test_write_herdr_meta "$RC_HOME/state/$id.meta" "$id" allocator=git "worktree=$RC_WT" \
    "project=$RC_PROJ" harness=claude kind=ship mode=no-mistakes yolo=off \
    durable_note=keep-this-record
  RC_FB=$(fm_test_make_spawn_fakebin "$TMP_ROOT/reclaim-$name-fake")
}

reclaim_write_v2_journal() {  # <home> <id>
  local home=$1 id=$2 token=AbCdEfGhIjKlMnOpQrStUv label
  label=$(bash -c '. "$1/bin/backends/herdr.sh" && fm_backend_herdr_projection_workspace_label "$2" "$3"' \
    _ "$ROOT" "$id" "$token") || fail "could not derive the reclaim workspace label for $id"
  printf '%s\n' version=2 "task_id=$id" "projection_id=$token" "home=$(cd "$home" && pwd -P)" \
    session=fm-test "workspace_id=w$id" "tab_id=w$id:t1" "pane_id=w$id:p1" \
    parent_workspace_id=wparent parent_label=firstmate "workspace_label=$label" "task_label=fm-$id" \
    > "$home/state/$id.herdr-presentation" || fail "could not write the version 2 reclaim journal for $id"
}

reclaim_assert_copy_untouched() {  # <reservation-copy-or-empty> <label>
  [ "$(cat "$RC_WT/in-progress.txt" 2>/dev/null)" = 'unlanded work' ] \
    || fail "$2 changed or removed the copy's uncommitted work"
  if [ -n "$1" ]; then
    cmp -s "$1" "$RC_HOME/state/$RC_ID.git-worktree" \
      || fail "$2 rewrote the native copy reservation"
  else
    [ ! -e "$RC_HOME/state/$RC_ID.git-worktree" ] \
      || fail "$2 published a native reservation for a legacy copy"
  fi
  [ "$(git -C "$RC_WT" symbolic-ref --short HEAD)" = "fm/$RC_ID" ] \
    || fail "$2 moved the copy off its task branch"
}

test_spawn_native_reclaim_adopts_recorded_copy() {
  local out reservation
  RC_ID=reclaimadopt
  reclaim_fixture adopt "$RC_ID"
  reclaim_write_v2_journal "$RC_HOME" "$RC_ID"
  reservation="$TMP_ROOT/reclaim-adopt.reservation"
  cp "$RC_HOME/state/$RC_ID.git-worktree" "$reservation"
  out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1) \
    || fail "restart reclaim did not complete: $out"
  [ "$(fm_meta_get "$RC_HOME/state/$RC_ID.meta" durable_note)" = keep-this-record ] \
    || fail "restart reclaim erased durable metadata"
  assert_contains "$out" "native reclaim task=$RC_ID adopts recorded worktree=$RC_WT" \
    "a version 2 restart reclaim did not adopt the recorded native copy"
  assert_not_contains "$out" "task metadata already exists" \
    "a version 2 restart reclaim was refused as a duplicate native allocation"
  assert_not_contains "$out" "native allocation task=" \
    "a restart reclaim allocated a new native copy"
  reclaim_assert_copy_untouched "$reservation" "restart reclaim adoption"
  pass "fm-spawn.sh: a Herdr version 2 restart reclaim adopts the recorded native copy with its work intact"
}

test_spawn_native_reclaim_failures_keep_record() {
  local stage out reservation status
  for stage in text enter backlog; do
    RC_ID="reclaimfail$stage"
    reclaim_fixture "fail-$stage" "$RC_ID"
    reclaim_write_v2_journal "$RC_HOME" "$RC_ID"
    reservation="$TMP_ROOT/reclaim-fail-$stage.reservation"
    cp "$RC_HOME/state/$RC_ID.git-worktree" "$reservation"
    cat > "$RC_FB/.herdr-hook" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  'pane send-text')
    case "${4:-}" in
      ". '"*)
        : > "${0%/*}/launch-attempted"
        [ "$RECLAIM_FAILURE" != text ] || exit 1
        ;;
    esac
    ;;
  'pane send-keys')
    if [ "$RECLAIM_FAILURE" = enter ] && [ "${4:-}" = enter ] && [ -f "${0%/*}/launch-attempted" ]; then
      exit 1
    fi
    ;;
esac
SH
    chmod +x "$RC_FB/.herdr-hook"
    fm_test_tasks_toml "$RC_HOME/.tasks.toml"
    "$ROOT/bin/fm-queue.py" add "$RC_ID" 'restart reclaim failure' --kind ship --file "$RC_HOME/data/backlog.md" >/dev/null \
      || fail "could not seed the reclaim backlog"
    cat > "$RC_FB/reclaim-queue" <<'SH'
#!/usr/bin/env bash
if [ "$RECLAIM_FAILURE" = backlog ] && [ "${1:-}" = start ]; then
  : > "${0%/*}/backlog-attempted"
  printf 'injected reclaim backlog failure\n' >&2
  exit 1
fi
exec "$RECLAIM_QUEUE" "$@"
SH
    chmod +x "$RC_FB/reclaim-queue"
    out=$(RECLAIM_FAILURE="$stage" RECLAIM_QUEUE="$ROOT/bin/fm-queue.py" FM_QUEUE_TEST_CLI="$RC_FB/reclaim-queue" \
      fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1)
    status=$?
    [ "$status" -ne 0 ] || fail "$stage reclaim failure unexpectedly succeeded"
    [ -f "$RC_FB/launch-attempted" ] || fail "$stage reclaim did not reach launch delivery: $out"
    [ "$stage" != backlog ] || [ -f "$RC_FB/backlog-attempted" ] \
      || fail "backlog reclaim did not reach the injected commit failure: $out"
    [ "$(fm_meta_get "$RC_HOME/state/$RC_ID.meta" durable_note)" = keep-this-record ] \
      || fail "$stage reclaim failure erased durable task metadata"
    [ "$(fm_meta_get "$RC_HOME/state/$RC_ID.meta" worktree)" = "$RC_WT" ] \
      || fail "$stage reclaim failure lost its recorded copy"
    [ "$(fm_meta_get "$RC_HOME/state/$RC_ID.meta" allocator)" = git ] \
      || fail "$stage reclaim failure lost its recorded allocator"
    reclaim_assert_copy_untouched "$reservation" "$stage reclaim failure"
    out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" --relaunch 2>&1) \
      || fail "guarded relaunch could not recover after $stage reclaim failure: $out"
  done
  pass "fm-spawn.sh: reclaim delivery and backlog failures retain metadata and permit guarded relaunch"
}

test_spawn_native_reclaim_refusals_keep_copy() {
  local out reservation
  RC_ID=reclaimnojournal
  reclaim_fixture nojournal "$RC_ID"
  reservation="$TMP_ROOT/reclaim-nojournal.reservation"
  cp "$RC_HOME/state/$RC_ID.git-worktree" "$reservation"
  out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1) \
    && fail "a fresh spawn over an existing record without a reclaim journal succeeded"
  assert_contains "$out" "task metadata already exists; use guarded task relaunch" \
    "an existing record without a reclaim journal lost the native duplicate refusal"
  assert_not_contains "$out" "native reclaim" "an existing record without a journal was adopted"
  reclaim_assert_copy_untouched "$reservation" "the no-journal refusal"

  RC_ID=reclaimoff
  reclaim_fixture off "$RC_ID"
  printf 'off\n' > "$RC_HOME/config/herdr-presentation-spaces"
  reclaim_write_v2_journal "$RC_HOME" "$RC_ID"
  reservation="$TMP_ROOT/reclaim-off.reservation"
  cp "$RC_HOME/state/$RC_ID.git-worktree" "$reservation"
  out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1) \
    && fail "a fresh spawn over an existing record with presentation spaces off succeeded"
  assert_contains "$out" "task metadata already exists; use guarded task relaunch" \
    "a reclaim journal with presentation spaces off bypassed the native duplicate refusal"
  reclaim_assert_copy_untouched "$reservation" "the presentation-off refusal"

  RC_ID=reclaimlegacy
  reclaim_fixture legacy "$RC_ID"
  # A Treehouse-era record carries no allocator=git line and no reservation.
  sed -i.bak '/^allocator=git$/d' "$RC_HOME/state/$RC_ID.meta"
  rm -f "$RC_HOME/state/$RC_ID.meta.bak" "$RC_HOME/state/$RC_ID.git-worktree"
  reclaim_write_v2_journal "$RC_HOME" "$RC_ID"
  reservation=
  out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1) \
    && fail "a restart reclaim of a legacy Treehouse record succeeded"
  assert_contains "$out" "allocated by the removed Treehouse pool" \
    "a restart reclaim of a legacy Treehouse record did not name the removed allocator"
  reclaim_assert_copy_untouched "$reservation" "the legacy reclaim refusal"

  RC_ID=reclaimforeign
  reclaim_fixture foreign "$RC_ID"
  reclaim_write_v2_journal "$RC_HOME" "$RC_ID"
  sed -i.bak "s|^home=.*|home=$TMP_ROOT|" "$RC_HOME/state/$RC_ID.git-worktree"
  rm -f "$RC_HOME/state/$RC_ID.git-worktree.bak"
  reservation="$TMP_ROOT/reclaim-foreign.reservation"
  cp "$RC_HOME/state/$RC_ID.git-worktree" "$reservation"
  out=$(fm_test_run_spawn "$RC_HOME" "$RC_WT" "$RC_FB" "$RC_ID" "$RC_PROJ" claude --mode no-mistakes --yolo off 2>&1) \
    && fail "a restart reclaim of a foreign-owned copy succeeded"
  assert_contains "$out" "foreign task/home/project ownership" \
    "a restart reclaim of a foreign-owned copy did not refuse on ownership"
  assert_not_contains "$out" "native reclaim task=" "a foreign-owned copy was adopted"
  reclaim_assert_copy_untouched "$reservation" "the foreign-owner reclaim refusal"
  pass "fm-spawn.sh: restart reclaim without a version 2 journal, with presentation off, on a legacy record, or on a foreign copy refuses and keeps the copy"
}

# --- backend selection loudly refuses an unknown backend --------------------

test_spawn_refuses_unknown_backend_flag() {
  local out status
  # bogus names a backend with no adapter at all.
  out=$(FM_ROOT_OVERRIDE='' FM_HOME='' FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" nope-backend-z1 projects/none claude --mode no-mistakes --yolo off --backend bogus 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "fm-spawn --backend bogus should refuse"
  assert_contains "$out" "unknown backend 'bogus'" "fm-spawn did not name the rejected backend"
  pass "fm-spawn.sh --backend bogus is refused loudly"
}

test_spawn_refuses_codex_app_backend_flag() {
  local out status
  out=$(FM_ROOT_OVERRIDE='' FM_HOME='' FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" nope-codex-app-z1 projects/none claude --mode no-mistakes --yolo off --backend codex-app 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "fm-spawn --backend codex-app should refuse"
  assert_contains "$out" "unknown backend 'codex-app'" "fm-spawn accepted the retired codex-app backend"
  pass "fm-spawn.sh --backend codex-app is refused"
}

test_spawn_refuses_unknown_fm_backend_env() {
  local out status
  out=$(FM_ROOT_OVERRIDE='' FM_HOME='' FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' FM_SPAWN_NO_GUARD=1 FM_BACKEND=bogus \
    "$ROOT/bin/fm-spawn.sh" nope-backend-z2 projects/none claude --mode no-mistakes --yolo off 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "FM_BACKEND=bogus should refuse"
  assert_contains "$out" "unknown backend 'bogus'" "fm-spawn did not name the rejected FM_BACKEND"
  pass "fm-spawn.sh honors FM_BACKEND and refuses an unimplemented value loudly"
}

# A removed backend is refused before anything is created, whichever way it is
# named: the per-task flag, FM_BACKEND, or config/backend.
test_spawn_refuses_removed_tmux_backend() {
  local home out status how
  for how in flag env config; do
    home="$TMP_ROOT/removed-tmux-$how"
    fm_test_spawn_home "$home" claude
    fm_test_spawn_brief "$home" "removedtmux$how"
    case "$how" in
      flag)
        out=$(fm_test_in_herdr FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
          FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" FM_SPAWN_NO_GUARD=1 \
          "$ROOT/bin/fm-spawn.sh" "removedtmux$how" projects/none claude --mode no-mistakes --yolo off --backend tmux 2>&1) ;;
      env)
        out=$(env -u HERDR_ENV FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
          FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" FM_SPAWN_NO_GUARD=1 FM_BACKEND=tmux \
          "$ROOT/bin/fm-spawn.sh" "removedtmux$how" projects/none claude --mode no-mistakes --yolo off 2>&1) ;;
      config)
        printf 'tmux\n' > "$home/config/backend"
        out=$(env -u HERDR_ENV -u FM_BACKEND FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
          FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" FM_SPAWN_NO_GUARD=1 \
          "$ROOT/bin/fm-spawn.sh" "removedtmux$how" projects/none claude --mode no-mistakes --yolo off 2>&1) ;;
    esac
    status=$?
    [ "$status" -ne 0 ] || fail "a tmux selection through $how should refuse"
    assert_contains "$out" "'tmux' runtime backend was removed" "the $how tmux refusal did not say the backend was removed"
    assert_absent "$home/state/removedtmux$how.meta" "a refused $how tmux spawn wrote task metadata"
  done
  pass "fm-spawn.sh: tmux through --backend, FM_BACKEND, or config/backend is refused before anything is created"
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit 0
fi

test_backend_name_precedence
test_backend_name_default_is_herdr
test_backend_detect_precedence
test_backend_validate_refuses_unknown
test_removed_backend_names_the_switch
test_backend_source_shell_portable
test_backend_source_requires_adapter_file
test_backend_validate_spawn_accepts_known
test_meta_get_and_backend_of_meta
test_worker_kind_uses_last_value
test_resolve_selector_three_forms
test_backend_of_selector_matches_explicit_target_meta
test_spawn_symlinked_project_prefix_avoids_false_refusal
test_spawn_native_reclaim_adopts_recorded_copy
test_spawn_native_reclaim_failures_keep_record
test_spawn_native_reclaim_refusals_keep_copy
test_spawn_refuses_unknown_backend_flag
test_spawn_refuses_codex_app_backend_flag
test_spawn_refuses_unknown_fm_backend_env
test_spawn_refuses_removed_tmux_backend
