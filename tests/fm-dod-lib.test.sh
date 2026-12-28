#!/usr/bin/env bash
# Behavior tests for bin/fm-dod-lib.sh's named-head reachability gate on ship
# done: acceptance (issue 4768). The gate must test the commit the worker names,
# not merely that some remote-tracking branch exists or moved.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$ROOT/bin/fm-dod-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-dod-lib)
fm_git_identity fmtest fmtest@example.invalid
fakebin=$(fm_fakebin "$TMP_ROOT")
fm_fake_nm_uninitialized "$fakebin"
PATH="$fakebin:$PATH"

accept_done() {  # <kind> <mode> <worktree> <project> <line> [<state> <id> <meta>]
  fm_dod_accept_ship_done "$@"
}

write_merge_marker() {  # <state> <id> <provider> <host> <path> <number>
  printf '%s\n' fm-pr-poll-merge-notified-v1 "$3" "$4" "$5" "$6" > "$1/$2.pr-poll-merge-notified"
  chmod 600 "$1/$2.pr-poll-merge-notified"
}

test_scout_done_is_not_gated() {
  local repo wt
  repo="$TMP_ROOT/scout-repo"
  wt="$TMP_ROOT/scout-wt"
  fm_git_worktree "$repo" "$wt" fm/scout
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  accept_done scout no-mistakes "$wt" "$repo" 'done: report written' \
    || fail "scout done: must not require named-head reachability outside the copy"
  pass "scout done: is not gated"
}

test_unpushed_ship_done_is_refused() {
  local repo wt sha reason rc
  repo="$TMP_ROOT/unpushed-repo"
  wt="$TMP_ROOT/unpushed-wt"
  fm_git_worktree "$repo" "$wt" fm/unpushed
  git -C "$wt" commit -q --allow-empty -m 'fix only in the worktree'
  sha=$(git -C "$wt" rev-parse HEAD)
  reason=$(accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/1 checks green")
  rc=$?
  [ "$rc" -eq 1 ] || fail "unpushed ship done: was accepted (exit $rc)"
  case "$reason" in
    *"named head $sha is unreachable outside the worker copy") ;;
    *) fail "unpushed refusal did not name the commit: $reason" ;;
  esac
  reason=$(accept_done ship no-mistakes "$wt" "$repo" "done: PR https://github.com/example/repo/pull/1")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a published PR note without green wording bypassed named-head custody"
  pass "unpushed ship done: is refused"
}

test_remote_containing_named_head_is_accepted() {
  local repo wt sha
  repo="$TMP_ROOT/pushed-repo"
  wt="$TMP_ROOT/pushed-wt"
  fm_git_worktree "$repo" "$wt" fm/pushed
  git -C "$wt" commit -q --allow-empty -m 'fix on the branch'
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/pushed "$sha"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/2 checks green" \
    || fail "named head on a remote-tracking ref was refused"
  pass "named head on a remote-tracking ref is accepted"
}

test_moved_branch_without_named_head_is_refused() {
  local repo wt main_sha fix_sha reason rc
  repo="$TMP_ROOT/moved-repo"
  wt="$TMP_ROOT/moved-wt"
  fm_git_worktree "$repo" "$wt" fm/moved
  main_sha=$(git -C "$repo" rev-parse main)
  git -C "$wt" commit -q --allow-empty -m 'the actual fix'
  fix_sha=$(git -C "$wt" rev-parse HEAD)
  # The fork branch exists and moved, but only to a merge of the default
  # branch: reachability of that branch is not reachability of the named head.
  git -C "$wt" update-ref refs/remotes/origin/fm/moved "$main_sha"
  reason=$(accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/3 checks green")
  rc=$?
  [ "$rc" -eq 1 ] || fail "moved remote branch without the named head was accepted"
  case "$reason" in
    *"named head $fix_sha is unreachable outside the worker copy") ;;
    *) fail "moved-branch refusal did not name the fix commit: $reason" ;;
  esac
  pass "a moved remote branch that lacks the named head is refused"
}

test_no_mistakes_prevalidation_done_is_not_gated() {
  local repo wt
  repo="$TMP_ROOT/preval-repo"
  wt="$TMP_ROOT/preval-wt"
  fm_git_worktree "$repo" "$wt" fm/preval
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  accept_done ship no-mistakes "$wt" "$repo" 'done: implementation complete' \
    || fail "no-mistakes pre-validation done: must not require named-head reachability"
  pass "no-mistakes pre-validation done: is not gated"
}

test_local_only_linked_branch_is_accepted() {
  local repo wt
  repo="$TMP_ROOT/local-repo"
  wt="$TMP_ROOT/local-wt"
  fm_git_worktree "$repo" "$wt" fm/local
  git -C "$wt" commit -q --allow-empty -m 'local-only work'
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/local" \
    || fail "local-only named branch in a linked worktree was refused"
  pass "local-only linked named branch is reachable from the project clone"
}

test_local_only_detached_head_is_refused() {
  local repo wt sha rc
  repo="$TMP_ROOT/detach-repo"
  wt="$TMP_ROOT/detach-wt"
  fm_git_worktree "$repo" "$wt" fm/detach
  git -C "$wt" commit -q --allow-empty -m 'detached only'
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" checkout -q --detach HEAD
  git -C "$wt" branch -q -D fm/detach
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/detach" >/dev/null \
    && fail "detached local-only head whose branch was deleted was accepted"
  rc=0
  accept_done ship local-only "$wt" "$repo" "done: implementation complete" >/dev/null || rc=$?
  [ "$rc" -eq 1 ] || fail "detached local-only HEAD was accepted as done"
  pass "local-only detached HEAD only in the disposable copy is refused"
}

test_standalone_local_only_needs_project_ref() {
  local repo wt sha
  repo="$TMP_ROOT/stand-project"
  wt="$TMP_ROOT/stand-copy"
  fm_git_init_commit "$repo"
  git clone --quiet "$repo" "$wt"
  git -C "$wt" checkout -q -b fm/stand
  git -C "$wt" commit -q --allow-empty -m 'only in the standalone copy'
  sha=$(git -C "$wt" rev-parse HEAD)
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/stand" >/dev/null \
    && fail "standalone local-only copy was accepted without the named head in the project clone"
  git -C "$repo" fetch -q "$wt" "fm/stand:fm/stand"
  [ "$(git -C "$repo" rev-parse fm/stand)" = "$sha" ] \
    || fail "project clone did not gain the named head"
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/stand" \
    || fail "standalone local-only named head present in the project clone was refused"
  pass "standalone local-only done: requires the named head in the project clone"
}

test_free_text_sha_is_not_the_named_head() {
  local repo wt old new reason rc
  repo="$TMP_ROOT/hex-repo"
  wt="$TMP_ROOT/hex-wt"
  fm_git_worktree "$repo" "$wt" fm/hex
  old=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/main "$old"
  git -C "$wt" commit -q --allow-empty -m 'actual fix'
  new=$(git -C "$wt" rev-parse HEAD)
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: reverted $old and fixed the retry")
  rc=$?
  [ "$rc" -eq 1 ] || fail "free-text SHA on origin/main made an unpushed HEAD accept"
  case "$reason" in
    *"named head $new is unreachable outside the worker copy") ;;
    *) fail "free-text SHA scan still selected the old commit: $reason" ;;
  esac
  pass "a 40-hex token in the note is not the named head"
}

test_recorded_merged_pr_is_landed_after_prune() {
  local repo wt meta state
  repo="$TMP_ROOT/merged-repo"
  wt="$TMP_ROOT/merged-wt"
  state="$TMP_ROOT/merged-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/merged
  git -C "$wt" commit -q --allow-empty -m 'fix, squash-merged and branch pruned'
  meta="$state/merged.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/7\n' \
    "$wt" "$repo" > "$meta"
  write_merge_marker "$state" merged github github.com o/r 7
  accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/7" "$state" merged "$meta" \
    || fail "recorded merged PR was refused after its remote-tracking ref was pruned"
  pass "a recorded merged PR satisfies the gate after prune"
}

test_merge_marker_binds_to_the_named_pr() {
  local repo wt meta state reason rc sha
  repo="$TMP_ROOT/bind-repo"
  wt="$TMP_ROOT/bind-wt"
  state="$TMP_ROOT/bind-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/bind
  git -C "$wt" commit -q --allow-empty -m 'second PR head, never pushed'
  sha=$(git -C "$wt" rev-parse HEAD)
  meta="$state/bind.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/7\n' \
    "$wt" "$repo" > "$meta"
  write_merge_marker "$state" bind github github.com o/r 7
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/9" "$state" bind "$meta")
  rc=$?
  [ "$rc" -eq 1 ] || fail "merge of recorded PR 7 accepted an unpushed done naming PR 9"
  case "$reason" in
    *"named head $sha is unreachable outside the worker copy") ;;
    *) fail "PR 9 refusal did not name the unpushed head: $reason" ;;
  esac
  write_merge_marker "$state" bind github github.com other/r 7
  accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/7" "$state" bind "$meta" >/dev/null \
    && fail "merge marker for another repository's PR 7 was accepted"
  pass "the merged-PR short-circuit applies only to the recorded PR the done line names"
}

test_forge_recorded_head_is_accepted_without_local_object() {
  local repo wt meta state forge_head
  repo="$TMP_ROOT/forge-repo"
  wt="$TMP_ROOT/forge-wt"
  state="$TMP_ROOT/forge-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/forge
  git -C "$wt" commit -q --allow-empty -m 'worker head, not pushed from this copy'
  # The pipeline's own commit: on the forge and in the gate repo, never
  # fetched into the worker clone.
  forge_head=0123456789abcdef0123456789abcdef01234567
  meta="$state/forge.meta"
  printf 'kind=ship\nmode=no-mistakes\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/5\npr_head=%s\n' \
    "$wt" "$repo" "$forge_head" > "$meta"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://github.com/o/r/pull/5 checks green" \
    "$state" forge "$meta" \
    || fail "forge-recorded pr_head the worker clone never fetched was refused"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://github.com/o/r/pull/6 checks green" \
    "$state" forge "$meta" >/dev/null \
    && fail "pr_head recorded for PR 5 was accepted for a done naming PR 6"
  pass "a forge-recorded head for the named PR is accepted without a local object"
}

# A direct-PR worker pushes from its own copy: a commit made after the PR's
# recorded head, never pushed, is the named head and is refused.
test_direct_pr_recorded_head_does_not_cover_unpushed_commit() {
  local repo wt meta state pushed later reason rc
  repo="$TMP_ROOT/postopen-repo"
  wt="$TMP_ROOT/postopen-wt"
  state="$TMP_ROOT/postopen-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/postopen
  git -C "$wt" commit -q --allow-empty -m 'pushed when the PR opened'
  pushed=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/postopen "$pushed"
  git -C "$wt" commit -q --allow-empty -m 'the fix, only in the worktree'
  later=$(git -C "$wt" rev-parse HEAD)
  meta="$state/postopen.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/5\npr_head=%s\n' \
    "$wt" "$repo" "$pushed" > "$meta"
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/5" "$state" postopen "$meta")
  rc=$?
  [ "$rc" -eq 1 ] || fail "direct-PR recorded pr_head accepted an unpushed later commit"
  case "$reason" in
    *"named head $later is unreachable outside the worker copy") ;;
    *) fail "direct-PR refusal did not name the unpushed commit: $reason" ;;
  esac
  pass "a direct-PR recorded head does not cover a later unpushed commit"
}

test_ci_ready_variants_are_gated() {
  local repo wt line rc
  repo="$TMP_ROOT/variant-repo"
  wt="$TMP_ROOT/variant-wt"
  fm_git_worktree "$repo" "$wt" fm/variant
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  for line in \
    'done: PR https://github.com/o/r/pull/5 checks green, risk low' \
    'done: PR https://github.com/o/r/pull/5 - checks green' \
    'done: PR https://github.com/o/r/pull/5 checks green.' \
    'done: PR https://github.com/o/r/pull/5 (checks green)'; do
    rc=0
    accept_done ship no-mistakes "$wt" "$repo" "$line" >/dev/null || rc=$?
    [ "$rc" -eq 1 ] || fail "no-mistakes CI-ready variant skipped the gate: $line"
  done
  pass "no-mistakes CI-ready done: with extra text is gated"
}

test_keyed_and_spaced_done_lines_are_gated() {
  local repo wt line mode rc
  repo="$TMP_ROOT/keyed-repo"
  wt="$TMP_ROOT/keyed-wt"
  fm_git_worktree "$repo" "$wt" fm/keyed
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  for line in \
    'no-mistakes|done [key=fix]: PR https://github.com/o/r/pull/5 checks green' \
    'no-mistakes|done : PR https://github.com/o/r/pull/5 checks green' \
    'direct-PR|done [key=fix]: PR https://github.com/o/r/pull/5' \
    'direct-PR|done: [key=fix] PR https://github.com/o/r/pull/5'; do
    mode=${line%%|*}
    rc=0
    accept_done ship "$mode" "$wt" "$repo" "${line#*|}" >/dev/null || rc=$?
    [ "$rc" -eq 1 ] || fail "$mode done line skipped the gate: ${line#*|}"
  done
  pass "keyed and spaced ship done: lines are gated"
}

test_non_done_lines_are_not_gated() {
  local repo wt
  repo="$TMP_ROOT/nongate-repo"
  wt="$TMP_ROOT/nongate-wt"
  fm_git_worktree "$repo" "$wt" fm/nongate
  git -C "$wt" commit -q --allow-empty -m 'unpushed'
  accept_done ship no-mistakes "$wt" "$repo" 'working: still implementing' \
    || fail "working: line was gated"
  accept_done ship no-mistakes "$wt" "$repo" 'blocked: waiting on a credential' \
    || fail "blocked: line was gated"
  pass "non-done lines are not gated"
}

# Issue 3608: a legacy `# Task` body's provenance marker must be read the way
# bin/fm-brief-heading-lib.sh reads headings - outside fenced blocks and never
# from an indented example - or a fenced `Captain:` sample becomes the ship
# contract's intent while the real ask is dropped.
test_fenced_and_indented_captain_lines_are_not_intent() {
  local home id meta out status words
  home="$TMP_ROOT/fenced-home"
  mkdir -p "$home/state" "$home/data"
  words=$(fm_brief_marked_captain_words 'Investigate the promotion gate.

```markdown
Captain: This fenced example must not become intent.
[captain] Neither must this one.
```

~~~
Captain: Nor this tilde-fenced one.
~~~

    Captain: An indented example is not the ask either.
	[captain] Nor a tab-indented one.
Keep this Firstmate constraint out of captain intent.')
  assert_equals "" "$words" "fenced or indented Captain lines were extracted as authorized intent"

  words=$(fm_brief_marked_captain_words '```
Captain: fenced example
```
  [captain] Preserve the real ask after the fence closes.
````
Captain: a longer fence that a shorter closer must not end
```
Captain: still fenced
````')
  assert_equals "Preserve the real ask after the fence closes." "$words" \
    "the marker after a closed fence, or inside a longer fence, was misread"

  # shellcheck disable=SC2016 # The invalid fence needs literal backticks.
  words=$(fm_brief_marked_captain_words '```echo `date`
[captain] Preserve the ask after the invalid opener.')
  assert_equals "Preserve the ask after the invalid opener." "$words" \
    "an invalid backtick opener hid authorized intent"

  id=promote-fenced-captain
  meta="$home/state/$id.meta"
  printf 'window=fm-%s\nkind=scout\nworktree=/tmp/wt\n' "$id" > "$meta"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<'EOF'
# Task
Investigate the promotion gate.

```markdown
Captain: This fenced example must not become intent.
```

    Captain: An indented example is not the ask either.

# Setup
This is a SCOUT task: the deliverable is a written report, not a PR.
EOF
  out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-promote.sh" "$id" --mode direct-PR --yolo off 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "promotion whose only Captain lines are fenced or indented examples should fail"
  assert_contains "$out" "has no provenance-marked Captain's intent" \
    "fenced-example promotion did not refuse like an unmarked legacy brief"
  assert_absent "$home/data/$id/ship-instructions.md" \
    "fenced-example promotion published a fenced sample as captain intent"
  assert_grep 'kind=scout' "$meta" "fenced-example promotion changed the task record"
  pass "fenced and indented Captain lines are not authorized intent"
}

# The draft check the DoD hands a worker must be the gh path that rule 3 of
# every ship brief requires for GitHub operations, with structured draft evidence.
test_pr_based_dod_draft_check_uses_native_gh() {
  local mode out
  for mode in direct-PR no-mistakes; do
    out="$TMP_ROOT/dod-$mode.md"
    fm_dod_block "$mode" dod-draft-task > "$out"
    assert_no_grep 'gh-axi' "$out" "$mode: DoD must not document a wrapper draft check"
    # shellcheck disable=SC2016  # single quotes are deliberate: the backticks must stay literal
    assert_grep 'confirm it is not a draft (`gh pr view <url> --json url,isDraft` must return the reported PR URL and boolean `isDraft: false`' "$out" \
      "$mode: DoD must read the draft state through gh"
  done
  pass "PR-based DoD draft check uses gh"
}

# A scout spawned on a named base keeps that base through promotion: the ship
# instructions start from it and the PR targets it; local-only cannot carry it.
test_promotion_keeps_the_recorded_base_branch() {
  local home id meta out status mode
  home="$TMP_ROOT/promote-base-home"
  for mode in direct-PR local-only; do
    id="promote-base-$mode"
    meta="$home/state/$id.meta"
    mkdir -p "$home/state" "$home/data/$id"
    printf 'window=fm-%s\nkind=scout\nworktree=/tmp/wt\nbase_branch=feature/hub\n' "$id" > "$meta"
    cat > "$home/data/$id/brief.md" <<'EOF'
# Task
## Captain's intent
Fix the hub bug.

## Firstmate spec
Reproduce it first.

# Setup
You are in a disposable git worktree of proj, at a detached HEAD on a clean copy of its base branch.
Base branch: feature/hub
EOF
    out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-promote.sh" "$id" --mode "$mode" --yolo off 2>&1)
    status=$?
    if [ "$mode" = direct-PR ]; then
      expect_code 0 "$status" "promoting a scout with a recorded base should succeed"$'\n'"$out"
      # shellcheck disable=SC2016  # literal backticks in rendered prose must stay unexpanded
      assert_grep 'Return to a clean copy of the base branch `feature/hub`' "$home/data/$id/ship-instructions.md" \
        "promotion did not start the ship from the recorded base"
      # shellcheck disable=SC2016
      assert_grep 'against the base branch `feature/hub`' "$home/data/$id/ship-instructions.md" \
        "promotion did not target the PR at the recorded base"
      assert_grep 'base_branch=feature/hub' "$meta" "promotion dropped the recorded base"
    else
      [ "$status" -ne 0 ] || fail "promoting a based scout to local-only should be refused"
      assert_contains "$out" "mode=local-only" "the local-only promotion refusal did not explain itself"
      assert_grep 'kind=scout' "$meta" "a refused promotion changed the task record"
    fi
  done
  pass "promotion keeps a scout's recorded base branch and refuses local-only for it"
}

test_scout_done_is_not_gated
test_unpushed_ship_done_is_refused
test_no_mistakes_prevalidation_done_is_not_gated
test_remote_containing_named_head_is_accepted
test_moved_branch_without_named_head_is_refused
test_free_text_sha_is_not_the_named_head
test_recorded_merged_pr_is_landed_after_prune
test_merge_marker_binds_to_the_named_pr
test_forge_recorded_head_is_accepted_without_local_object
test_direct_pr_recorded_head_does_not_cover_unpushed_commit
test_ci_ready_variants_are_gated
test_keyed_and_spaced_done_lines_are_gated
test_local_only_linked_branch_is_accepted
test_local_only_detached_head_is_refused
test_standalone_local_only_needs_project_ref
test_non_done_lines_are_not_gated
test_fenced_and_indented_captain_lines_are_not_intent
test_pr_based_dod_draft_check_uses_native_gh
test_promotion_keeps_the_recorded_base_branch

# The launch role is the generated text a worker receives. For a task on
# Firstmate itself it must keep the skill name, so a session that registers the
# skill loads it by name, and must name the skill file as the fallback for a
# session where the name does not resolve.
test_worker_role_names_skill_and_fallback_file() {
  local role_file path
  role_file="$TMP_ROOT/worker-role.txt"
  path="$ROOT/.agents/skills/firstmate-coding-guidelines/SKILL.md"
  [ -f "$path" ] || fail "Firstmate skill file is missing at $path"
  fm_brief_worker_role "$TMP_ROOT/state" upstream-4751 claude "$ROOT" >"$role_file"
  assert_grep "\`CONTRIBUTING.md\` and \`firstmate-coding-guidelines\` for Firstmate changes" "$role_file" \
    "worker role did not name the skill"
  assert_grep "If the \`firstmate-coding-guidelines\` skill name does not resolve in this session, read \`$path\` instead." "$role_file" \
    "worker role did not name the skill file as the fallback"
  assert_no_grep "Skill tool cannot resolve" "$role_file" \
    "worker role claims the Skill tool never resolves the skill"
  pass "worker role names the skill and its fallback skill file"
}

test_worker_role_names_skill_and_fallback_file

test_worker_role_omits_firstmate_guidance_for_other_projects() {
  local role
  role=$(fm_brief_worker_role "$TMP_ROOT/state" other-project claude)
  assert_not_contains "$role" 'firstmate-coding-guidelines' "another project's worker role names an unavailable skill"
  assert_not_contains "$role" 'CONTRIBUTING.md' "another project's worker role names Firstmate's contributor guide"
  assert_not_contains "$role" 'AGENTS.md' "another project's worker role describes Firstmate's AGENTS.md"
  assert_contains "$role" 'Project instructions still govern the work wherever they do not conflict with this worker identity.' \
    "another project's worker role lost project guidance"
  pass "worker role omits Firstmate-only guidance for other projects"
}

test_worker_role_omits_firstmate_guidance_for_other_projects

test_worker_role_requires_full_sources_and_conflict_escalation() {
  local role
  role=$(fm_brief_worker_role "$TMP_ROOT/state" source-rule claude "$ROOT")
  assert_contains "$role" 'Before implementing, read every report or design document cited by the task instructions in full, even when a section is quoted here.' \
    'worker contract permits coding from a summary or excerpt alone'
  assert_contains "$role" "Its requirements are authoritative over the instructions' summary" \
    'worker contract lost source authority'
  # shellcheck disable=SC2016 # Assert the literal protocol name in emitted instructions.
  assert_contains "$role" 'if they conflict, stop and raise `needs-decision` through the task' \
    'worker contract does not stop for a source conflict'
  pass 'worker launch contract requires full source reading and escalation of conflicts'
}

test_worker_role_requires_full_sources_and_conflict_escalation

test_worker_role_context_rotation_notice() {
  local role notice ready harness config="$TMP_ROOT/rotation-config"
  mkdir -p "$config"
  for harness in claude codex agy; do
    role=$(FM_CONFIG_OVERRIDE="$config" fm_brief_worker_role "$TMP_ROOT/state" context-rule "$harness" "$ROOT")
    assert_not_contains "$role" 'context rotation' "$harness was asked for context reports while its rotation is off"
  done
  role=$(FM_CONFIG_OVERRIDE="$config" fm_brief_worker_role "$TMP_ROOT/state" context-rule omp "$ROOT")
  # shellcheck disable=SC2016 # Match the literal Markdown backticks in the notice.
  notice=$(printf '%s\n' "$role" | sed -n 's/.*append one `\(working .*\)` status line when it first reaches 65% or more.*/\1/p')
  [ -n "$notice" ] || fail 'worker contract does not ask for one context notice at 65%'
  notice=${notice//<epoch>/1740000000}
  [ "$(status_context_rotation_event "${notice//<N>/65}")" = 'at 65' ] \
    || fail 'the emitted notice format must reach the automatic handoff'
  ! status_is_captain_relevant "${notice//<N>/65}" || fail 'the emitted notice must not wake firstmate by itself'
  # shellcheck disable=SC2016 # Match the literal Markdown backticks in the handoff.
  ready=$(printf '%s\n' "$role" | sed -n 's/.*append `\(working [^`]*\)` and end your turn\..*/\1/p')
  [ "$(status_context_rotation_event "${ready//<epoch>/1740000001}")" = ready ] \
    || fail 'the emitted handoff format must reach the automatic handoff'
  ! status_is_captain_relevant "${ready//<epoch>/1740000001}" || fail 'the emitted handoff must not wake firstmate by itself'
  pass 'worker role emits the context notice, in the format the automatic handoff reads, only when rotation is on'
}

test_worker_role_context_rotation_notice

test_pipeline_recovery_is_runtime_neutral() {
  local output recovery text dir="$TMP_ROOT/recovery"
  output=$(CONFIG="$TMP_ROOT/none" DATA="$TMP_ROOT/data" fm_dod_block no-mistakes drive-task fm/drive-task) \
    || fail "no-mistakes DOD failed to render"
  for text in \
    "Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry." \
    "Make every drive call as your \`# Pipeline drive calls\` instructions say." \
    "read \`$TMP_ROOT/data/drive-task/pipeline-recovery.md\`" \
    "When the decision comes back, feed it to the gate with \`no-mistakes axi respond\`"; do
    assert_contains "$output" "$text" "pipeline contract lost: $text"
  done
  mkdir -p "$dir"
  fm_nm_write_recovery "$dir" drive-task || fail "the recovery instructions were not written"
  recovery=$(cat "$dir/pipeline-recovery.md")
  # A status poll never shows a green PR while CI monitors for merge, so the
  # drive call's own return is the green signal (2026-09-22, PR #5317).
  for text in \
    "Only a drive call's return reports the green PR: \`no-mistakes axi status\` never reports \`checks-passed\` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome." \
    "and before you append \`blocked:\` about the pipeline, run \`no-mistakes daemon status\` and \`no-mistakes axi status\` once each." \
    "append \`blocked [at=<epoch>]: {the daemon error}\` and stop, even when the run record still says running or fixing." \
    "A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure." \
    "Otherwise apply the CI-only handoff below when it qualifies; if it does not, reattach at once by re-running \`no-mistakes axi run\` without flags, and never resend the same \`respond\`" \
    "once checks are green it returns \`checks-passed\` immediately" \
    "If arming refuses before registration or confirms retirement, keep driving and report the refusal. On any other failure, including a timeout or an existing or uncertain registration, stop driving and report the ownership issue to firstmate. Never claim an unconfirmed handoff."; do
    assert_contains "$recovery" "$text" "pipeline recovery lost: $text"
    assert_not_contains "$output" "$text" "the Definition of done repeats recovery text: $text"
  done
  output="$output$recovery"
  for text in 'Claude Code' run_in_background 'foreground drive' 'background the drive'; do
    assert_not_contains "$output" "$text" "pipeline contract names a runtime: $text"
  done
  pass "the pipeline Definition of done points at its recovery file and defers the drive to the launch"
}

# shellcheck disable=SC2016 # Literal Markdown backticks.
test_wait_and_drive_text_match_the_runtime() {
  local flag config harness wait drive foreign
  for flag in absent present; do
    config="$TMP_ROOT/runtime-wait-$flag/config"
    mkdir -p "$config"
    [ "$flag" = absent ] || : > "$config/wait-no-turns"
    for harness in claude claude-latest codex pi omp agy; do
      wait=$(CONFIG="$config" fm_worker_wait_block "$harness") || fail "$harness: wait text failed"
      drive=$(CONFIG="$config" fm_worker_drive_block "$harness") || fail "$harness: drive text failed"
      assert_contains "$wait" 'For a non-pipeline job' "$harness: general wait instructions include pipeline calls"
      assert_contains "$wait" 'stop the service and verify its resources are released' "$harness: lost service cleanup"
      if [ "$flag" = present ]; then
        assert_contains "$wait" 'end your turn at once and check nothing' "$harness: a decision wait must end the turn"
        # shellcheck disable=SC2016 # Match literal Markdown backticks.
        assert_contains "$wait" '`gh pr checks <pr> --watch` or `until <condition>; do sleep 30; done`' "$harness: lost external waits"
        assert_contains "$wait" 'Never spend turns on `sleep`' "$harness: lost the sleep-poll ban"
        assert_contains "$wait" 'Do not poll or list the inbox while waiting' "$harness: lost the inbox-poll ban"
      else
        assert_not_contains "$wait" 'end your turn at once' "$harness: the absent flag added no-turn waiting"
        assert_not_contains "$wait" 'Do not poll or list the inbox' "$harness: the absent flag added the inbox line"
      fi
      case "$harness" in
        claude*)
          assert_contains "$wait" "use the Bash tool's \`run_in_background\`, declare the wait, and end your turn for the exit wake" "$harness: lost its native wait"
          assert_contains "$wait" 'up to 600000 ms' "$harness: lost its foreground ceiling"
          assert_contains "$wait" "background a separate readiness check and end your turn for the check's exit wake" "$harness: lost its readiness wake"
          assert_contains "$drive" "(\`no-mistakes axi run\` or \`no-mistakes axi respond\`) with the Bash tool's \`run_in_background\`, including reattachment calls" "$harness: lost its native drive"
          assert_contains "$drive" 'Do not poll the background task, re-issue a blocking wait, or start another drive while it runs.' "$harness: may disturb its drive"
          foreign='write_stdin|2700 seconds|at most 10 minutes|one blocking tool call|foreground drive|Always background' ;;
        *)
          assert_contains "$wait" 'use one blocking call at the longest timeout allowed' "$harness: lost its blocking wait"
          assert_contains "$wait" 'If that wait times out, repeat it at once without text, a status append, or a check' "$harness: lost scoped silent retries"
          if [ "$flag" = present ]; then
            assert_contains "$drive" 'Use one foreground drive call at a time.' "$harness: lost its foreground drive"
          else
            assert_contains "$drive" 'Always background the drive call, including reattachments' "$harness: lost its background drive"
          fi
          case "$harness" in
            codex) foreign='run_in_background|2700 seconds|600000|at most 10 minutes'
              assert_contains "$wait" 'polls of up to 300000 ms' "codex: lost its ceiling" ;;
            pi) foreign='run_in_background|write_stdin|600000|at most 10 minutes'
              assert_contains "$wait" 'at most 2700 seconds' "pi: lost its ceiling" ;;
            *) foreign='run_in_background|write_stdin|600000|2700 seconds'
              assert_contains "$wait" 'at most 10 minutes' "$harness: lost the default ceiling" ;;
          esac ;;
      esac
      ! printf '%s\n%s\n' "$wait" "$drive" | grep -qE "$foreign" \
        || fail "$flag $harness: received another runtime's wait text"
    done
  done
  pass "each runtime receives only its own wait and pipeline drive procedure"
}

# The no-mistakes custody check against `axi status` as v1.108.0 renders a
# terminal run. FM_TEST_NM_* shape the stubbed answer.
custody_case() {  # <name> -> sets CUSTODY_WT, puts a stub no-mistakes first on PATH
  local repo="$TMP_ROOT/$1-repo" fake="$TMP_ROOT/$1-fake"
  CUSTODY_WT="$TMP_ROOT/$1-wt"
  fm_git_worktree "$repo" "$CUSTODY_WT" "fm/$1"
  git -C "$CUSTODY_WT" commit -q --allow-empty -m 'validated work'
  mkdir -p "$fake"
  cat > "$fake/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "$*" = axi ]; then printf 'repo: %s\n' "$PWD"; exit 0; fi
[ "$*" = 'axi status' ] || exit 2
head=$(git rev-parse HEAD)
printf 'run:\n  id: "01RUN"\n  branch: %s\n  status: %s\n  head_sha: %s\n' \
  "$(git symbolic-ref --short HEAD)" "$FM_TEST_NM_STATUS" "$head"
printf '  pr: "https://github.com/o/r/pull/1"\nbranch_sync:\n  state: %s\n' "${FM_TEST_NM_SYNC_STATE:-synchronized}"
printf '  pipeline:\n    run: "01RUN"\n    status: %s\n    current_head: %s\n' "$FM_TEST_NM_STATUS" "$head"
[ -z "${FM_TEST_NM_NEXT_ACTION:-}" ] \
  || printf '  next_action:\n    code: %s\n    command: no-mistakes axi sync --recover\n' "$FM_TEST_NM_NEXT_ACTION"
printf 'outcome: %s\n' "$FM_TEST_NM_OUTCOME"
SH
  chmod +x "$fake/no-mistakes"
  CUSTODY_PATH="$fake:$PATH"
}

custody_returned() {  # <status> <outcome> [<next-action>] [<sync-state>]
  PATH="$CUSTODY_PATH" FM_TEST_NM_STATUS=$1 FM_TEST_NM_OUTCOME=$2 FM_TEST_NM_NEXT_ACTION=${3:-} \
    FM_TEST_NM_SYNC_STATE=${4:-} fm_dod_nm_custody_returned "$CUSTODY_WT"
}

test_released_green_runs_count_as_a_pass() {
  local reason rc pair
  custody_case custody-pass
  for pair in completed:passed checks_passed:checks-passed checks_passed:passed-with-override handed_off:handed-off; do
    reason=$(custody_returned "${pair%%:*}" "${pair##*:}"); rc=$?
    [ "$rc" -eq 0 ] || fail "a ${pair%%:*} run with outcome ${pair##*:} was refused: $reason"
  done
  for pair in failed:failed cancelled:cancelled ci_monitor_interrupted:ci-monitor-interrupted; do
    reason=$(custody_returned "${pair%%:*}" "${pair##*:}"); rc=$?
    [ "$rc" -eq 1 ] || fail "a ${pair%%:*} run was accepted as validated"
    assert_contains "$reason" "outcome ${pair##*:}, not a pass" "${pair%%:*} refusal did not name the outcome"
  done
  pass "checks-passed and handed-off outcomes validate published work; failed and cancelled never do"
}

test_remote_rewrite_recovery_is_refused() {
  local reason rc pair
  custody_case custody-rewritten
  for pair in completed:passed checks_passed:checks-passed handed_off:handed-off; do
    reason=$(custody_returned "${pair%%:*}" "${pair##*:}" recover_remote_rewritten remote_rewritten); rc=$?
    [ "$rc" -eq 1 ] || fail "a ${pair%%:*} run awaiting recover_remote_rewritten was accepted"
    assert_contains "$reason" "recover_remote_rewritten" "the rewrite refusal did not name its next action"
    assert_contains "$reason" "rewritten outside the no-mistakes run" "the rewrite refusal did not say what happened"
    reason=$(custody_returned "${pair%%:*}" "${pair##*:}" recover_custody pipeline_owned); rc=$?
    [ "$rc" -eq 1 ] || fail "a ${pair%%:*} run awaiting recover_custody was accepted"
    assert_contains "$reason" "still holds this copy's branch" "the custody refusal changed"
  done
  pass "a push target rewritten outside the run refuses even when this copy carries the run's tree"
}

test_rewritten_target_blocks_published_done() {
  local state meta reason proof mode line='done: PR https://github.com/o/r/pull/1 checks green'
  custody_case rewritten-done
  state="$TMP_ROOT/rewritten-state"
  mkdir -p "$state"
  meta="$state/task.meta"
  local PATH=$CUSTODY_PATH
  local -x FM_TEST_NM_STATUS=handed_off FM_TEST_NM_OUTCOME=handed-off
  for proof in recorded reachable; do
    if [ "$proof" = recorded ]; then
      printf 'pr=https://github.com/o/r/pull/1\npr_head=%s\n' "$(git -C "$CUSTODY_WT" rev-parse HEAD)" > "$meta"
    else
      rm "$meta"
      git -C "$CUSTODY_WT" update-ref refs/remotes/origin/task HEAD
    fi
    for mode in no-mistakes ''; do
      accept_done ship "$mode" "$CUSTODY_WT" "" "$line" "$state" task "$meta" \
        || fail "a synchronized handed-off run with a $proof head was refused"
      if reason=$(FM_TEST_NM_NEXT_ACTION=recover_remote_rewritten FM_TEST_NM_SYNC_STATE=remote_rewritten \
        accept_done ship "$mode" "$CUSTODY_WT" "" "$line" "$state" task "$meta"); then
        fail "a $proof head bypassed remote rewrite recovery"
      fi
      assert_contains "$reason" recover_remote_rewritten "the $proof refusal must name the recovery action"
    done
  done
  pass "neither a recorded PR nor a reachable commit validates a rewritten push target"
}

test_pipeline_recovery_is_runtime_neutral
test_wait_and_drive_text_match_the_runtime
test_released_green_runs_count_as_a_pass
test_remote_rewrite_recovery_is_refused
test_rewritten_target_blocks_published_done

echo "all fm-dod-lib tests passed"
