#!/usr/bin/env bash
# Native git worktree copies are the only task copies. A record without
# allocator=git was written by the removed Treehouse pool and refuses before any
# lock or cleanup step (fm_git_worktree_legacy_refusal). Native copies always face
# bin/fm-git-worktree-lib.sh's exact ownership and clean/untracked gates;
# PR ships use this script's existing landed-work proof; scouts use the native
# library's source/base proof; local-only ships use teardown_native_local_landed
# (unchanged base, local ancestry, or identical patch ids in local history,
# also for legacy origin-recorded reservations). --force is refused: native
# copies are never force-discarded.
# A live/unverified owner remaining after the one-pass stop below refuses.
# `--preserve-untracked <relative-path>` (repeatable, native copies only) is the
# guarded next action when that clean gate refuses solely
# for task-owned leftovers the caller inspected. After the endpoint,
# landed-work and process-free proofs pass, fm_git_worktree_preserve discards
# recognised generated output and moves the remaining named paths to
# data/<id>/preserved-artifacts/ within its size budget. Oversize requests
# refuse before moving or discarding leftovers and list the largest paths.
# The ordinary clean gate then runs unchanged.
# A refusal or interruption leaves the copy, task records and journal in place.
# Preservation resumes idempotently on retry. Omit explicit names for any
# generated paths already discarded by an interrupted run.
# Journaled paths re-enter custody verification even when already moved and
# the copy is otherwise clean; no new --preserve-untracked arguments are needed.
# Teardown automatically names recognised generated roots when all other
# leftover roots are explicitly covered. All roots still require the
# retirement proofs below.
# A work refusal can close an exact, proven childless local endpoint if the
# copy and task scratch have no other processes; the refusal still retains
# the copy, branch and every task record.
# A finished local native scout with a report and verified decision inventory
# may retire tracked scratch only at its recorded base. After endpoint and
# process checks, teardown saves staged and unstaged binary-capable patches
# under data/<id>/scratch/teardown.* before reversing either in the copy.
# Recognised generated output is discarded afterwards through the ordinary
# leftover gate; other leftovers must be named with --preserve-untracked.
# Unmerged paths refuse.
# One-pass stop: a native ship or scout whose current status reads done, with
# no open decision, is first stopped through bin/fm-control.sh exit (which
# preserves the endpoint, copy, and every uncommitted change) before teardown
# takes its locks; if a live/unverified endpoint remains, teardown refuses
# and names any stop failure. Unfinished tasks never stop a worker.
# A leftover refusal summarizes by root and prints the exact preserve command
# (native_leftover_next_action); a named directory holding tracked content
# stands for the leftover roots beneath it.
# Only the recorded idle endpoint is closed; remaining copy processes refuse
# removal rather than being reaped, except a task-owned browser MCP server
# (stop_owned_browser_mcp). Git removal uses no force and keeps branch
# refs. An interrupted removal with an absent, unregistered copy retires only
# its matching reservation.
# Tear down a finished task: remove its native task copy, close the recorded
# runtime endpoint,
# clear volatile state, and transition this home's backlog item for ship and
# scout tasks before reporting success (a secondmate teardown transitions none,
# since secondmates are not backlog items), then refresh/prune the project's
# clone for PR-based ship tasks.
# A Herdr endpoint whose pane is not confirmed gone after its close REFUSES
# before any record naming it is removed: those records are the only thing that
# names what survived, so reporting such a close as a completed cleanup strands
# the endpoint instead of merely leaving it behind.
# Removing state/<id>.meta and landing the backlog transition are one step, not
# two: bin/fm-backlog-transition-lib.sh owns that invariant, and both halves run
# under the task's own meta lock before this script reports success. Because the
# completion links (the PR, the report path, a local-main note) live only in the
# record being removed, the intended transition is recorded in
# state/<id>.backlog-close first, so a process killed between the halves leaves
# the next session start enough to finish it; a landed close removes that record.
# A close that fails is fatal and loud, preserves its pending-close record, and
# is retried by the next session start. The transition is skipped on a
# config/backlog-backend=manual home and in a markdown home that keeps no
# data/backlog.md; those cases print the manual follow-up. An unsupported
# adapter or unavailable native queue refuses before cleanup under the
# automatic transition gate owned by fm-backlog-transition-lib.sh.
# None of this loosens the landed-work gates below: the transition runs only on
# the paths that already proceed to remove the record.
# The close - and only the close - is replaced by native queue `reopen` with the
# deliverable recorded while the backlog item is still an open captain call
# (bin/fm-captain-hold.sh `open` owns that predicate), because the policy holds
# the very work item a question gates and cleanup must never retire the
# captain's own question.
# NOTE: this uses `open`'s silent default and depends only on its unchanged
# 0/1/2 exit-code contract. The optional `--identity` output that bin/fm-watch.sh
# asks for prints only on an exit 0 and changes nothing read here.
# The same pending-close record carries that intent as
# `mode=retain`, so an interrupted cleanup replays the retention rather than a
# close. "Cannot tell" refuses before any destructive step, and
# bin/fm-captain-hold.sh answer stays the only act that closes the call.
# Outside the explicit native retention/archive paths documented below,
# REFUSES unlanded work before removing the worktree. Work has landed when it is
# proven by the task's own merged PR and contained local work, or, when no PR
# is recorded, by equivalent content in the refreshed default branch.
# Publishing a branch to any remote does not prove landing. Native local-only
# retirement uses the proofs above.
# A recorded base_branch selects the corresponding origin branch for content
# proof when the task has no recorded PR.
# Squash merges collapse the branch's commits, so per-commit patch ids against main
# no longer match, and a pipeline rebase can leave the local worktree diverged from
# the PR head. A merged PR proves landing when its head contains the local HEAD
# or every local-side commit since their merge base has an equivalent patch in
# the PR-side history, or (no-mistakes only) pipeline_submission_published
# binds this exact HEAD as the submission whose pushed head is the merged
# PR head. Published local commits participate in this proof too:
# excluding them could discard unique work merely because it reached a remote.
# Path-set coverage alone cannot prove that edits to those paths landed.
# Without a recorded PR, the content-in-default proof remains available below.
# Anything else refuses.
# The PR itself is resolved from the task's recorded pr= when present, or - when
# no pr= was ever recorded (e.g. a yolo-authorized merge on a repo with no PR CI,
# where the usual "checks green" fm-pr-check.sh trigger never fires) - through
# native gh in the worktree's repository context. Discovery requests up to two
# PRs across all states with --json number,url,headRefName and accepts exactly
# one result with the matching branch and a valid PR URL matching its number.
# Empty, ambiguous, malformed, incomplete, or failed reads prove neither absence
# nor landing. The discovered URL is then checked for merged state and head
# containment, fetching refs/pull/<n>/head when the branch itself was deleted.
# A missing pr= alone does not refuse landed work: inconclusive discovery may
# still use the independent content proof below.
# A failed lookup for a recorded PR refuses. Only an unrecorded PR may use
# the content fallback, which also refuses when inconclusive.
# Uncommitted changes are never landed; leftover summaries follow
# native_leftover_next_action.
# local-only projects additionally accept work merged into the local default
# branch (firstmate performs that merge after configured approval) as a fallback
# for the common case where there is no remote at all.
# Scout tasks (kind=scout in meta) carve out of that check: their worktree is
# declared scratch and the report at data/<task-id>/report.md is the work
# product. Teardown proceeds only once the report exists and the shared
# unresolved-decision completion gate verifies its captain-held inventory.
# Native scouts retain the native gates above in addition to the report gate.
# Before destructive cleanup, teardown validates task check artifacts as
# ordinary single-link files on the state device. It refuses and preserves
# task state when that proof fails; otherwise it removes the task's check,
# trust record, PR sidecar, and publication record with the rest of the
# volatile state.
# That volatile state includes the watcher's per-task .seen-* signature for
# the task's turn-ended file, minted by bin/fm-wake-lib.sh (the .seen-*
# signature for its status file and its .hb-surfaced- heartbeat marker are
# already retired by status_retire_presentation_task) - and, once the
# recorded pane is proven gone, an orphaned Herdr presentation journal: a
# binding of exactly that pane, or a version 1 attempt whose
# token-bearing projected workspace is itself confirmed gone, names nothing the
# session-start sweep could still close, while a journal bound to any other pane
# - or a version 1 attempt whose workspace is still present or unreadable - may
# name a live quarantined space and is retained for that sweep.
# data/<id>/ is deliberately left in place: a successor spawn reads brief.md
# from it.
# The recorded endpoint's exact task identity and the record's spawn incarnation
# are validated separately
# before cleanup. Its current working directory is only incidental process
# state: the same worker remains the owner after changing directory, so cwd can
# never veto teardown of that exact recorded endpoint.
# Native removal holds the project-copy lock in the local root Firstmate home's
# state directory, as resolved by bin/fm-wake-lib.sh's fm_project_copy_lock_path;
# fresh spawns for that project hold the same lock from before allocation
# through metadata publication.
# A Herdr presentation journal never authorizes cleanup. Teardown still closes
# only the exact task pane from ordinary endpoint metadata and never calls
# `workspace close`. It retires the non-authoritative journal only when a
# read-only token correlation agrees with that endpoint and pane closure is
# confirmed. Otherwise the journal stays quarantined for manual inspection.
# Projected closes share the presentation-order lock, refuse to close the
# captain's active tab, and restore the exact response-derived pre-close tab
# if Herdr's last-pane cleanup focuses an unrelated neighboring workspace.
# A persistent secondmate record (kind=secondmate) is refused; its private
# home, records and endpoint are preserved.
# Usage: fm-teardown.sh <task-id> [--force] [--legacy-record]
#                         [--landed-pr <URL> --landed-head <SHA>]
#   --landed-pr and --landed-head explicitly supply sibling publication proof
#   for a local-only producer. The canonical GitHub URL must match origin,
#   the forge must return that exact merged PR/head and the expected base,
#   its merge commit must be in the refreshed origin base, and its head must
#   contain this copy's HEAD. No patch equivalence is accepted on this path.
#   This does not change mode/pr metadata, merge local divergence, waive any
#   dirt/owner gate. The backlog note names this delivery.
#   --retain-branch (native ships only, never with sibling proof)
#   retires a clean copy whose HEAD is contained in its recorded branch= ref,
#   after the captain decided that work stays on its branch unlanded. It pins
#   refs/firstmate/retained-work/<id>, deletes no ref, keeps every dirt/owner
#   gate, and the backlog note names the retained refs instead of a landing.
#   --archive-scout-head (finished local native scouts with a report only)
#   saves a moved HEAD as a verified bundle under data/<id>/ and detaches
#   the clean copy at its recorded base before ordinary retirement.
#   Name unclassified leftovers with --preserve-untracked as usual.
#   It never combines with --force, --retain-branch or sibling proof.
#   --force is refused for every native task copy, which is every task copy:
#   teardown never force-discards a copy.
#   --legacy-record accepts a task record that predates the spawn_gen field:
#   teardown then proceeds only when the recorded endpoint is confirmed dead or
#   agent-less (bin/fm-backend.sh's recovery-grade classifier), and the
#   worktree still passes the ordinary landed-work checks. The
#   accepted legacy incarnation is stamped into the record before its close is
#   recorded and named in the teardown line; the flag never relaxes the
#   unlanded-work refusal. A legacy- stamp
#   an abandoned attempt left behind never counts as a published incarnation:
#   the record still reads as a legacy record, so a recorded endpoint runs the
#   endpoint gate again and the retry still needs --legacy-record.
#
# Stale worktree git lock recovery (teardown-lock-race): when the safety
# inspection cannot run because a git index lock is present, teardown waits
# FM_STALE_WORKTREE_LOCK_RETRY_WAIT_SECS (default 1s), then clears the lock only
# when bin/fm-lock-lib.sh's fm_lock_is_provably_stale proves it stale (worktree
# dir as companion, FM_STALE_WORKTREE_LOCK_AGE_SECS default 30s), and re-runs the
# safety checks. A lock that is not provably stale is left untouched and refuses.
# When config/pipeline-spend opts this home in, a ship
# task whose local copy this teardown owns has its no-mistakes pipeline spend
# recorded by bin/fm-pipeline-spend.sh, which owns the attribution and the
# ledger. It runs before the task branch it attributes runs by is deleted and
# before state/<id>.meta is removed, and is best effort: a failure warns and
# never blocks cleanup.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
# A missing `.` target is not a teardown result. Stock Bash 3.2 can abort it
# into an EXIT trap whose status is 0, and a newer Bash can print the
# diagnostic and continue into cleanup. Refuse by name before sourcing.
teardown_require_source() {  # <path>
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then
    echo "error: teardown refused: required source $(basename "$1") is missing or unreadable; nothing was changed" >&2
    exit 1
  fi
}

teardown_require_backend_prerequisites() {  # <backend> <task-id>
  local backend=$1 task_id=$2
  if ! fm_backend_source "$backend"; then
    echo "error: teardown refused: required $backend source is missing or unreadable for $task_id; nothing was changed" >&2
    return 1
  fi
}
for _teardown_source in \
  fm-tasks-axi-lib.sh \
  fm-backlog-transition-lib.sh \
  fm-timeout-lib.sh \
  fm-backend.sh \
  fm-git-worktree-lib.sh \
  fm-control-lib.sh \
  fm-lock-lib.sh \
  fm-classify-lib.sh \
  fm-gate-refuse-lib.sh \
  fm-pr-lib.sh \
  fm-env-lib.sh \
  fm-operational-input.sh \
  fm-marker-lib.sh \
  fm-composer-lib.sh \
  fm-nm-run-lib.sh \
  fm-wake-lib.sh \
  fm-path-lib.sh
do
  teardown_require_source "$SCRIPT_DIR/$_teardown_source"
done
unset _teardown_source
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-git-worktree-lib.sh
. "$SCRIPT_DIR/fm-git-worktree-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-lock-lib.sh
. "$SCRIPT_DIR/fm-lock-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-gate-refuse-lib.sh
. "$SCRIPT_DIR/fm-gate-refuse-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-nm-run-lib.sh
. "$SCRIPT_DIR/fm-nm-run-lib.sh"
if [ "$#" -lt 1 ] || ! fm_task_id_path_safe "$1"; then
  echo "error: invalid teardown request" >&2
  exit 2
fi
ID=$1
FORCE=
LEGACY_RECORD_GIVEN=0
PRESERVE_PATHS=()
SIBLING_PR=
SIBLING_HEAD=
RETAIN_BRANCH=0
ARCHIVE_SCOUT_HEAD=0
RETAINED_HEAD=
shift
while [ "$#" -gt 0 ]; do
  case "$1" in
    --force) FORCE=--force ;;
    --legacy-record) LEGACY_RECORD_GIVEN=1 ;;
    --preserve-untracked)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "error: invalid teardown request" >&2; exit 2; }
      PRESERVE_PATHS+=("$2")
      shift
      ;;
    --landed-pr) SIBLING_PR=${2:?missing PR URL}; shift ;;
    --landed-head) SIBLING_HEAD=${2:?missing PR head}; shift ;;
    --retain-branch) RETAIN_BRANCH=1 ;;
    --archive-scout-head) ARCHIVE_SCOUT_HEAD=1 ;;
    *)
      echo "error: invalid teardown request" >&2
      exit 2
      ;;
  esac
  shift
done
if [ "${#PRESERVE_PATHS[@]}" -gt 0 ] && [ "$FORCE" = --force ]; then
  echo "error: --preserve-untracked never combines with --force" >&2
  exit 2
fi
if [ -n "$SIBLING_PR$SIBLING_HEAD" ]; then
  fm_pr_url_parse "$SIBLING_PR" && fm_pr_head_valid "$SIBLING_HEAD" && [ -z "$FORCE" ] || {
    echo 'REFUSED: sibling landing requires a canonical PR URL and exact head, without force' >&2; exit 1;
  }
fi
if [ "$RETAIN_BRANCH" = 1 ] && [ -n "$FORCE$SIBLING_PR$SIBLING_HEAD" ]; then
  echo 'REFUSED: --retain-branch never combines with --force or sibling landing proof' >&2; exit 1
fi
if [ "$ARCHIVE_SCOUT_HEAD" = 1 ] && { [ "$RETAIN_BRANCH" = 1 ] || [ -n "$FORCE$SIBLING_PR$SIBLING_HEAD" ]; }; then
  echo 'REFUSED: --archive-scout-head never combines with --force, --retain-branch or sibling landing proof' >&2; exit 1
fi
fm_backlog_directory_present "$STATE" "state directory" || {
  echo "error: teardown refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# One-pass stop (see the header). It runs before the control and metadata locks
# below, which bin/fm-control.sh takes itself.
TEARDOWN_STOP_NOTE=
teardown_stop_finished_native_worker() {
  local meta="$STATE/$ID.meta" allocator kind current out
  [ -z "$FORCE" ] || return 0
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 0
  allocator=$(fm_git_worktree_meta_allocator "$meta" "$STATE/$ID.git-worktree" 2>/dev/null) || return 0
  [ "$allocator" = git ] || return 0
  kind=$(fm_meta_get "$meta" kind)
  case "${kind:-ship}" in ship|scout) ;; *) return 0 ;; esac
  if [ "$ARCHIVE_SCOUT_HEAD" = 1 ]; then
    [ "$kind" = scout ] &&
      [ -s "$DATA/$ID/report.md" ] && [ ! -L "$DATA/$ID/report.md" ] || return 0
  fi
  current=$(status_current_line "$STATE/$ID.status" "${kind:-ship}")
  [ "$(status_line_verb "$current")" = "done" ] || return 0
  # Task control inherits any caller-supplied relocation and defaults to the
  # same stock state directory. An injected override would block marked labs.
  if out=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-control.sh" "$ID" exit 2>&1); then
    printf 'teardown: finished worker stopped through task control: %s\n' "${out##*$'\n'}" >&2
  else
    TEARDOWN_STOP_NOTE=${out##*$'\n'}
  fi
}
teardown_stop_finished_native_worker

META="$STATE/$ID.meta"
if [ -f "$META" ] && [ ! -L "$META" ] && [ "$(fm_meta_get "$META" kind)" = secondmate ]; then
  echo "REFUSED: persistent secondmate teardown is unsupported; its private home, records and endpoint are preserved" >&2
  exit 1
fi
PROJECT_COPY_LOCK=
PROJECT_COPY_LOCK_HELD=0
if [ -f "$META" ] && [ ! -L "$META" ]; then
  TEARDOWN_LOCK_ALLOCATOR=$(fm_git_worktree_meta_allocator "$META" "$STATE/$ID.git-worktree") || exit 1
  if [ "$TEARDOWN_LOCK_ALLOCATOR" != git ]; then
    fm_git_worktree_legacy_refusal "$ID" || true
    exit 1
  fi
  TEARDOWN_LOCK_PROJECT=$(fm_meta_get "$META" project)
  PROJECT_COPY_LOCK=$(fm_project_copy_lock_path "$TEARDOWN_LOCK_PROJECT") || {
    echo "REFUSED: cannot resolve the shared project-copy lock for ${TEARDOWN_LOCK_PROJECT:-<missing>}; nothing was changed" >&2
    exit 1
  }
  fm_lock_try_acquire "$PROJECT_COPY_LOCK" || {
    echo "REFUSED: another task-copy allocation or removal is in progress for $TEARDOWN_LOCK_PROJECT; nothing was changed" >&2
    exit 1
  }
  PROJECT_COPY_LOCK_HELD=1
fi
CONTROL_LOCK="$STATE/.control-$ID.lock"
CONTROL_LOCK_HELD=0
SM_LIVENESS_LOCK=
META_LOCK=
META_LOCK_HELD=0
DESCENDANT_LOCK_PATHS=()
teardown_release_locks() {
  local status=$? i
  if declare -F teardown_release_herdr_locks >/dev/null 2>&1; then
    teardown_release_herdr_locks || true
  fi
  for ((i=${#DESCENDANT_LOCK_PATHS[@]} - 1; i >= 0; i--)); do
    fm_lock_release "${DESCENDANT_LOCK_PATHS[$i]}" || true
  done
  DESCENDANT_LOCK_PATHS=()
  if [ -n "${HANDOFF_WAKE_RETIRE_LOCK:-}" ]; then
    fm_lock_release "$HANDOFF_WAKE_RETIRE_LOCK" || true
    HANDOFF_WAKE_RETIRE_LOCK=
  fi
  if [ -n "${LOCAL_HANDOFF_LOCK:-}" ]; then
    fm_lock_release "$LOCAL_HANDOFF_LOCK" || true
    LOCAL_HANDOFF_LOCK=
  fi
  if [ -n "${LOCAL_REGISTRY_LOCK:-}" ]; then
    fm_lock_release "$LOCAL_REGISTRY_LOCK" || true
    LOCAL_REGISTRY_LOCK=
  fi
  if [ "$META_LOCK_HELD" = 1 ]; then
    fm_lock_release "$META_LOCK" || true
    META_LOCK_HELD=0
  fi
  if [ -n "${SM_LIVENESS_LOCK:-}" ]; then
    fm_lock_release "$SM_LIVENESS_LOCK" || true
    SM_LIVENESS_LOCK=
  fi
  if [ "$CONTROL_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CONTROL_LOCK" || true
    CONTROL_LOCK_HELD=0
  fi
  if [ "$PROJECT_COPY_LOCK_HELD" = 1 ]; then
    fm_lock_release "$PROJECT_COPY_LOCK" || true
    PROJECT_COPY_LOCK_HELD=0
  fi
  return "$status"
}
trap teardown_release_locks EXIT
fm_lock_try_acquire "$CONTROL_LOCK" || {
  echo "error: another lifecycle action is already running for task $ID; nothing was changed" >&2
  exit 1
}
CONTROL_LOCK_HELD=1
# Fail closed before any fleet mutation: a no-mistakes gate agent must never tear
# down a worktree (see bin/fm-gate-refuse-lib.sh).
fm_refuse_if_gate_agent
FM_LOCK_LOG_PREFIX=teardown

fm_backlog_record_present "$META" "task record" "$STATE" || {
  echo "error: teardown refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
META_LOCK=$(fm_meta_lock_path "$META") || exit 1
fm_lock_acquire_wait "$META_LOCK"
META_LOCK_HELD=1
fm_backlog_record_present "$META" "task record" "$STATE" || {
  echo "error: teardown refused after locking: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
TEARDOWN_META_KIND=$(fm_meta_get "$META" kind)
[ -n "$TEARDOWN_META_KIND" ] || TEARDOWN_META_KIND=ship
# A secondmate's endpoint-liveness episodes (bin/fm-secondmate-liveness-lib.sh)
# serialize on this lock; retirement holds it to the end so no probe or relaunch
# can act on the route mid-teardown, and its relaunch ledger and park marker are
# removed with the route instead of surviving for a reused id.

TEARDOWN_META_SPAWN_GEN=
TEARDOWN_LEGACY_PENDING=0
TEARDOWN_LEGACY_ACCEPTED=0
TEARDOWN_LEGACY_ENDPOINT=
TEARDOWN_LEGACY_RETAINED_STAMP=
TEARDOWN_LEGACY_PRESTAMP_SIZE=0
TEARDOWN_BACKLOG_APPLIES=0
TEARDOWN_BACKLOG_SKIP_REASON=
if fm_backlog_transition_applies "$CONFIG" "$DATA" "$TEARDOWN_META_KIND"; then
  TEARDOWN_BACKLOG_APPLIES=1
else
  TEARDOWN_BACKLOG_GATE_STATUS=$?
  if [ "$TEARDOWN_BACKLOG_GATE_STATUS" -eq 2 ]; then
    echo "error: task $ID cannot be torn down because its backlog data directory is inaccessible: $DATA ($FM_BACKLOG_TRANSITION_ERROR)" >&2
    exit 1
  fi
  TEARDOWN_BACKLOG_SKIP_REASON=$FM_BACKLOG_TRANSITION_SKIP
fi
if [ "$TEARDOWN_BACKLOG_APPLIES" = 1 ]; then
  if ! fm_backlog_meta_spawn_gen "$META" "$STATE"; then
    TEARDOWN_LEGACY_GEN_COUNT=$(LC_ALL=C awk -F= '$1 == "spawn_gen" { count++ } END { print count + 0 }' "$META" 2>/dev/null || printf '0\n')
    if [ "$TEARDOWN_LEGACY_GEN_COUNT" = 0 ] && [ "$LEGACY_RECORD_GIVEN" = 1 ]; then
      # A record that predates the incarnation field: acceptance is gated later,
      # once the recorded endpoint is known, so its state can be confirmed dead
      # or agent-less before any cleanup decision is made.
      TEARDOWN_LEGACY_PENDING=1
    elif [ "$TEARDOWN_LEGACY_GEN_COUNT" = 0 ]; then
      echo "error: task $ID's record has no spawn_gen that identifies one exact incarnation ($FM_BACKLOG_TRANSITION_ERROR); refusing automatic teardown - relaunch the task to publish an unambiguous incarnation, then retry teardown, or pass --legacy-record once its recorded endpoint is confirmed dead or agent-less" >&2
      exit 1
    else
      echo "error: task $ID's record has an unreadable spawn_gen that identifies one exact incarnation ($FM_BACKLOG_TRANSITION_ERROR); refusing automatic teardown - fix the record, then retry teardown" >&2
      exit 1
    fi
  else
    case "$FM_BACKLOG_META_SPAWN_GEN" in
      legacy-*)
        # Only this teardown path mints a legacy- token; a launch publishes
        # s<epoch>.<pid>.<random>. So one still on a retained record is the
        # stamp an abandoned --legacy-record attempt could not roll back, not
        # an incarnation any spawn ever published. The record is still the
        # legacy record it was, and is treated as one: the dead-or-agent-less
        # endpoint gate runs again on the retry instead of being skipped by
        # the abandoned attempt's own stamp.
        if [ "$LEGACY_RECORD_GIVEN" != 1 ]; then
          echo "error: task $ID's record carries the legacy incarnation stamp $FM_BACKLOG_META_SPAWN_GEN left by an abandoned --legacy-record teardown, not an incarnation published by a spawn; refusing automatic teardown - relaunch the task to publish an unambiguous incarnation, then retry teardown, or pass --legacy-record once its recorded endpoint is confirmed dead or agent-less" >&2
          exit 1
        fi
        TEARDOWN_LEGACY_PENDING=1
        TEARDOWN_LEGACY_RETAINED_STAMP=$FM_BACKLOG_META_SPAWN_GEN
        ;;
    esac
  fi
  [ "$TEARDOWN_LEGACY_PENDING" = 1 ] || TEARDOWN_META_SPAWN_GEN=$FM_BACKLOG_META_SPAWN_GEN
fi
# Cleanup never closes a captain call (see the header). Asked here, before any
# destructive step, so "cannot tell" can refuse while everything is intact.
TEARDOWN_BACKLOG_TRANSITION=close
if [ "$TEARDOWN_BACKLOG_APPLIES" = 1 ]; then
  TEARDOWN_CAPTAIN_OPEN_STATUS=0
  TEARDOWN_CAPTAIN_OPEN_OUT=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    FM_DATA_OVERRIDE="$DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" 2>&1) || TEARDOWN_CAPTAIN_OPEN_STATUS=$?
  case "$TEARDOWN_CAPTAIN_OPEN_STATUS" in
    0) TEARDOWN_BACKLOG_TRANSITION=retain ;;
    1) ;;
    *)
      echo "error: task $ID cannot be torn down because whether its backlog item is still held for the captain could not be read; fix that read and retry rather than risk closing a captain call with no recorded answer" >&2
      [ -z "$TEARDOWN_CAPTAIN_OPEN_OUT" ] || printf '%s\n' "$TEARDOWN_CAPTAIN_OPEN_OUT" >&2
      exit 1
      ;;
  esac
fi

LOCAL_HANDOFF_LOCK=
LOCAL_REGISTRY_LOCK=
HANDOFF_WAKE_RETIRE_LOCK=

# Validate $STATE/pending-replies for local and remote secondmate retirement:
# refuse a symlinked directory, any non-regular entry, and any entry whose
# basename is not a 16-hex correlation id or whose corr_id disagrees with that
# basename; pin the realpath so later cleanup cannot follow a swapped link
# target or a crafted confirmation path.

# Remove every parent pending-reply record for $ID, plus its delivery
# confirmation when present. Shared by local and remote secondmate retirement
# after the home/route is safely gone.

# This is the first cleanup authorization check. It is metadata-only and must
# complete before fm-guard, a backend command, file removal, branch deletion,
# worktree removal, registry change, or process termination can run.
WT=$(fm_meta_get "$META" worktree)
PROJ=$(fm_meta_get "$META" project)
fm_backend_validate_task_endpoint "$META" "$ID" || exit 1
BACKEND=$FM_BACKEND_VALIDATED_BACKEND
T=$FM_BACKEND_VALIDATED_TARGET
# The recorded backend, including every sibling its adapter sources, has to
# be readable before the first destructive step.
teardown_require_backend_prerequisites "$BACKEND" "$ID" || exit 1
if [ "${FM_TEARDOWN_GUARD_DONE:-0}" != 1 ]; then
  "$FM_ROOT/bin/fm-guard.sh" || true
fi
PR_URL=$(grep '^pr=' "$META" | tail -1 | cut -d= -f2- || true)
# tasktmp is recorded by fm-spawn for tasks that set up a per-task temp root
# (/tmp/fm-<id>/); absent for tasks spawned before that change, so tolerate empty.
TASK_TMP=$(grep '^tasktmp=' "$META" | cut -d= -f2- || true)
BUSY_GEN=$(fm_meta_get "$META" busy_gen)
if [ -z "$BUSY_GEN" ]; then
  BUSY_GEN=$(cat "$STATE/$ID.busy-gen" 2>/dev/null || true)
fi

KIND=$TEARDOWN_META_KIND
WORKTREE_ALLOCATOR=$(fm_git_worktree_meta_allocator "$META" "$STATE/$ID.git-worktree") || exit 1
if [ "$WORKTREE_ALLOCATOR" != git ]; then
  fm_git_worktree_legacy_refusal "$ID" || true
  exit 1
fi
if [ "$ARCHIVE_SCOUT_HEAD" = 1 ] && [ "$KIND" != scout ]; then
  echo 'REFUSED: --archive-scout-head applies only to finished local native scouts' >&2; exit 1
fi

# An idle shell is the only process a refusal may close. Print its PID, or
# succeed silently for a missing endpoint.
teardown_idle_endpoint_pid() {
  local state
  state=$(fm_backend_agent_state "$BACKEND" "$T")
  case "$state" in
    missing) return 0 ;;
    dead) ;;
    *)
      echo 'REFUSED: native copy has a live or unverified endpoint owner; stop it through task control first' >&2
      [ -z "$TEARDOWN_STOP_NOTE" ] || printf 'teardown: the finished-worker stop through task control failed: %s\n' "$TEARDOWN_STOP_NOTE" >&2
      return 1 ;;
  esac
  case "$BACKEND" in
    herdr)
      fm_backend_herdr_parse_target "$T" || return 1
      fm_backend_herdr_pane_idle_shell_pid "$FM_BACKEND_HERDR_SESSION" "$FM_BACKEND_HERDR_PANE" || {
        echo 'REFUSED: native endpoint is not a proven idle childless shell; preserving copy' >&2; return 1
      } ;;
    *)
      echo "REFUSED: backend $BACKEND has no idle-shell proof; preserving copy" >&2
      return 1 ;;
  esac
}
# Leftover refusal advice: full list to data/<id>/teardown-leftovers.txt and the
# exact command naming the minimal roots; the caller still inspects them.
native_leftover_next_action() {  # <copy> [scout-scratch]
  local copy=$1 list="$DATA/$ID/teardown-leftovers.txt" roots tracked_changes cmd count root total
  if [ "${2:-}" != scout-scratch ]; then
    tracked_changes=$(git -C "$copy" status --porcelain --untracked-files=no) || tracked_changes=unreadable
    if [ -n "$tracked_changes" ]; then
      echo "next: tracked changes are unique work; land or deliberately recover them first - --preserve-untracked never moves them" >&2
      return 0
    fi
  fi
  mkdir -p -- "$DATA/$ID" || return 0
  roots=$(fm_git_worktree_leftover_roots "$copy" "" "$list") || {
    echo "next: inspect each path; use --preserve-untracked <root> only for task-owned leftovers safe to move" >&2
    return 0
  }
  [ -n "$roots" ] || return 0
  cmd=$(printf 'FM_HOME=%q %q %q' "$FM_HOME" "$FM_ROOT/bin/fm-teardown.sh" "$ID")
  [ "$RETAIN_BRANCH" != 1 ] || cmd="$cmd --retain-branch"
  [ "$ARCHIVE_SCOUT_HEAD" != 1 ] || cmd="$cmd --archive-scout-head"
  if [ -n "$SIBLING_PR" ]; then
    cmd="$cmd --landed-pr $(printf '%q' "$SIBLING_PR") --landed-head $(printf '%q' "$SIBLING_HEAD")"
  fi
  [ "$LEGACY_RECORD_GIVEN" != 1 ] || cmd="$cmd --legacy-record"
  total=0
  while IFS=$'\t' read -r count root; do
    cmd="$cmd --preserve-untracked $(printf '%q' "$root")"
    total=$((total + count))
  done <<< "$roots"
  echo "full leftover list ($total path(s)): $list" >&2
  if [ "${2:-}" = scout-scratch ]; then
    echo "next: inspect those roots before explicitly preserving them; to preserve all of them, run:" >&2
  else
    echo "next: inspect those roots; only if each is task-owned output safe to move or discard, run:" >&2
  fi
  echo "  $cmd" >&2
}
NATIVE_SCOUT_TRACKED=
[ "$FORCE" != --force ] || { echo 'REFUSED: native allocator never force-discards a copy' >&2; exit 1; }
fm_git_worktree_identity "$STATE" "$ID" "$FM_HOME" "$PROJ" "$WT" || exit 1
teardown_idle_endpoint_pid >/dev/null || exit 1
EXPECTED_PROJECT_COPY_LOCK=$(fm_project_copy_lock_path "$PROJ") || {
  echo "REFUSED: cannot resolve the shared project-copy lock for ${PROJ:-<missing>}; nothing was changed" >&2
  exit 1
}
if [ "$PROJECT_COPY_LOCK_HELD" != 1 ] \
   || [ "$PROJECT_COPY_LOCK" != "$EXPECTED_PROJECT_COPY_LOCK" ]; then
  echo "REFUSED: task $ID's project identity changed while teardown acquired its locks; nothing was changed" >&2
  exit 1
fi
MODE=$(grep '^mode=' "$META" | cut -d= -f2- || true)
[ -n "$MODE" ] || MODE=no-mistakes
BASE_BRANCH=$(grep '^base_branch=' "$META" | cut -d= -f2- || true)

# A record accepted as a legacy incarnation (no spawn_gen, and either
# --legacy-record given) may be torn down only when its recorded endpoint is
# confidently gone or agent-less: only the recovery-grade classifier's dead and
# missing license
# that, and every ambiguous, unreadable, or unverified endpoint state refuses
# while the record is still intact. Acceptance resolves the incarnation token
# here; the record itself is stamped only once every landed-work refusal has
# passed, immediately before the close marker binds to it, so any refusal
# leaves the record byte-identical.
if [ "$TEARDOWN_LEGACY_PENDING" = 1 ]; then
  TEARDOWN_LEGACY_ENDPOINT=$(fm_backend_agent_state "$BACKEND" "$T")
  case "$TEARDOWN_LEGACY_ENDPOINT" in
    dead|missing) ;;
    *)
      echo "REFUSED: task $ID's record predates spawn_gen and its recorded endpoint reads '$TEARDOWN_LEGACY_ENDPOINT', not confidently dead or agent-less; --legacy-record teardown is refused while an agent may still be bound to it. Nothing was changed." >&2
      echo "Reconcile the endpoint first (bin/fm-crew-state.sh $ID), or relaunch the task to publish an unambiguous incarnation, then retry teardown." >&2
      exit 1
      ;;
  esac
  if [ -n "$TEARDOWN_LEGACY_RETAINED_STAMP" ]; then
    TEARDOWN_META_SPAWN_GEN=$TEARDOWN_LEGACY_RETAINED_STAMP
  else
    TEARDOWN_META_SPAWN_GEN="legacy-$(date -u +%Y%m%dT%H%M%SZ)-$$"
  fi
  TEARDOWN_LEGACY_ACCEPTED=1
fi

default_branch() {
  local ref branch
  ref=$(git -C "$PROJ" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
  if [ -n "$ref" ]; then
    echo "${ref#origin/}"
    return 0
  fi
  for branch in main master; do
    if git -C "$PROJ" show-ref --verify --quiet "refs/heads/$branch"; then
      echo "$branch"
      return 0
    fi
  done
  return 1
}

meta_value() {
  local meta=$1 key=$2
  fm_meta_get "$meta" "$key"
}

retire_busy_state() {
  local state_dir=$1 id=$2 gen=${3:-}
  if [ -n "$gen" ]; then
    "$SCRIPT_DIR/fm-busy-event.sh" retire "$state_dir" "$id" --gen "$gen"
  elif [ -f "$state_dir/$id.busy-gen" ]; then
    "$SCRIPT_DIR/fm-busy-event.sh" retire "$state_dir" "$id" --current-gen
  fi
}

validate_pr_poll_cleanup() {
  local state_dir=$1 id=$2 state_device artifact has_artifact=0
  fm_task_id_path_safe "$id" || return 0
  for artifact in "$state_dir/$id.check.sh" "$state_dir/$id.pr-poll" \
    "$state_dir/$id.pr-poll-registration" "$state_dir/$id.pr-poll-retirement" \
    "$state_dir/$id.merge-authority" "$state_dir/$id.check-trust"; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    has_artifact=1
  done
  [ "$has_artifact" -eq 1 ] || return 0
  [ -d "$state_dir" ] && [ ! -L "$state_dir" ] || return 1
  state_device=$(fm_pr_file_device "$state_dir") || return 1
  for artifact in "$state_dir/$id.check.sh" "$state_dir/$id.pr-poll" \
    "$state_dir/$id.pr-poll-registration" "$state_dir/$id.pr-poll-retirement" \
    "$state_dir/$id.merge-authority" "$state_dir/$id.check-trust"; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    if [ ! -f "$artifact" ] || [ -L "$artifact" ] \
      || [ "$(fm_pr_file_device "$artifact")" != "$state_device" ] \
      || [ "$(fm_pr_file_link_count "$artifact")" != 1 ] \
      || { [ "$artifact" = "$state_dir/$id.merge-authority" ] \
        && [ "$(fm_pr_file_mode "$artifact")" != 600 ]; }; then
      echo "REFUSED: unsafe task PR-check artifact; preserving task state." >&2
      return 1
    fi
  done
  if [ -e "$state_dir/$id.pr-poll-retirement" ] \
    || [ -L "$state_dir/$id.pr-poll-retirement" ]; then
    fm_pr_poll_retirement_state_valid "$state_dir" "$id" || {
      echo "REFUSED: invalid PR-poll retirement receipt; preserving task state." >&2
      return 1
    }
  fi
}

remove_pr_poll_artifacts() {
  local state_dir=$1 id=$2
  validate_pr_poll_cleanup "$state_dir" "$id" || return 1
  fm_pr_poll_retirement_recover_one "$state_dir" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" || return 1
  fm_pr_poll_merge_notified_remove "$state_dir" "$id" || return 1
  rm -f "$state_dir/$id.check.sh" "$state_dir/$id.pr-poll" \
    "$state_dir/$id.pr-poll-registration" "$state_dir/$id.pr-poll-retirement" \
    "$state_dir/$id.merge-authority" "$state_dir/$id.check-trust" || return 1
}

# PR-discovery requirements and fallback authority are owned by the header above.
pr_url_from_branch() {
  local branch=$1 out
  [ -n "$branch" ] && [ "$branch" != HEAD ] || return 1
  out=$( cd "$WT" && gh pr list --state all --head "$branch" --limit 2 \
    --json number,url,headRefName 2>/dev/null ) || return 1
  printf '%s\n' "$out" | jq -ser --arg branch "$branch" '
    if length == 1 then .[0] else error("expected one JSON document") end
    | if type == "array" and length == 1 then .[0] else error("expected one PR") end
    | select(.headRefName == $branch)
    | select(.number | type == "number" and . > 0 and . == floor)
    | .number as $number
    | .url
    | select(type == "string")
    | select(test("^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+$"))
    | select(endswith("/pull/" + ($number | tostring)))
  ' 2>/dev/null
}

pr_number_from_target() {
  local target=$1 n
  case "$target" in
    '' ) return 1 ;;
    *"/pull/"*)
      n=${target##*/pull/}
      n=${n%%[!0-9]*}
      ;;
    [0-9]*)
      n=${target%%[!0-9]*}
      ;;
    *) return 1 ;;
  esac
  [ -n "$n" ] || return 1
  printf '%s' "$n"
}

ensure_commit_object() {
  local target=$1 commit=$2 n
  git -C "$WT" cat-file -e "$commit^{commit}" 2>/dev/null && return 0
  n=$(pr_number_from_target "$target") || return 1
  git -C "$WT" remote get-url origin >/dev/null 2>&1 || return 1
  git -C "$WT" fetch --quiet origin "refs/pull/$n/head" >/dev/null 2>&1 || return 1
  git -C "$WT" cat-file -e "$commit^{commit}" 2>/dev/null
}

patch_id_for_commit() {
  local commit=$1
  git -C "$WT" show --pretty=medium --no-ext-diff "$commit" 2>/dev/null \
    | git patch-id --stable 2>/dev/null \
    | awk 'NR == 1 { print $1 }'
}

local_patches_are_in_pr_head() {
  local pr_head=$1 current base pr_patch_ids commit patch_id local_commits
  current=$(git -C "$WT" rev-parse --verify HEAD 2>/dev/null) || return 1
  base=$(git -C "$WT" merge-base "$current" "$pr_head" 2>/dev/null) || return 1
  pr_patch_ids=$(
    git -C "$WT" log --format=%H "$base..$pr_head" -- 2>/dev/null \
      | while IFS= read -r commit; do
          patch_id_for_commit "$commit"
        done \
      | sed '/^$/d' \
      | sort -u
  ) || return 1
  [ -n "$pr_patch_ids" ] || return 1
  # Remote reachability does not prove landing: the original branch can remain
  # published after a pipeline rebase, and other published work can be unique.
  # Check every commit on the local side of this exact PR's divergence.
  local_commits=$(git -C "$WT" log --format=%H "$base..$current" -- 2>/dev/null) || return 1
  [ -n "$local_commits" ] || return 1
  while IFS= read -r commit; do
    [ -n "$commit" ] || continue
    patch_id=$(patch_id_for_commit "$commit") || return 1
    [ -n "$patch_id" ] || return 1
    printf '%s\n' "$pr_patch_ids" | grep -qxF "$patch_id" || return 1
  done <<EOF
$local_commits
EOF
}

# Dotted-path view of TOON output: `a.b.c=value` for scalar keys only, quotes
# stripped. Table rows and list headers are skipped, never misattributed.
nm_toon_paths() {
  awk '{
    match($0, /^ */); depth = RLENGTH / 2; line = substr($0, RLENGTH + 1)
    if (RLENGTH % 2 || line !~ /^[A-Za-z_][A-Za-z0-9_]*:/) next
    key = line; sub(/:.*/, "", key)
    value = line; sub(/^[^:]*:[ ]*/, "", value)
    name[depth] = key; path = name[0]
    for (i = 1; i <= depth; i++) path = path "." name[i]
    if (value == "") next
    if (value ~ /^".*"$/) value = substr(value, 2, length(value) - 2)
    print path "=" value
  }'
}

# Bounded residual for a merged no-mistakes PR whose pipeline rebased or
# reworded the submission (review/document rounds), so neither containment nor
# per-commit patch ids match. The residual is bounded by the pipeline's own
# persisted push binding, read fresh and read-only through
# `no-mistakes axi sync --check`: this checked-out branch's exact HEAD
# is the run's submitted head, the run completed, the head it pushed is the
# forge-verified head of this task's merged PR, and the PR state is merged.
# Any local commit after submission changes HEAD and refuses; an unreadable,
# ambiguous or differently bound result refuses.
# This proves committed delivery only: preservation validates tracked cleanliness
# and leftover coverage, and removal still requires the full clean-copy proof.
pipeline_submission_published() { # <merged-pr-head>
  local pr_head=$1 current branch out paths path count want
  [ "$MODE" = no-mistakes ] || return 1
  current=$(git -C "$WT" rev-parse --verify HEAD 2>/dev/null) || return 1
  branch=$(git -C "$WT" symbolic-ref --quiet --short HEAD 2>/dev/null) || return 1
  out=$(fm_nm_run_checked "$WT" "$NM_TEARDOWN_TIMEOUT" axi sync --check) || return 1
  paths=$(printf '%s\n' "$out" | nm_toon_paths)
  for want in "branch_sync.local.branch=$branch" "branch_sync.local.head=$current" \
    branch_sync.pipeline.status=completed \
    "branch_sync.pipeline.submitted_head=$current" \
    "branch_sync.pipeline.pushed_head=$pr_head" branch_sync.pr_state=merged; do
    path=${want%%=*}
    count=$(printf '%s\n' "$paths" | grep -c "^$path=" || true)
    [ "$count" = 1 ] && printf '%s\n' "$paths" | grep -qxF -- "$want" || return 1
  done
}

pr_is_merged() {
  local branch=$1 target view state remainder head resolved_url current landed=0
  if [ -n "$PR_URL" ]; then
    target=$PR_URL
  else
    target=$(pr_url_from_branch "$branch") || return 1
  fi
  [ -n "$target" ] || return 1
  view=$(cd "$WT" && gh pr view "$target" --json state,headRefOid,url -q '.state + "\t" + .headRefOid + "\t" + .url' 2>/dev/null) || return 1
  state=${view%%$'\t'*}
  remainder=${view#*$'\t'}
  [ "$state" != "$view" ] || return 1
  head=${remainder%%$'\t'*}
  resolved_url=${remainder#*$'\t'}
  [ "$head" != "$remainder" ] || return 1
  case "$state" in
    MERGED|merged) ;;
    *) return 1 ;;
  esac
  [ -n "$head" ] || return 1
  ensure_commit_object "$target" "$head" || return 1
  current=$(git -C "$WT" rev-parse --verify HEAD 2>/dev/null) || return 1
  if git -C "$WT" merge-base --is-ancestor "$current" "$head" 2>/dev/null; then
    landed=1
  elif local_patches_are_in_pr_head "$head"; then
    landed=1
  elif pipeline_submission_published "$head"; then
    landed=1
  fi
  [ "$landed" = 1 ] || return 1
  if [ -z "$PR_URL" ]; then
    [ -n "$resolved_url" ] || return 1
    PR_URL=$resolved_url
  fi
  return 0
}

# Is the branch's content already present in the up-to-date default branch? Fetches
# first, then 3-way merges the default branch with HEAD: when HEAD introduces nothing
# the default branch does not already contain (e.g. its change landed via squash) the
# merged tree equals the default branch's tree. This isolates branch-only changes, so
# unrelated commits the default branch gained past the merge-base do not count as
# "added". Returns non-zero when inconclusive (no default ref, or a merge conflict),
# so the caller refuses rather than guesses.
content_in_default() {
  local name=${BASE_BRANCH:-} ref default_tree merged_tree
  [ -n "$name" ] || name=$(default_branch) || return 1
  if git -C "$WT" remote get-url origin >/dev/null 2>&1; then
    git -C "$WT" fetch --quiet origin "+refs/heads/$name:refs/remotes/origin/$name" >/dev/null 2>&1 || return 1
    ref="refs/remotes/origin/$name"
  elif git -C "$WT" rev-parse --quiet --verify "refs/heads/$name" >/dev/null 2>&1; then
    ref="refs/heads/$name"
  else
    return 1
  fi
  default_tree=$(git -C "$WT" rev-parse --quiet --verify "$ref^{tree}" 2>/dev/null) || return 1
  [ -n "$default_tree" ] || return 1
  merged_tree=$(git -C "$WT" merge-tree --write-tree "$ref" HEAD 2>/dev/null) || return 1
  merged_tree=$(printf '%s\n' "$merged_tree" | head -1)
  [ "$merged_tree" = "$default_tree" ]
}

# Prove committed work landed through the recorded merged PR and its head.
# Without a recorded PR, equivalent content in the refreshed default branch
# remains a fallback. Remote branch reachability alone never proves landing.
work_is_landed() {
  local branch=$1
  pr_is_merged "$branch" && return 0
  # A recorded task PR must prove its own merged delivery. Equivalent content
  # from another branch, or an unreadable forge, cannot finish that PR.
  [ -z "$PR_URL" ] || return 1
  content_in_default
}

# Explicit sibling evidence does not rewrite pr= or mode=. It proves only
# this copy's HEAD is contained in the exact merged producer head. In
# particular, patch/path similarity and a published branch are insufficient.
sibling_pr_landed() {
  local remote expected_repo view base merge head
  [ "$KIND" = ship ] && [ "$MODE" = local-only ] || return 1
  fm_pr_url_parse "$SIBLING_PR" || return 1
  expected_repo="https://github.com/$FM_PR_PATH"
  remote=$(git -C "$PROJ" config --get-all remote.origin.url) || return 1
  remote=${remote%.git}
  case "$remote" in
    git@github.com:*) remote="https://github.com/${remote#git@github.com:}" ;;
    ssh://git@github.com/*) remote="https://github.com/${remote#ssh://git@github.com/}" ;;
  esac
  [ "$remote" = "$expected_repo" ] || return 1
  base=${BASE_BRANCH:-}
  [ -n "$base" ] || base=$(default_branch) || return 1
  view=$(cd "$WT" && gh pr view "$SIBLING_PR" --json url,state,headRefOid,baseRefName,mergeCommit) || return 1
  merge=$(printf '%s\n' "$view" | jq -ser --arg url "$SIBLING_PR" --arg head "$SIBLING_HEAD" --arg base "$base" '
    select(length == 1) | .[0]
    | select(.url == $url and .state == "MERGED" and .headRefOid == $head and .baseRefName == $base)
    | .mergeCommit.oid | select(type == "string" and test("^[0-9a-f]{40}$|^[0-9a-f]{64}$"))
  ') || return 1
  ensure_commit_object "$SIBLING_PR" "$SIBLING_HEAD" || return 1
  git -C "$WT" fetch --quiet --no-tags --no-write-fetch-head origin "refs/heads/$base:refs/remotes/origin/$base" || return 1
  git -C "$WT" merge-base --is-ancestor "$merge" "refs/remotes/origin/$base" || return 1
  head=$(git -C "$WT" rev-parse --verify HEAD) || return 1
  git -C "$WT" merge-base --is-ancestor "$head" "$SIBLING_HEAD"
}

# The completion links this teardown already holds locally. A scout's
# deliverable is its report, a local-only ship lands on local main, and every
# other ship carries the PR recorded on its own record.
BACKLOG_DONE_ARGS=()
backlog_done_args() {
  local data_relative
  BACKLOG_DONE_ARGS=()
  case "$KIND" in
    scout)
      data_relative=$(fm_backlog_data_relative "$DATA") || return 1
      BACKLOG_DONE_ARGS=(--report "$data_relative/$ID/report.md")
      ;;
    *)
      if [ -n "$RETAINED_HEAD" ]; then
        BACKLOG_DONE_ARGS=(--note "copy retired unlanded; commits retained on $RETAINED_HEAD")
      elif [ "$MODE" = local-only ]; then
        if [ -n "$SIBLING_PR" ]; then
          BACKLOG_DONE_ARGS=(--note "landed via $SIBLING_PR at $SIBLING_HEAD")
        else
          BACKLOG_DONE_ARGS=(--note "local main")
        fi
      elif [ -n "$PR_URL" ]; then
        BACKLOG_DONE_ARGS=(--pr "$PR_URL")
      fi
      ;;
  esac
}

# Closing the backlog item is this script's own last act on the record, not a
# printed instruction for a later turn (bin/fm-backlog-transition-lib.sh owns the
# invariant). This prints what already happened, so the follow-up wording stays
# only where a human still owes the edit.
backlog_refresh_reminder() {
  local backlog_display root backend=markdown

  if root=$(fm_backlog_root "$DATA"); then
    backend=$(fm_tasks_axi_backend "$root") || return 2
  fi
  if [ "$backend" != markdown ]; then
    backlog_display="this home's configured tasks-axi backend (data directory $DATA)"
  elif backlog_display=$(fm_backlog_file "$DATA"); then
    :
  else
    backlog_display="${DATA%/}/backlog.md"
  fi
  if [ "$BACKLOG_CLOSED" = 1 ] && [ "$BACKLOG_TRANSITION" = retain ]; then
    printf '%s\n' "Backlog: $ID stays open in $backlog_display, still held for the captain with its deliverable recorded. Relay the question and close it only with bin/fm-captain-hold.sh answer."
  elif [ "$BACKLOG_CLOSED" = 1 ]; then
    printf '%s\n' "Backlog: $ID is closed in $backlog_display. Run bin/fm-tasks-axi.sh ready for dependency-cleared candidates, check date gates, and dispatch only work whose blockers are gone and date is due."
  else
    printf '%s\n' "Backlog: $ID just finished ($BACKLOG_SKIP_REASON). Update $backlog_display - move $ID to Done, keep Done to the 10 most recent, then re-scan Queued and dispatch only work whose blockers are gone and date is due."
  fi
}

path_is_ancestor_of() {
  local ancestor=$1 path=$2
  [ -n "$ancestor" ] || return 1
  [ -n "$path" ] || return 1
  [ "$ancestor" != "$path" ] || return 1
  case "$path" in
    "$ancestor"/*) return 0 ;;
  esac
  return 1
}

removal_target_abs_path() {
  local target=$1
  if [ -d "$target" ]; then
    cd "$target" && pwd -P
  else
    cd "$(dirname "$target")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$target")"
  fi
}

canonical_existing_dir() {
  local target=$1
  [ -n "$target" ] || return 1
  [ -d "$target" ] || return 1
  ( cd "$target" && pwd -P )
}

retry_wait_secs_is_valid() {
  [[ "$1" =~ ^([0-9]+([.][0-9]*)?|[.][0-9]+)$ ]]
}

STALE_WORKTREE_LOCK_AGE_SECS=${FM_STALE_WORKTREE_LOCK_AGE_SECS:-30}
# Bounded patience window for a git index lock that blocks the safety checks.
STALE_WORKTREE_LOCK_RETRY_WAIT_SECS=${FM_STALE_WORKTREE_LOCK_RETRY_WAIT_SECS:-1}
if ! retry_wait_secs_is_valid "$STALE_WORKTREE_LOCK_RETRY_WAIT_SECS"; then
  echo "teardown: invalid worktree lock retry wait '$STALE_WORKTREE_LOCK_RETRY_WAIT_SECS'; using 1s" >&2
  STALE_WORKTREE_LOCK_RETRY_WAIT_SECS=1
fi
TEARDOWN_WORKTREE_LOCK_REFUSED=2
TEARDOWN_WORKTREE_SAFETY_LOCK_BLOCKED=3

# Absolute path to the git index lock for a worktree/repo dir, or empty when it
# cannot be resolved (dir missing or not a git worktree at all).
worktree_git_lock_path() {
  local dir=$1 lock abs_dir
  [ -n "$dir" ] && [ -d "$dir" ] || return 1
  lock=$(git -C "$dir" rev-parse --git-path index.lock 2>/dev/null) || return 1
  [ -n "$lock" ] || return 1
  case "$lock" in
    /*) printf '%s\n' "$lock" ;;
    *)
      abs_dir=$(canonical_existing_dir "$dir") || return 1
      printf '%s/%s\n' "$abs_dir" "$lock"
      ;;
  esac
}

# The lock-staleness proof (lsof holder check, mtime age, fail-safe defaults)
# is owned by bin/fm-lock-lib.sh's fm_lock_is_provably_stale, sourced above.
# Teardown passes the worktree dir as the companion directory and its own
# STALE_WORKTREE_LOCK_AGE_SECS threshold.

worktree_safety_blocked_by_lock() {
  local reason=$1 lock
  lock=$(worktree_git_lock_path "$WT") || lock=""
  [ -n "$lock" ] && [ -e "$lock" ] || return 1
  echo "teardown: cannot inspect worktree $WT for $reason while git lock $lock is present; checking whether the lock is stale" >&2
  return 0
}

cleanup_stale_lock_for_safety_check() {
  local dir=$1 lock
  lock=$(worktree_git_lock_path "$dir") || lock=""
  [ -n "$lock" ] && [ -e "$lock" ] || return 0

  echo "teardown: worktree safety check blocked by git lock $lock; waiting ${STALE_WORKTREE_LOCK_RETRY_WAIT_SECS}s and retrying (owning process may be exiting)" >&2
  sleep "$STALE_WORKTREE_LOCK_RETRY_WAIT_SECS"

  if [ ! -e "$lock" ]; then
    echo "teardown: worktree safety check lock cleared on its own; retrying safety checks" >&2
    return 0
  fi

  if fm_lock_is_provably_stale "$lock" "$dir" "$STALE_WORKTREE_LOCK_AGE_SECS"; then
    rm -f "$lock"
    echo "teardown: removed provably-stale git lock $lock (age >= ${STALE_WORKTREE_LOCK_AGE_SECS}s, no live holder) and retrying worktree safety checks" >&2
    return 0
  fi

  echo "teardown: worktree safety check blocked by git lock $lock that is not provably stale (may belong to a live process); leaving it in place" >&2
  return "$TEARDOWN_WORKTREE_LOCK_REFUSED"
}

report_worktree_dirt() {
  # Use the same porcelain snapshot and exemptions as the refusal predicate.
  printf '%s\n' "$1" | awk '
    /^\?\? / { if (++untracked <= 10) paths = paths "  " substr($0, 4) "\n"; next }
    NF { tracked = 1 }
    END {
      if (tracked) print "uncommitted changes present (includes tracked edits)"
      else print "uncommitted changes present (untracked-only leftovers)"
      if (untracked) {
        print "untracked paths (up to 10):"
        printf "%s", paths
        if (untracked > 10) print "  ... additional untracked paths omitted"
      }
    }
  ' >&2
}

validate_worktree_teardown_safety() {
  local dirty_raw dirty unpushed_raw unpushed DEFAULT unmerged_raw unmerged branch
  [ -d "$WT" ] || return 0
  case "$KIND" in
    secondmate|scout) return 0 ;;
  esac

  if ! dirty_raw=$(git -C "$WT" status --porcelain 2>/dev/null); then
    if worktree_safety_blocked_by_lock "uncommitted changes"; then
      return "$TEARDOWN_WORKTREE_SAFETY_LOCK_BLOCKED"
    fi
    echo "REFUSED: cannot inspect worktree $WT for uncommitted changes." >&2
    echo "Restore the git index state, then rerun teardown." >&2
    return 1
  fi
  dirty=$(printf '%s\n' "$dirty_raw" | grep -vE '^\?\? \.claude/' || true)

  if ! unpushed_raw=$(git -C "$WT" log --oneline HEAD --not --remotes -- 2>/dev/null); then
    if worktree_safety_blocked_by_lock "commits not on a remote"; then
      return "$TEARDOWN_WORKTREE_SAFETY_LOCK_BLOCKED"
    fi
    echo "REFUSED: cannot inspect worktree $WT for commits not on a remote." >&2
    echo "Restore the git index state, then rerun teardown." >&2
    return 1
  fi
  unpushed=$(printf '%s\n' "$unpushed_raw" | head -5)

  # The native clean and landing gate (fm_git_worktree_safe) already passed
  # under this run's locks and re-runs at removal; only dirt is rechecked.
  if [ "${NATIVE_PROOF_ACCEPTED:-0}" = 1 ]; then
    if [ -n "$dirty" ]; then
      echo "REFUSED: worktree $WT has uncommitted changes." >&2
      report_worktree_dirt "$dirty"
      return 1
    fi
    return 0
  fi

  if [ "$MODE" = local-only ]; then
    if [ -n "$SIBLING_PR" ]; then
      if [ -n "$dirty" ] || ! sibling_pr_landed; then
        echo 'REFUSED: exact sibling PR landing is not proven; preserving copy' >&2; return 1;
      fi
      return 0
    fi
    DEFAULT=$(default_branch) || { echo "REFUSED: cannot determine default branch for $PROJ; expected origin/HEAD, main, or master." >&2; return 1; }
    # Commits whose identical patch is already on $DEFAULT (git cherry `-`) landed.
    if ! unmerged_raw=$(git -C "$WT" log --merges --oneline "$DEFAULT..HEAD" -- 2>/dev/null || exit 1; git -C "$WT" cherry -v "$DEFAULT" HEAD 2>/dev/null | sed -n 's/^+ //p'; exit "${PIPESTATUS[0]}"); then
      if worktree_safety_blocked_by_lock "commits not on $DEFAULT"; then
        return "$TEARDOWN_WORKTREE_SAFETY_LOCK_BLOCKED"
      fi
      echo "REFUSED: cannot inspect worktree $WT for commits not on $DEFAULT." >&2
      echo "Restore the git index state, then rerun teardown." >&2
      return 1
    fi
    unmerged=$(printf '%s\n' "$unmerged_raw" | head -5)
    if [ -n "$dirty" ] || [ -n "$unmerged" ]; then
      echo "REFUSED: local-only worktree $WT has work not yet merged into local $DEFAULT." >&2
      [ -n "$dirty" ] && report_worktree_dirt "$dirty"
      [ -n "$unmerged" ] && printf 'commits not yet on %s:\n%s\n' "$DEFAULT" "$unmerged" >&2
      echo "Merge the branch into local $DEFAULT first (bin/fm-merge-local.sh after the captain approves)." >&2
      return 1
    fi
  elif [ -n "$dirty" ]; then
    echo "REFUSED: worktree $WT has uncommitted changes." >&2
    report_worktree_dirt "$dirty"
    echo "Commit them, or preserve task-owned leftovers with --preserve-untracked." >&2
    return 1
  else
    branch=${TEARDOWN_WORKTREE_BRANCH_FOR_SAFETY:-}
    if [ -z "$branch" ]; then
      branch=$(git -C "$WT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)
      TEARDOWN_WORKTREE_BRANCH_FOR_SAFETY=$branch
    fi
    if ! work_is_landed "$branch"; then
      echo "REFUSED: worktree $WT has work that has not landed." >&2
      printf 'unpushed commits:\n%s\n' "$unpushed" >&2
      echo "Land the task's PR first." >&2
      return 1
    fi
  fi
}

NM_TEARDOWN_TIMEOUT=${FM_TEARDOWN_NM_TIMEOUT:-10}
case "$NM_TEARDOWN_TIMEOUT" in ''|*[!0-9]*) NM_TEARDOWN_TIMEOUT=10 ;; esac
# Pids of every process whose CURRENT WORKING
# DIRECTORY is exactly $1 or under it, from one bounded system-wide `lsof -a
# -d cwd` scan (never the recursive +D file-tree walk, which lsof itself
# documents as slow). Never $$ (this script's own pid). Empty output when
# nothing matches; failure means the scan could not establish a safe result.
pids_with_cwd_under() {  # <dir>
  local dir=$1 out pid path line
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  dir=$(cd "$dir" && pwd -P) || return 1
  out=$(lsof -a -d cwd -Fpn 2>/dev/null) || return 1
  [ -n "$out" ] || return 0
  pid=
  while IFS= read -r line; do
    case "$line" in
      p*)
        pid=${line#p}
        case "$pid" in ''|*[!0-9]*) return 1 ;; esac
        ;;
      fcwd) [ -n "$pid" ] || return 1 ;;
      n*)
        [ -n "$pid" ] || return 1
        path=${line#n}
        case "$path" in
          "$dir"|"$dir"/*)
            [ -n "$pid" ] && [ "$pid" != "$$" ] && printf '%s\n' "$pid"
            ;;
        esac
        ;;
      '') ;;
      *) return 1 ;;
    esac
  done <<EOF
$out
EOF
}

task_process_identity() {  # <pid>
  local pid=$1 proc_root stat_line starttime value
  local -a stat_fields
  proc_root=${FM_PROC_ROOT_OVERRIDE:-/proc}
  if [ -r "$proc_root/$pid/stat" ]; then
    stat_line=$(cat "$proc_root/$pid/stat" 2>/dev/null) || return 1
    read -r -a stat_fields <<< "${stat_line##*)}"
    [ "${#stat_fields[@]}" -ge 20 ] || return 1
    starttime=${stat_fields[19]}
    case "$starttime" in ''|*[!0-9]*) return 1 ;; esac
    printf 'starttime=%s\n' "$starttime"
    return 0
  fi
  value=$(LC_ALL=C ps -p "$pid" -o lstart= 2>/dev/null) || return 1
  value=$(fm_nm_trim "$value")
  [ -n "$value" ] || return 1
  case "$value" in *$'\n'*|*$'\r'*) return 1 ;; esac
  printf 'lstart=%s\n' "$value"
}

task_process_identity_matches() {  # <pid> <identity>
  local current
  current=$(task_process_identity "$1") || return 1
  [ "$current" = "$2" ]
}

task_pids_under_roots() {  # <dir>...
  TASK_PIDS=
  local dir dir_pids pids=""
  for dir in "$@"; do
    [ -n "$dir" ] || continue
    dir_pids=$(pids_with_cwd_under "$dir") || return 1
    pids="$pids
$dir_pids"
  done
  TASK_PIDS=$(printf '%s\n' "$pids" | grep -E '^[0-9]+$' | sort -un || true)
}

# A browser MCP server (bin/fm-browser-mcp.sh) left running in a native copy is
# task-owned because its cwd is under this task's own copy, which no other task
# shares. It is recognized by the title chrome-devtools-mcp sets for itself or by
# its package path in the command, and receives TERM only after an identity
# recheck; the Chrome it launched over a pipe exits with it. Any other copy
# process, or one still alive after a ten-second wait, refuses removal.
stop_owned_browser_mcp() {  # <copy>; uses and refreshes TASK_PIDS
  local copy=$1 pid cmd identity i deadline
  local -a servers=() identities=()
  [ -n "$TASK_PIDS" ] || return 0
  while IFS= read -r pid; do
    [ -n "$pid" ] || continue
    cmd=$(ps -p "$pid" -o command= 2>/dev/null) || continue
    case "$cmd" in
      chrome-devtools-mcp|'chrome-devtools-mcp '*|*/chrome-devtools-mcp/*)
        identity=$(task_process_identity "$pid") || continue
        servers+=("$pid")
        identities+=("$identity")
        ;;
    esac
  done <<< "$TASK_PIDS"
  [ "${#servers[@]}" -gt 0 ] || return 1
  echo "teardown: stopping task-owned browser MCP server process(es) ${servers[*]} for $ID" >&2
  for i in "${!servers[@]}"; do
    if task_process_identity_matches "${servers[$i]}" "${identities[$i]}"; then
      kill -TERM "${servers[$i]}" 2>/dev/null || true
    fi
  done
  deadline=$((SECONDS + 10))
  while :; do
    task_pids_under_roots "$copy" || return 1
    [ -n "$TASK_PIDS" ] || return 0
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.25
  done
  echo "teardown: copy processes remain after stopping its browser MCP server: $(printf '%s' "$TASK_PIDS" | tr '\n' ' ')" >&2
  return 1
}

validate_removal_target() {
  local target=$1 label=$2 abs_target abs_home abs_root
  [ -n "$target" ] || return 0
  [ -e "$target" ] || return 0
  abs_target=$(removal_target_abs_path "$target")
  if abs_home=$(cd "$FM_HOME" 2>/dev/null && pwd -P); then
    :
  else
    abs_home=
  fi
  abs_root=$(cd "$FM_ROOT" && pwd -P)
  case "$abs_target" in
    ''|/) echo "REFUSED: unsafe $label removal target $target" >&2; return 1 ;;
  esac
  if [ -n "$abs_home" ] && [ "$abs_target" = "$abs_home" ]; then
    echo "REFUSED: unsafe $label removal target $target is the active firstmate home" >&2
    return 1
  fi
  if [ "$abs_target" = "$abs_root" ]; then
    echo "REFUSED: unsafe $label removal target $target is the firstmate repo" >&2
    return 1
  fi
  if [ -n "$abs_home" ] && path_is_ancestor_of "$abs_target" "$abs_home"; then
    echo "REFUSED: unsafe $label removal target $target is an ancestor of the active firstmate home" >&2
    return 1
  fi
  if path_is_ancestor_of "$abs_target" "$abs_root"; then
    echo "REFUSED: unsafe $label removal target $target is an ancestor of the firstmate repo" >&2
    return 1
  fi
  if [ -n "$abs_home" ] && path_is_ancestor_of "$abs_home" "$abs_target"; then
    echo "REFUSED: unsafe $label removal target $target is inside the active firstmate home" >&2
    return 1
  fi
  if path_is_ancestor_of "$abs_root" "$abs_target"; then
    echo "REFUSED: unsafe $label removal target $target is inside the firstmate repo" >&2
    return 1
  fi
  printf '%s\n' "$abs_target"
}

safe_rm_rf() {
  local target=$1 label=$2
  validate_removal_target "$target" "$label" >/dev/null || return 1
  rm -rf -- "$target"
}

TEARDOWN_HERDR_LOCK_RECORDS=
teardown_release_herdr_locks() {
  local lock_session lock_path
  [ -n "$TEARDOWN_HERDR_LOCK_RECORDS" ] || return 0
  while IFS=$'\t' read -r lock_session lock_path; do
    [ -n "$lock_path" ] || continue
    fm_lock_release "$lock_path" || true
  done <<FMEOF
$TEARDOWN_HERDR_LOCK_RECORDS
FMEOF
  TEARDOWN_HERDR_LOCK_RECORDS=
}

teardown_herdr_session_lock_held() {  # <session>
  local session=$1 lock_session lock_path
  [ -n "$TEARDOWN_HERDR_LOCK_RECORDS" ] || return 1
  while IFS=$'\t' read -r lock_session lock_path; do
    [ "$lock_session" != "$session" ] || return 0
  done <<FMEOF
$TEARDOWN_HERDR_LOCK_RECORDS
FMEOF
  return 1
}

teardown_herdr_require_prerequisites() {  # <task-id>
  local task_id=$1 prerequisite
  teardown_require_backend_prerequisites herdr "$task_id" || return 1
  for prerequisite in \
    fm_backend_herdr_parse_target \
    fm_backend_herdr_pane_presence_state \
    fm_backend_herdr_workspace_presence_state \
    fm_backend_herdr_endpoint_confirmed_gone \
    fm_backend_herdr_explicit_close_pane_confirmed \
    fm_backend_herdr_presentation_session_lock_path; do
    if ! declare -F "$prerequisite" >/dev/null 2>&1; then
      echo "error: herdr teardown prerequisites are unavailable for $task_id; nothing was changed - restore the adapter and rerun teardown" >&2
      return 1
    fi
  done
  if ! declare -F fm_lock_try_acquire >/dev/null 2>&1; then
    # shellcheck source=bin/fm-wake-lib.sh
    . "$SCRIPT_DIR/fm-wake-lib.sh"
  fi
  if ! declare -F fm_lock_try_acquire >/dev/null 2>&1 \
    || ! declare -F fm_lock_release >/dev/null 2>&1; then
    echo "error: herdr teardown lock machinery is unavailable for $task_id; nothing was changed - restore the lock support and rerun teardown" >&2
    return 1
  fi
}

teardown_herdr_preflight_target() {  # <target> <task-id>
  local target=$1 task_id=$2 session pane presence lock_path verified_lock_path lock_session held_path attempt
  teardown_herdr_require_prerequisites "$task_id" || return 1
  if ! fm_backend_herdr_parse_target "$target"; then
    echo "error: herdr endpoint $target for $task_id could not be parsed exactly; nothing was changed - repair the endpoint metadata and rerun teardown" >&2
    return 1
  fi
  session=$FM_BACKEND_HERDR_SESSION
  pane=$FM_BACKEND_HERDR_PANE
  presence=$(fm_backend_herdr_pane_presence_state "$session" "$pane")
  case "$presence" in
    dead|present) ;;
    *)
      echo "error: herdr endpoint $target for $task_id has ambiguous structured presence; nothing was changed - restore reliable endpoint inspection and rerun teardown" >&2
      return 1
      ;;
  esac
  if ! lock_path=$(fm_backend_herdr_presentation_session_lock_path "$session"); then
    echo "error: herdr session presentation lock could not be resolved for $task_id; nothing was changed - rerun teardown once the session is reachable and unambiguous" >&2
    return 1
  fi
  if [ -n "$TEARDOWN_HERDR_LOCK_RECORDS" ]; then
    while IFS=$'\t' read -r lock_session held_path; do
      if [ "$lock_session" = "$session" ]; then
        if [ "$held_path" != "$lock_path" ]; then
          echo "error: herdr session presentation lock changed during preflight for $task_id; nothing was changed - rerun teardown once session identity is stable" >&2
          return 1
        fi
        return 0
      fi
    done <<FMEOF
$TEARDOWN_HERDR_LOCK_RECORDS
FMEOF
  fi
  attempt=0
  while [ "$attempt" -lt 50 ]; do
    if fm_lock_try_acquire "$lock_path"; then
      if ! verified_lock_path=$(fm_backend_herdr_presentation_session_lock_path "$session") \
        || [ "$verified_lock_path" != "$lock_path" ]; then
        fm_lock_release "$lock_path" || true
        echo "error: herdr session presentation lock changed during preflight for $task_id; nothing was changed - rerun teardown once session identity is stable" >&2
        return 1
      fi
      if [ -n "$TEARDOWN_HERDR_LOCK_RECORDS" ]; then
        TEARDOWN_HERDR_LOCK_RECORDS="$TEARDOWN_HERDR_LOCK_RECORDS
$session	$lock_path"
      else
        TEARDOWN_HERDR_LOCK_RECORDS="$session	$lock_path"
      fi
      return 0
    fi
    sleep 0.1
    attempt=$((attempt + 1))
  done
  echo "error: herdr session presentation lock is contended for $task_id; nothing was changed - rerun teardown once the contention clears" >&2
  return 1
}

validate_pr_poll_cleanup "$STATE" "$ID" || exit 1

if [ "$KIND" = scout ]; then
  REPORT="$DATA/$ID/report.md"
  if [ ! -f "$REPORT" ]; then
    echo "REFUSED: scout task $ID has no report at $REPORT." >&2
    echo "The report is the work product. Have the crewmate write it." >&2
    exit 1
  fi
  if ! FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" FM_DATA_OVERRIDE="$DATA" \
      FM_CONFIG_OVERRIDE="$CONFIG" "$SCRIPT_DIR/fm-captain-hold.sh" verify "$ID" >/dev/null; then
    echo "REFUSED: scout task $ID has not passed the captain-call completion gate." >&2
    echo "Inventory its report and any visual review through bin/fm-captain-hold.sh before teardown." >&2
    exit 1
  fi
fi

NATIVE_LANDING_CHECK=()
teardown_native_pr_landed() {
  local branch
  branch=$(git -C "$WT" rev-parse --abbrev-ref HEAD) || return 1
  work_is_landed "$branch"
}
# Native local-only landing: an unchanged copy (no task commits, even when its
# source history was later replaced), local ancestry, or every local commit
# having an identical patch id in local history (a squash or cherry-pick of a
# single commit). The local branch is the reservation's refs/heads source, or
# for a legacy origin-recorded reservation the local base/default branch.
teardown_native_local_landed() {
  local ref
  fm_git_worktree_unchanged_base "$STATE" "$ID" "$PROJ" && return 0
  ref=$(fm_git_worktree_field "$STATE/$ID.git-worktree" source_ref) || return 1
  case "$ref" in
    refs/heads/*) ;;
    *) ref=${BASE_BRANCH:-}; [ -n "$ref" ] || ref=$(default_branch) || return 1; ref="refs/heads/$ref" ;;
  esac
  git -C "$PROJ" show-ref --verify --quiet "$ref" || return 1
  fm_git_worktree_head_in_ref "$WT" "$ref"
}
# --retain-branch: the captain decided this ship's commits stay on its branch
# rather than landing through this task. Only the copy is retired: HEAD must be
# contained in the recorded branch= ref, and that commit is also pinned at
# refs/firstmate/retained-work/<id> so the work outlives a later branch delete.
# It never claims landing; the backlog note names the retained refs.
# state/<id>.retained keeps the project, mode, and branch so an approved
# bin/fm-merge-local.sh can still land the branch after the task record is gone.
teardown_native_branch_retained() {
  local branch tip head tmp
  branch=$(fm_meta_get "$META" branch) || return 1
  [ -n "$branch" ] && git check-ref-format --branch "$branch" >/dev/null 2>&1 || return 1
  tip=$(git -C "$PROJ" rev-parse --verify --quiet "refs/heads/$branch^{commit}") || return 1
  head=$(git -C "$WT" rev-parse --verify HEAD) || return 1
  git -C "$WT" merge-base --is-ancestor "$head" "$tip" || return 1
  fm_git_worktree_pin "$PROJ" "refs/firstmate/retained-work/$ID" "$head" || return 1
  tmp=$(mktemp "$STATE/.$ID.retained.XXXXXX") || return 1
  if ! printf 'project=%s\nmode=%s\nbranch=%s\n' "$PROJ" "$MODE" "$branch" > "$tmp" \
    || ! mv -f -- "$tmp" "$STATE/$ID.retained"; then
    rm -f -- "$tmp"
    return 1
  fi
  RETAINED_HEAD="refs/heads/$branch and refs/firstmate/retained-work/$ID at $head"
}
if [ "$RETAIN_BRANCH" = 1 ] && [ "$KIND" != ship ]; then
  echo 'REFUSED: --retain-branch applies only to native ship copies' >&2; exit 1
fi
# A Herdr close may reposition shared workspace order, so the whole
# destructive sequence below (worktree return, pane close, record removal)
# runs under the named-session presentation lock, acquired BEFORE anything is
# returned or erased: a contended lock refuses here while the isolated copy,
# every durable record, and the endpoint are all still intact for a plain
# rerun. An unresolvable lock path (for example an unreachable server) also
# refuses before any destructive step.
TEARDOWN_HERDR_SESSION=
TEARDOWN_HERDR_PANE=
if [ "$BACKEND" = herdr ]; then
  teardown_herdr_preflight_target "$T" "$ID" || exit 1
  fm_backend_herdr_parse_target "$T" || exit 1
  TEARDOWN_HERDR_SESSION=$FM_BACKEND_HERDR_SESSION
  TEARDOWN_HERDR_PANE=$FM_BACKEND_HERDR_PANE
fi

teardown_close_endpoint() {
  local current idle_pid
  current=$(status_current_line "$STATE/$ID.status" "$KIND")
  if [ "$(status_line_verb "$current")" = "done" ]; then
    idle_pid=$(teardown_idle_endpoint_pid) || exit 1
    if [ -n "$idle_pid" ]; then
      fm_control_record_worker_stop_locked "$META" || {
        echo "error: could not record the stop for finished task $ID; retaining its endpoint and copy" >&2
        exit 1
      }
    fi
  fi
  HERDR_PRESENTATION_JOURNAL="$STATE/$ID.herdr-presentation"
  HERDR_PRESENTATION_RETIRE_CANDIDATE=0
  HERDR_PRESENTATION_SESSION=
  HERDR_PRESENTATION_PANE=
  if [ "$BACKEND" = herdr ] \
     && { [ -e "$HERDR_PRESENTATION_JOURNAL" ] || [ -L "$HERDR_PRESENTATION_JOURNAL" ]; }; then
    fm_backend_source herdr || true
    HERDR_PRESENTATION_SESSION=$(meta_value "$META" herdr_session)
    HERDR_PRESENTATION_WORKSPACE=$(meta_value "$META" herdr_workspace_id)
    HERDR_PRESENTATION_PANE=$(meta_value "$META" herdr_pane_id)
    if [ -n "$HERDR_PRESENTATION_SESSION" ] \
       && [ -n "$HERDR_PRESENTATION_WORKSPACE" ] \
       && [ -n "$HERDR_PRESENTATION_PANE" ] \
       && [ "$T" = "$HERDR_PRESENTATION_SESSION:$HERDR_PRESENTATION_PANE" ] \
       && fm_backend_herdr_projection_endpoint_matches_journal \
         "$HERDR_PRESENTATION_SESSION" "$HERDR_PRESENTATION_WORKSPACE" \
         "$HERDR_PRESENTATION_JOURNAL" "$ID"; then
      HERDR_PRESENTATION_RETIRE_CANDIDATE=1
    fi
  fi

  if [ "$HERDR_PRESENTATION_RETIRE_CANDIDATE" = 1 ]; then
    # The presentation lock was acquired before entering cleanup; a
    # contended lock already refused this teardown while everything was intact.
    if teardown_herdr_session_lock_held "$HERDR_PRESENTATION_SESSION"; then
      # stderr is deliberately NOT discarded here. This is the highest-frequency
      # projected-close call site, and the helper's only stderr output is a real
      # warning - unverifiable workspace.move support, a refused focus-unsafe
      # close, an unconfirmed repositioned-workspace removal, or a failed exact
      # restore.
      # Swallowing them left a wrong active workspace with no operator-visible
      # signal at all. The close stays non-fatal exactly as before: the presence
      # gate below is what decides whether any durable record may be removed.
      fm_backend_herdr_projection_close_pane_focus_preserving \
        "$HERDR_PRESENTATION_SESSION" "$HERDR_PRESENTATION_PANE" || true
    else
      echo "warning: herdr presentation focus lock unavailable; refusing a concurrent focus-unsafe pane close" >&2
    fi
  elif [ "$BACKEND" = herdr ]; then
    if teardown_herdr_session_lock_held "$TEARDOWN_HERDR_SESSION"; then
      fm_backend_herdr_kill_serialized "$TEARDOWN_HERDR_SESSION" "$TEARDOWN_HERDR_PANE" 2>/dev/null || true
    else
      echo "warning: herdr session presentation lock path is unavailable; skipping the pane close rather than closing unlocked" >&2
    fi
  fi
  # A refused, skipped, or failed Herdr close must never erase a live task's
  # durable endpoint identity: unless the exact pane is confirmed gone, retain
  # every record and stop before any removal below so a later rerun can retry
  # the locked close. Only a structured not-found proves the pane gone; unknown
  # presence, missing or malformed endpoint identity, and missing confirmation
  # machinery all refuse.
  if [ "$BACKEND" = herdr ]; then
    fm_backend_source herdr || true
    if ! declare -F fm_backend_herdr_endpoint_confirmed_gone >/dev/null 2>&1; then
      echo "error: herdr endpoint confirmation is unavailable for $ID; retaining every durable task record" >&2
      exit 1
    fi
    if ! fm_backend_herdr_endpoint_confirmed_gone "$T"; then
      echo "error: herdr pane $T for $ID is not confirmed gone after its close was refused, skipped, or failed; retaining every durable task record - rerun teardown once the close can run under the session lock" >&2
      exit 1
    fi
  fi
}

# Work refusals retain every record. Only close a local endpoint whose
# childless shell is the sole possible process under the copy.
teardown_refuse_work() {
  local idle_pid
  case "$BACKEND" in
    herdr)
      if idle_pid=$(teardown_idle_endpoint_pid 2>/dev/null) && [ -n "$idle_pid" ] &&
         task_pids_under_roots "$WT" "$TASK_TMP" &&
         { [ -z "$TASK_PIDS" ] || [ "$TASK_PIDS" = "$idle_pid" ]; } &&
         [ "$(teardown_idle_endpoint_pid 2>/dev/null)" = "$idle_pid" ]; then
        teardown_close_endpoint
        echo 'teardown: closed the idle endpoint; preserving the copy and task records' >&2
      fi ;;
  esac
  exit 1
}

teardown_scout_finished() {
  [ "$(status_line_verb "$(status_current_line "$STATE/$ID.status" scout)")" = "done" ]
}

teardown_scout_archive_next_action() {
  local head base
  [ "$KIND" = scout ] &&
    [ "$ARCHIVE_SCOUT_HEAD" = 0 ] && [ -z "$NATIVE_SCOUT_TRACKED" ] &&
    teardown_scout_finished || return 0
  head=$(git -C "$WT" rev-parse --verify HEAD) || return 0
  base=$(fm_git_worktree_field "$STATE/$ID.git-worktree" base) || return 0
  if [ "$head" != "$base" ]; then
    printf 'next: preserve the moved scout HEAD and retry with --archive-scout-head\n' >&2
  fi
}

teardown_preserve_scout_scratch() {
  local scratch="$DATA/$ID/scratch" patches unmerged leftovers
  local diff_args=(--binary --no-color --no-ext-diff --no-textconv --unified=3
    --src-prefix=a/ --dst-prefix=b/ --ignore-submodules=none --submodule=short)
  unmerged=$(git -C "$WT" ls-files --unmerged) || return 1
  if [ -n "$unmerged" ]; then
    echo 'REFUSED: tracked scout scratch has unmerged paths; preserving the copy' >&2
    return 1
  fi
  if [ "${#PRESERVE_PATHS[@]}" = 0 ]; then
    leftovers=$(git -C "$WT" ls-files --others) || return 1
    if [ -n "$leftovers" ]; then
      echo 'REFUSED: tracked scout scratch has unclassified leftovers; preserving the copy' >&2
      native_leftover_next_action "$WT" scout-scratch
      return 1
    fi
  fi
  if [ -L "$DATA/$ID" ] || [ -L "$scratch" ] || ! mkdir -p -- "$scratch" ||
     ! patches=$(mktemp -d "$scratch/teardown.XXXXXX"); then
    echo "REFUSED: could not preserve tracked scout scratch under $scratch" >&2
    return 1
  fi
  if ! git -C "$WT" diff --cached "${diff_args[@]}" -- > "$patches/staged.patch" ||
     ! git -C "$WT" diff "${diff_args[@]}" -- > "$patches/unstaged.patch" ||
     { [ ! -s "$patches/staged.patch" ] && [ ! -s "$patches/unstaged.patch" ]; }; then
    rm -f -- "$patches/staged.patch" "$patches/unstaged.patch"
    rmdir -- "$patches"
    echo "REFUSED: could not preserve tracked scout scratch under $scratch" >&2
    return 1
  fi
  printf 'teardown: saved tracked scout scratch in %s\n' "$patches" >&2
  if { [ -s "$patches/unstaged.patch" ] && ! git -C "$WT" apply --reverse --whitespace=nowarn "$patches/unstaged.patch"; } ||
     { [ -s "$patches/staged.patch" ] && ! {
       git -C "$WT" update-index --refresh &&
         git -C "$WT" apply --reverse --index --whitespace=nowarn "$patches/staged.patch"
     }; }; then
    echo "REFUSED: could not reverse saved scout edits; retaining the copy and patches in $patches" >&2
    return 1
  fi
}

if [ "$WORKTREE_ALLOCATOR" = git ]; then
  NATIVE_JOURNALED_ROOTS=$(fm_git_worktree_preservation_paths "$DATA/$ID/preserved-artifacts") || {
    echo 'REFUSED: preservation journal is unreadable; retaining the copy and task records' >&2
    teardown_refuse_work
  }
  if [ "$KIND" = scout ] && [ -d "$WT" ]; then
    NATIVE_SCOUT_TRACKED=$(git -C "$WT" status --porcelain --untracked-files=no --ignore-submodules=none) || {
      echo 'REFUSED: scout copy status is unreadable; preserving the copy and task records' >&2
      teardown_refuse_work
    }
  fi
  if [ -d "$WT" ] &&
     NATIVE_GENERATED_ROOTS=$(fm_git_worktree_generated_roots "$WT" ${NATIVE_SCOUT_TRACKED:+scout-scratch} \
       ${PRESERVE_PATHS[@]+"${PRESERVE_PATHS[@]}"}); then
    while IFS= read -r NATIVE_GENERATED_ROOT; do
      [ -z "$NATIVE_GENERATED_ROOT" ] || PRESERVE_PATHS+=("$NATIVE_GENERATED_ROOT")
    done <<< "$NATIVE_GENERATED_ROOTS"
  fi
  while IFS= read -r NATIVE_JOURNALED_ROOT; do
    [ -n "$NATIVE_JOURNALED_ROOT" ] || continue
    NATIVE_PATH_KNOWN=0
    for NATIVE_PRESERVE_PATH in ${PRESERVE_PATHS[@]+"${PRESERVE_PATHS[@]}"}; do
      case "$NATIVE_JOURNALED_ROOT" in "$NATIVE_PRESERVE_PATH"|"$NATIVE_PRESERVE_PATH"/*) NATIVE_PATH_KNOWN=1 ;; esac
    done
    [ "$NATIVE_PATH_KNOWN" = 1 ] || PRESERVE_PATHS=("$NATIVE_JOURNALED_ROOT" ${PRESERVE_PATHS[@]+"${PRESERVE_PATHS[@]}"})
  done <<< "$NATIVE_JOURNALED_ROOTS"
  if [ -d "$WT" ] && [ -z "$NATIVE_SCOUT_TRACKED" ] &&
     [ "${#PRESERVE_PATHS[@]}" = 0 ] && ! fm_git_worktree_clean "$WT"; then
    native_leftover_next_action "$WT"
    teardown_refuse_work
  fi
fi
if [ -n "$SIBLING_PR" ] && [ -d "$WT" ] && ! sibling_pr_landed; then
  echo 'REFUSED: exact sibling PR landing is not proven; preserving copy' >&2
  teardown_refuse_work
fi

NATIVE_PROOF_ACCEPTED=0
if [ "$WORKTREE_ALLOCATOR" = git ]; then
  if [ -n "$SIBLING_PR" ]; then
    NATIVE_LANDING_CHECK=(sibling_pr_landed)
  elif [ "$RETAIN_BRANCH" = 1 ]; then
    NATIVE_LANDING_CHECK=(teardown_native_branch_retained)
  elif [ "$KIND" = ship ] && [ "$MODE" = local-only ]; then
    NATIVE_LANDING_CHECK=(teardown_native_local_landed)
  elif [ "$KIND" = ship ]; then
    NATIVE_LANDING_CHECK=(teardown_native_pr_landed)
  fi
  SCOUT_ARCHIVE_HEAD=
  if [ "$ARCHIVE_SCOUT_HEAD" = 1 ]; then
    if [ ! -s "$REPORT" ] || [ -L "$REPORT" ]; then
      echo 'REFUSED: scout archive requires a written report in task data; preserving the copy' >&2
      teardown_refuse_work
    fi
    if ! teardown_scout_finished; then
      echo 'REFUSED: scout has not reported completion; preserving the copy' >&2
      teardown_refuse_work
    fi
    if [ -d "$WT" ]; then
      SCOUT_BASE=$(fm_git_worktree_field "$STATE/$ID.git-worktree" base) || teardown_refuse_work
      SCOUT_ARCHIVE_HEAD=$(git -C "$WT" rev-parse --verify HEAD) || teardown_refuse_work
      [ "$SCOUT_ARCHIVE_HEAD" != "$SCOUT_BASE" ] || SCOUT_ARCHIVE_HEAD=
    fi
  fi
  if [ -n "$NATIVE_SCOUT_TRACKED" ]; then
    if ! teardown_scout_finished; then
      echo 'REFUSED: scout has tracked edits and has not reported completion; preserving the copy' >&2
      teardown_refuse_work
    fi
    if ! fm_git_worktree_unchanged_base "$STATE" "$ID" "$PROJ"; then
      echo 'REFUSED: scout with tracked edits is not proven to be at its recorded base; preserving the copy' >&2
      teardown_refuse_work
    fi
  fi
  if [ -d "$WT" ] && { [ -n "$SCOUT_ARCHIVE_HEAD$NATIVE_SCOUT_TRACKED" ] || [ "${#PRESERVE_PATHS[@]}" -gt 0 ]; }; then
    if [ -z "$SCOUT_ARCHIVE_HEAD" ] &&
       ! fm_git_worktree_landed "$STATE" "$ID" "$FM_HOME" "$PROJ" "$WT" \
         "${NATIVE_LANDING_CHECK[@]+"${NATIVE_LANDING_CHECK[@]}"}"; then
      teardown_scout_archive_next_action
      teardown_refuse_work
    fi
    teardown_close_endpoint
    task_pids_under_roots "$WT" || { echo 'REFUSED: cannot prove native copy is process-free; nothing preserved' >&2; exit 1; }
    stop_owned_browser_mcp "$WT" || { echo 'REFUSED: native copy still has processes; nothing preserved' >&2; exit 1; }
    if [ -n "$NATIVE_SCOUT_TRACKED" ]; then
      teardown_preserve_scout_scratch || exit 1
    fi
    if [ "${#PRESERVE_PATHS[@]}" -gt 0 ] && ! fm_git_worktree_preserve "$WT" "$DATA/$ID/preserved-artifacts" "${PRESERVE_PATHS[@]}"; then
      echo "REFUSED: leftover cleanup did not finish; the copy and task records remain" >&2
      [ "${FM_GIT_WORKTREE_UNCOVERED:-0}" = 0 ] || native_leftover_next_action "$WT"
      exit 1
    fi
    if [ -n "$SCOUT_ARCHIVE_HEAD" ] &&
       ! fm_git_worktree_archive_scout_head "$WT" "$DATA/$ID" "$SCOUT_ARCHIVE_HEAD" "$SCOUT_BASE"; then
      echo 'REFUSED: could not archive and return the scout copy to its recorded base; preserving the copy and task records' >&2
      exit 1
    fi
  fi
  if ! fm_git_worktree_safe "$STATE" "$ID" "$FM_HOME" "$PROJ" "$WT" \
    "${NATIVE_LANDING_CHECK[@]+"${NATIVE_LANDING_CHECK[@]}"}"; then
    teardown_scout_archive_next_action
    teardown_refuse_work
  fi
  NATIVE_PROOF_ACCEPTED=1
fi

if [ -d "$WT" ]; then
  if validate_worktree_teardown_safety; then
    :
  else
    safety_rc=$?
    if [ "$safety_rc" -eq "$TEARDOWN_WORKTREE_SAFETY_LOCK_BLOCKED" ]; then
      cleanup_stale_lock_for_safety_check "$WT" || exit 1
      validate_worktree_teardown_safety || teardown_refuse_work
    else
      teardown_refuse_work
    fi
  fi
fi

BACKLOG_CLOSED=0
BACKLOG_TRANSITION=$TEARDOWN_BACKLOG_TRANSITION
BACKLOG_TRANSITION_FLAGS=()
[ "$BACKLOG_TRANSITION" = close ] || BACKLOG_TRANSITION_FLAGS=(--retain)
BACKLOG_SKIP_REASON=
if [ "$TEARDOWN_BACKLOG_APPLIES" = 1 ]; then
  backlog_done_args || {
    echo "error: the pending backlog $BACKLOG_TRANSITION for $ID is not replayable; refusing destructive teardown" >&2
    exit 1
  }
# Roll the accepted legacy incarnation's stamp back to the record's exact
# pre-stamp bytes. Uses perl - already in the teardown lifecycle's curated PATH
# (truncate is not, and is absent on stock macOS) - and verifies the restored
# size before reporting success, so a rollback that cannot be proven complete
# is reported as not rolled back.
teardown_legacy_stamp_rollback() {
  [ "$TEARDOWN_LEGACY_PRESTAMP_SIZE" -gt 0 ] 2>/dev/null || return 1
  perl -e 'truncate($ARGV[0], $ARGV[1]) or exit 1' -- \
    "$META" "$TEARDOWN_LEGACY_PRESTAMP_SIZE" || return 1
  [ "$(wc -c < "$META" | tr -d ' ')" = "$TEARDOWN_LEGACY_PRESTAMP_SIZE" ]
}

  # The accepted legacy incarnation is stamped under the meta lock already
  # held, right before the close marker binds to it: every refusal above leaves
  # the record byte-identical, and every later replay reads the same stamped
  # token the marker carries. A failed close-marker write rolls the stamp back
  # to the record's pre-stamp bytes, so a retried teardown re-runs the
  # dead-or-agent-less endpoint gate instead of sailing past it on a stamp the
  # abandoned attempt left behind.
  if [ "$TEARDOWN_LEGACY_ACCEPTED" = 1 ] && [ -z "$TEARDOWN_LEGACY_RETAINED_STAMP" ]; then
    TEARDOWN_LEGACY_PRESTAMP_SIZE=$(wc -c < "$META" | tr -d ' ')
    TEARDOWN_LEGACY_STAMP_FAILED=
    if [ -s "$META" ] && [ -n "$(tail -c 1 -- "$META" 2>/dev/null)" ]; then
      printf '\n' >> "$META" || TEARDOWN_LEGACY_STAMP_FAILED=newline
    fi
    if [ -z "$TEARDOWN_LEGACY_STAMP_FAILED" ]; then
      printf 'spawn_gen=%s\n' "$TEARDOWN_META_SPAWN_GEN" >> "$META" \
        || TEARDOWN_LEGACY_STAMP_FAILED=append
    fi
    if [ -z "$TEARDOWN_LEGACY_STAMP_FAILED" ] \
       && ! fm_backlog_meta_spawn_gen "$META" "$STATE"; then
      TEARDOWN_LEGACY_STAMP_FAILED=validate
    fi
    if [ -n "$TEARDOWN_LEGACY_STAMP_FAILED" ]; then
      teardown_legacy_stamp_rollback \
        || echo "error: the legacy incarnation stamp on $ID's record could not be rolled back; re-run teardown with --legacy-record after reconciling its endpoint" >&2
      if [ "$TEARDOWN_LEGACY_STAMP_FAILED" = validate ]; then
        echo "error: the stamped legacy incarnation does not validate for $ID ($FM_BACKLOG_TRANSITION_ERROR); refusing destructive teardown" >&2
      else
        echo "error: could not stamp the accepted legacy incarnation into task $ID's record; refusing destructive teardown" >&2
      fi
      exit 1
    fi
  fi
  BACKLOG_CLOSED=1
  META_SPAWN_GEN=$TEARDOWN_META_SPAWN_GEN
  if ! fm_backlog_close_marker_write "$STATE" "$ID" "$DATA" "$META_SPAWN_GEN" \
      "${BACKLOG_TRANSITION_FLAGS[@]+"${BACKLOG_TRANSITION_FLAGS[@]}"}" \
      "${BACKLOG_DONE_ARGS[@]+"${BACKLOG_DONE_ARGS[@]}"}"; then
    if [ "$TEARDOWN_LEGACY_ACCEPTED" = 1 ] && [ -z "$TEARDOWN_LEGACY_RETAINED_STAMP" ] \
       && teardown_legacy_stamp_rollback; then
      echo "error: the pending backlog $BACKLOG_TRANSITION for $ID could not be recorded ($FM_BACKLOG_TRANSITION_ERROR); the accepted legacy incarnation was rolled back, retaining every durable task record" >&2
    else
      echo "error: the pending backlog $BACKLOG_TRANSITION for $ID could not be recorded ($FM_BACKLOG_TRANSITION_ERROR); retaining every durable task record" >&2
      if [ "$TEARDOWN_LEGACY_ACCEPTED" = 1 ] && [ -z "$TEARDOWN_LEGACY_RETAINED_STAMP" ]; then
        echo "error: the legacy incarnation stamp on $ID's record could not be rolled back; re-run teardown with --legacy-record after reconciling its endpoint" >&2
      fi
    fi
    exit 1
  fi
else
  BACKLOG_SKIP_REASON=$TEARDOWN_BACKLOG_SKIP_REASON
fi

# Every landed/discard-work refusal above has now passed. Native cleanup closes
# only its recorded agent-free endpoint and never reaps foreign processes.
if [ "$KIND" = ship ] && [ -e "$CONFIG/pipeline-spend" ]; then
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" FM_DATA_OVERRIDE="$DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$SCRIPT_DIR/fm-pipeline-spend.sh" record "$ID" >/dev/null \
    || echo "warning: could not record $ID's no-mistakes pipeline spend; cleanup continues" >&2
fi

# teardown_herdr_journal_orphaned: true when the task's own journal names
# nothing the session-start sweep could still close - a version 1 attempt whose
# token-bearing projected workspace is confirmed gone, or a version 2 binding of
# exactly the recorded pane this teardown proves gone. Unreadable, malformed, or
# otherwise-bound journals, and a version 1 workspace still present or
# unreadable, are not orphans.
teardown_herdr_journal_orphaned() {
  fm_backend_source herdr || return 1
  fm_backend_herdr_projection_journal_snapshot "$HERDR_PRESENTATION_JOURNAL" "$ID" || return 1
  if [ "$FM_BACKEND_HERDR_JOURNAL_VERSION" = 1 ]; then
    fm_backend_herdr_projection_token_workspace_gone \
      "$TEARDOWN_HERDR_SESSION" "$HERDR_PRESENTATION_JOURNAL" "$ID"
  else
    [ "$FM_BACKEND_HERDR_JOURNAL_SESSION:$FM_BACKEND_HERDR_JOURNAL_PANE_ID" = "$T" ]
  fi
}
teardown_close_endpoint
if [ "$HERDR_PRESENTATION_RETIRE_CANDIDATE" = 1 ]; then
  if [ "$(fm_backend_herdr_pane_agent_state "$HERDR_PRESENTATION_SESSION" "$HERDR_PRESENTATION_PANE")" = dead ]; then
    rm -f "$HERDR_PRESENTATION_JOURNAL"
  else
    echo "warning: exact herdr task-pane close could not be confirmed for $ID; retaining the presentation journal and attempting no workspace cleanup" >&2
  fi
elif [ "$BACKEND" = herdr ] \
     && { [ -e "$HERDR_PRESENTATION_JOURNAL" ] || [ -L "$HERDR_PRESENTATION_JOURNAL" ]; }; then
  echo "warning: herdr presentation journal for $ID was not retired by its close; no workspace cleanup was attempted" >&2
fi

if [ "$WORKTREE_ALLOCATOR" = git ]; then
  if [ -d "$WT" ]; then
    task_pids_under_roots "$WT" || { echo 'REFUSED: cannot prove native copy is process-free' >&2; exit 1; }
    stop_owned_browser_mcp "$WT" || { echo 'REFUSED: native copy still has processes; preserving it' >&2; exit 1; }
  fi
  fm_git_worktree_remove "$STATE" "$ID" "$FM_HOME" "$PROJ" "$WT" \
    "${NATIVE_LANDING_CHECK[@]+"${NATIVE_LANDING_CHECK[@]}"}" || exit 1
fi

fm_backend_clear_transition "$BACKEND" "$STATE" "$T" || true
# Remove the per-task temp root (/tmp/fm-<id>/, incl. its gotmp/) recorded by spawn.
# Read before the state-file rm below; empty (pre-fix tasks without tasktmp=) is a no-op.
[ -n "$TASK_TMP" ] && rm -rf "$TASK_TMP"
# Retire only this Firstmate home's launch namespace. Its never-reused per-spawn
# files leave the equal task-id namespace of every other home untouched.
teardown_launch_home_token() {
  local home=$1 root hash
  root=$(cd "$home" 2>/dev/null && pwd -P) || root=$home
  if command -v shasum >/dev/null 2>&1; then
    hash=$(printf '%s' "$root" | shasum -a 256 | awk '{print $1}')
  elif command -v sha256sum >/dev/null 2>&1; then
    hash=$(printf '%s' "$root" | sha256sum | awk '{print $1}')
  else
    return 1
  fi
  case "$hash" in
    *[!0-9a-fA-F]*|'') return 1 ;;
  esac
  printf '%s' "$hash"
}
LAUNCH_HOME_TOKEN=$(teardown_launch_home_token "$FM_HOME") || LAUNCH_HOME_TOKEN=
if [ -n "$LAUNCH_HOME_TOKEN" ]; then
  rm -rf "/tmp/fm-$ID+$LAUNCH_HOME_TOKEN"
fi
remove_pr_poll_artifacts "$STATE" "$ID" || exit 1
retire_busy_state "$STATE" "$ID" "$BUSY_GEN" || exit 1
# Opt-in fleet activity ledger (docs/fleet-ledger.md), before the status log is
# retired so its last lines are captured; off costs one file test.
[ ! -e "$CONFIG/fleet-ledger" ] || FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE FM_CONFIG_OVERRIDE=$CONFIG "$SCRIPT_DIR/fm-fleet-ledger.sh" cleaned_up "$ID" || true
status_retire_presentation_task "$STATE" "$ID" || exit 1
fm_wake_queue_prune_task "$STATE" "$ID" "$T" 2>/dev/null || true
rm -f "$STATE/$ID.turn-ended" "$STATE/$ID.progress" \
  "$STATE/$ID.quota-failover" \
  "$(fm_wake_signal_seen_path "$STATE" "$STATE/$ID.turn-ended")" \
  "$STATE/$ID.pi-ext.ts" "$STATE/$ID.omp-ext.ts" \
  "$STATE/$ID.control-relaunch" "$STATE/$ID.control-relaunch.meta-prior" \
  "$STATE/$ID.control-relaunch.brief-prior" "$STATE/$ID.control-relaunch.note" \
  "$STATE/$ID.reconcile-nudged" \
  "$STATE/$ID.claude-settings.json" \
  "$STATE/.secondmate-relaunch-$ID" "$STATE/.secondmate-relaunch-bound-$ID"
# The steering inbox (bin/fm-task-inbox-lib.sh) is runtime state for the
# retired endpoint; its removal follows the retirement proofs above and does
# not attest that every unhandled steer was implemented.
# state/<id>.git-hooks is the spawn-owned commit-msg strip directory, left
# read-only by its installer.
chmod u+w "$STATE/$ID.git-hooks" 2>/dev/null || true
rm -rf "$STATE/$ID.inbox" "$STATE/$ID.git-hooks"
# A presentation journal the close path left behind is orphaned once the
# recorded pane is proven gone (the Herdr gate above) unless it still names a
# live projected workspace - a version 2 binding of some other pane, or a
# version 1 attempt whose token-bearing workspace is still present - which the
# session-start sweep alone may judge (header).
if [ -e "$HERDR_PRESENTATION_JOURNAL" ] || [ -L "$HERDR_PRESENTATION_JOURNAL" ]; then
  if teardown_herdr_journal_orphaned; then
    rm -f "$HERDR_PRESENTATION_JOURNAL"
  else
    echo "warning: retaining herdr presentation journal for $ID; it still names a projected workspace the session-start sweep owns, not the closed endpoint" >&2
  fi
fi
# The record is gone, so the backlog must not still show this task in flight
# when teardown reports success. Still under this task's meta lock, so a steer
# racing the same id stays serialized exactly as it was before. A captain-held
# row takes the retain transition here instead of the close: same record, same
# ordering, the row returns to Queued with its deliverable recorded.
if [ "$BACKLOG_CLOSED" = 1 ]; then
  BACKLOG_CLOSE_MARKER=$(fm_backlog_close_marker_path "$STATE" "$ID") || exit 1
  if ! fm_backlog_atomic_transition "$BACKLOG_TRANSITION" "$STATE/$ID.meta" "$BACKLOG_CLOSE_MARKER" \
      "$DATA" "$ID" "$STATE" "${BACKLOG_DONE_ARGS[@]+"${BACKLOG_DONE_ARGS[@]}"}"; then
    fm_lock_release "$META_LOCK"
    META_LOCK_HELD=0
    if [ "$BACKLOG_TRANSITION" = retain ]; then
      echo "error: $ID's endpoint and local copy are cleaned up, but its captain-held backlog item could not be returned to Queued atomically ($FM_BACKLOG_TRANSITION_ERROR); the pending retention is recorded and the next session start retries it" >&2
    else
      echo "error: $ID's endpoint and local copy are cleaned up, but its backlog item could not be closed atomically ($FM_BACKLOG_TRANSITION_ERROR); the pending close is recorded and the next session start retries it" >&2
    fi
    exit 1
  fi
elif [ "$KIND" = secondmate ] && [ ! -e "$STATE" ] && [ ! -L "$STATE" ]; then
  # A nested remote retirement can keep its route record inside the home being
  # removed. remove_firstmate_home above already performed that physical
  # deletion; do not turn its confirmed absence into a false cleanup failure.
  :
else
  if [ "$WORKTREE_ALLOCATOR" = git ]; then
    if ! fm_backlog_meta_spawn_gen "$META" "$STATE" \
       || ! fm_backlog_close_marker_write "$STATE" "$ID" "$DATA" "$FM_BACKLOG_META_SPAWN_GEN" --remove; then
      echo "error: native task retirement could not be recorded: $FM_BACKLOG_TRANSITION_ERROR" >&2
      exit 1
    fi
  fi
  if ! fm_backlog_atomic_transition remove "$STATE/$ID.meta" "task record" "$STATE"; then
    fm_lock_release "$META_LOCK"
    META_LOCK_HELD=0
    echo "error: $ID's endpoint and local copy are cleaned up, but its task record could not be removed ($FM_BACKLOG_TRANSITION_ERROR)" >&2
    exit 1
  fi
fi
if [ "$WORKTREE_ALLOCATOR" = git ]; then
  fm_backlog_close_marker_clear "$STATE" "$ID" || exit 1
fi
fm_lock_release "$META_LOCK"
META_LOCK_HELD=0
if [ "$KIND" != scout ] && [ "$KIND" != secondmate ] && [ "$MODE" != local-only ]; then
  "$FM_ROOT/bin/fm-fleet-sync.sh" "$PROJ" || true
fi
# A secondmate retirement may remove the home containing an overridden control
# state directory. Do not let the side-band refresh recreate that retired home.
if [ "$TEARDOWN_LEGACY_ACCEPTED" = 1 ]; then
  echo "teardown $ID complete (window ${T:-none}, worktree $WT, legacy record accepted without spawn_gen: endpoint $TEARDOWN_LEGACY_ENDPOINT, incarnation $TEARDOWN_META_SPAWN_GEN)"
else
  echo "teardown $ID complete (window ${T:-none}, worktree $WT)"
fi
backlog_refresh_reminder
