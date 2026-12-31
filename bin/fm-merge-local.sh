#!/usr/bin/env bash
# Perform the approved local merge for a local-only ship task: fast-forward the
# project's default branch to the crewmate's immutable ship branch recorded in
# state/<task-id>.meta ("fm/<id>" for records created before that field existed).
#
# This is firstmate's merge gate-action (the captain's merge authority applied
# locally instead of via a GitHub PR). It is the one sanctioned exception to hard
# rule #1 "never run state-changing git in projects/", and it is narrow: it only
# runs for mode=local-only tasks, after the supervisor evaluates current landing
# authority under .agents/skills/ship-landing/SKILL.md, and only as a clean
# fast-forward - it refuses a diverged branch
# and tells you to have the crewmate rebase. See AGENTS.md prime directives,
# project management, and task lifecycle.
# The task's existing per-task control lock serializes the captain-hold check
# through that fast-forward. A still-held or unreadable row refuses before the
# merge, so a captain approval must be recorded as an `answer --release` before
# this entrypoint is invoked. The lock ends after the fast-forward and its
# terminal presentation receipt;
# docs/captain-hold-lifecycle.md owns the accepted merge-to-cleanup residual.
# A task whose cleanup kept its branch (bin/fm-teardown.sh --retain-branch) has
# no task record; its state/<id>.retained record stands in under the same
# guards, and a successful landing removes it.
# --proactive uses the active proactive policy's standing approval within the
# ship-landing authority order. Explicit
# task restrictions and validation/scope judgments remain the supervisor's
# responsibility; a done declaration alone is not test evidence. This path
# requires a reconciled done declaration and a clean worker at the ship head.
# It rechecks config/proactive under the toggle's lock and
# holds that lock through the synchronous fast-forward; off/malformed refuses.
# Without --proactive, existing explicit/standing/registry authority is unchanged.
# Usage: fm-merge-local.sh <task-id> [--proactive]
set -eu

case "${1:-}" in
  --help-full) sed -n '2,${/^#/!q;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
  -h|--help)
    cat <<'HELP'
Usage: fm-merge-local.sh TASK_ID [--proactive]
Flags:
  --proactive   Recheck and lock active proactive approval through merge.
                Requires reconciled completion and a clean worker at HEAD.

Fast-forward the default branch for an approved local-only ship.
Evaluate landing authority before invoking this command.
A done declaration alone does not establish validation or approval.
Resolve any captain hold with answer --release before merging.
The recorded ship branch or retained record identifies the source.
Divergence refuses the merge. Have the worker rebase first.
No pull request is merged by this command.
  -h, --help   Quick reference
  --help-full  Full contract
HELP
    exit 0 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || ! fm_pr_task_id_valid "$1"; then
  echo "error: invalid local merge request" >&2
  exit 2
fi
ID=$1
PROACTIVE=false
if [ "$#" -eq 2 ]; then
  [ "$2" = --proactive ] || { echo "error: invalid local merge option: $2" >&2; exit 2; }
  PROACTIVE=true
fi
fm_backlog_directory_present "$STATE" "state directory" || {
  echo "error: local merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
META="$STATE/$ID.meta"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
"$FM_ROOT/bin/fm-guard.sh" || true

RETAINED="$STATE/$ID.retained"
if [ ! -e "$META" ] && [ -f "$RETAINED" ] && [ ! -L "$RETAINED" ]; then META=$RETAINED; fi
[ -f "$META" ] || { echo "error: no meta for task $ID at $META" >&2; exit 1; }
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: local merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
MERGE_EXPECTED_SPAWN_GEN=$FM_BACKLOG_META_SPAWN_GEN

MERGE_CONTROL_LOCK=
PROACTIVE_LOCK=
merge_control_cleanup() {
  [ -z "$PROACTIVE_LOCK" ] || fm_lock_release "$PROACTIVE_LOCK" || true
  [ -z "$MERGE_CONTROL_LOCK" ] || fm_lock_release "$MERGE_CONTROL_LOCK" || true
}
trap merge_control_cleanup EXIT
MERGE_CONTROL_LOCK="$STATE/.control-$ID.lock"
fm_lock_acquire_wait "$MERGE_CONTROL_LOCK"
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: task $ID changed while waiting to merge; refusing: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
if [ "$FM_BACKLOG_META_SPAWN_GEN" != "$MERGE_EXPECTED_SPAWN_GEN" ]; then
  echo "error: task $ID changed incarnation while waiting to merge; refusing" >&2
  exit 1
fi

PROJ=$(grep '^project=' "$META" | cut -d= -f2-)
MODE=$(grep '^mode=' "$META" | cut -d= -f2- || true)
[ "$MODE" = local-only ] || { echo "error: task $ID is mode=$MODE, not local-only; merge PR tasks with bin/fm-pr-merge.sh <id> <PR url> after approval" >&2; exit 1; }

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

BRANCH=$(grep '^branch=' "$META" | cut -d= -f2- || true)
[ -n "$BRANCH" ] || BRANCH="fm/$ID"
if ! git check-ref-format --branch "$BRANCH" >/dev/null 2>&1; then
  echo "error: task $ID has an invalid recorded ship branch '$BRANCH'" >&2
  exit 1
fi
git -C "$PROJ" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null || { echo "error: branch $BRANCH does not exist in $PROJ" >&2; exit 1; }

DEFAULT=$(default_branch) || { echo "error: cannot determine default branch for $PROJ; expected origin/HEAD, main, or master" >&2; exit 1; }

# The project's main checkout must be on its default branch and clean, so the
# fast-forward lands predictably (firstmate never writes here otherwise).
cur=$(git -C "$PROJ" symbolic-ref --short HEAD 2>/dev/null || echo "")
[ "$cur" = "$DEFAULT" ] || { echo "error: $PROJ is on '$cur', expected default branch '$DEFAULT'; cannot merge safely" >&2; exit 1; }
if [ -n "$(git -C "$PROJ" status --porcelain 2>/dev/null | head -1)" ]; then
  echo "error: $PROJ has a dirty working tree; refusing to merge into it" >&2
  exit 1
fi

# Clean fast-forward only: DEFAULT must be an ancestor of BRANCH.
if ! git -C "$PROJ" merge-base --is-ancestor "$DEFAULT" "$BRANCH"; then
  echo "REFUSED: $BRANCH is not a fast-forward of $DEFAULT (it has diverged)." >&2
  echo "Have the crewmate rebase $BRANCH onto $DEFAULT, then retry." >&2
  exit 1
fi

before=$(git -C "$PROJ" rev-parse --short "$DEFAULT")
MERGE_HEAD=$(git -C "$PROJ" rev-parse --verify "refs/heads/$BRANCH")
if [ "$PROACTIVE" = true ]; then
  READY_LINE=$(status_current_line "$STATE/$ID.status" ship)
  [ "$(status_line_verb "$READY_LINE")" = 'done' ] || {
    echo "error: proactive local merge requires a reconciled done declaration; validation failures and decision waits must be resolved" >&2
    exit 1
  }
  WORKTREE=$(awk '/^worktree=/{n++; value=substr($0,10)} END{if(n==1) print value}' "$META")
  SHIP_HEAD=$MERGE_HEAD
  WORKER_HEAD=$(git -C "$WORKTREE" rev-parse --verify HEAD 2>/dev/null || true)
  [ "$WORKER_HEAD" = "$SHIP_HEAD" ] && [ -z "$(git -C "$WORKTREE" status --porcelain 2>/dev/null)" ] || {
    echo "error: proactive local merge requires a clean worker copy at the exact ship head" >&2
    exit 1
  }
fi
hold_status=0
FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
  "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent || hold_status=$?
case "$hold_status" in
  0)
    echo "error: task $ID is still held for the captain; release it before merging" >&2
    exit 1
    ;;
  1|3) ;;
  *)
    echo "error: could not determine whether task $ID is still held for the captain; refusing to merge" >&2
    exit 1
    ;;
esac
if [ "$PROACTIVE" = true ]; then
  if [ "$("$SCRIPT_DIR/fm-proactive.sh" status)" != 'PROACTIVE MODE: on' ]; then
    echo 'error: proactive local merge refused: mode is off at action time' >&2
    exit 1
  fi
  PROACTIVE_LOCK="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/.proactive.lock"
  fm_lock_acquire_wait "$PROACTIVE_LOCK"
  if [ "$("$SCRIPT_DIR/fm-proactive.sh" status)" != 'PROACTIVE MODE: on' ]; then
    echo 'error: proactive local merge refused: mode is off at action time' >&2
    exit 1
  fi
fi
merge_status=0
git -C "$PROJ" merge --ff-only "$MERGE_HEAD" >/dev/null || merge_status=$?
[ -z "$PROACTIVE_LOCK" ] || fm_lock_release "$PROACTIVE_LOCK" || true
PROACTIVE_LOCK=
[ "$merge_status" -eq 0 ] || exit "$merge_status"
# The synchronous caller observed this ready outcome by landing it. Record its
# presentation before a later inactive scan can ask for the same report again.
FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-inactive-reconcile.sh" \
  presented-current "$ID" || printf 'actionable: local merge landed but its presentation receipt could not be recorded\n' >&2
fm_lock_release "$MERGE_CONTROL_LOCK" || true
MERGE_CONTROL_LOCK=
[ "$META" != "$RETAINED" ] || rm -f -- "$RETAINED"
after=$(git -C "$PROJ" rev-parse --short "$DEFAULT")
# Opt-in fleet activity ledger (docs/fleet-ledger.md); off costs one file test.
[ ! -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/fleet-ledger" ] || FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE "$SCRIPT_DIR/fm-fleet-ledger.sh" merged "$ID" local || true
echo "merged $BRANCH into local $DEFAULT ($before -> $after) in $PROJ"
