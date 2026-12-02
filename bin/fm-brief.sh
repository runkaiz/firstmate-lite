#!/usr/bin/env bash
# Scaffold a ship or scout brief at
# data/<task-id>/brief.md under the active firstmate home.
# For ordinary tasks, the standard Setup/Rules/Definition-of-done contract is
# filled in. Ship and scout `# Task` sections have two subsections Firstmate
# fills before dispatch: `{TASK}` under `## Captain's intent` (the captain's
# own ask plus the context needed to read it, including the substance of any
# report, decision, or PR the ask refers to, without added speaker labels or
# direct address) and `{FIRSTMATE_SPEC}`
# under `## Firstmate spec` (build instructions, which are never the captain's
# intent). bin/fm-dod-lib.sh owns the no-mistakes `--intent` contract those
# subsections feed; bin/fm-spawn.sh refuses leftover placeholders and a
# `## Captain's intent` line opening with a Captain label or address. Firstmate may adjust other
# sections when the task genuinely deviates (e.g. working an existing external
# PR instead of shipping a new one).
# --delivery-surface <internal-only|product-facing|mixed|unknown> records the
# per-task semantic intake result (default unknown); never infer it from paths.
# bin/fm-delivery-record.py owns the conditional PR record and trust limits.
# Usage: fm-brief.sh <task-id> <repo-name> --mode <no-mistakes|direct-PR|local-only> [--delivery-surface <internal-only|product-facing|mixed|unknown>] [--branch-prefix <prefix>] [--base-branch <branch>] [--machine <label>] [--herdr-lab] [--intent-file <path>] [--spec-file <path>] [--quote <report-path>#<heading> ...]
#        fm-brief.sh <task-id> <repo-name> --scout [--base-branch <branch>] [--herdr-lab] [--intent-file <path>] [--spec-file <path>] [--quote <report-path>#<heading> ...]
# --intent-file and --spec-file fill `## Captain's intent` and `## Firstmate
# spec` from readable regular files instead of leaving `{TASK}` and
# `{FIRSTMATE_SPEC}` to hand-edit. Before anything is written, a blank file, a
# body the brief heading reader would not read back unchanged (such as a level
# 1-2 heading that would end the subsection), and an intent line bin/fm-spawn.sh
# would refuse as a Captain label or address stop the scaffold.
# --quote is repeatable and embeds a named Markdown section verbatim under
# "# Source quotes", outside captain intent and Firstmate specification.
# Quote the whole argument in the shell; paths are relative to the caller's
# current directory and recorded as absolute paths so workers can find them.
# Split the selector at the last #; match unique ATX heading text exactly
# (case-sensitive, levels 1-6, optional closing hashes), ignoring fenced examples.
# Setext headings and slug selectors are unsupported.
# Include the original heading through the next unfenced heading of the same
# or higher level (exclusive), or EOF, preserving UTF-8 bytes and line endings.
# Sources must be readable regular UTF-8 files without NUL bytes.
# Missing or ambiguous headings refuse before writing; content is never truncated.
# Quotes use Markdown fences longer than any backtick run in their content.
# An EOF without a newline gets a separating newline before the closing fence.
# bin/fm-brief-quote.py implements this source-quote contract.
# Python 3.9+ is required only when --quote is used.
#   --scout writes the scout contract instead: the deliverable is a report at
#   data/<task-id>/report.md (no branch, no push, no PR) and the worktree is scratch.
#   It offers the Lavish review loop only when `fm-bootstrap.sh lavish-compatible`
#   confirms the legacy board-compatibility floor; otherwise it asks for a text report.
#   --herdr-lab is mandatory when the task will issue Herdr lifecycle commands.
#   It adds the hard isolation contract backed by bin/fm-herdr-lab.sh.
#   The flag stays explicit even with section-file input: task prose and the
#   caller-supplied repo string do not select the isolation contract.
#   Briefs made without it carry a loud declaration so an
#   omitted contract cannot be silent.
# For ship tasks, --mode is REQUIRED and shapes the definition of done. Firstmate
# resolves it per task at intake (AGENTS.md section 7); data/projects.md holds the
# captain's standing posture as context, and this script never reads it:
#   no-mistakes  implement -> /no-mistakes pipeline -> PR -> configured merge authority
#   direct-PR    implement -> push + open PR via gh (no pipeline) -> configured merge authority
#   local-only   implement on branch, stop and report "ready in branch" (no push/PR);
#                the configured merge authority approves, firstmate merges to local main
# no-mistakes-prod-only is a registry policy, not a task mode; resolve it to one of
# the three concrete modes at intake before calling this script.
# --branch-prefix <prefix> optionally overrides the ship branch's "fm/" prefix, so
# the resolved branch is "<prefix><task-id>" instead of the default "fm/<task-id>".
# Pass an empty prefix ("--branch-prefix ''") for a bare "<task-id>" branch, or a
# conventional prefix such as "fix/" - useful for a third-party project that does
# not use this tooling and should not see an "fm/"-branded branch or PR. Defaults
# to "fm/" when omitted, so every existing installation's branch names are
# unchanged. Like --mode, this script never reads data/projects.md for it: the
# registry's optional "branch=<prefix>" annotation (bin/fm-project-mode.sh's
# header owns that format and its --branch-prefix query) is the captain's
# standing per-project preference, and firstmate resolves it per task at intake
# and passes the explicit flag. Refused on --scout, which makes no branch.
# --base-branch <branch> starts the task from origin's <branch> instead of the
# repository default, for work that belongs on a named integration, feature, or
# release branch. It writes a "Base branch: <branch>" line under `# Setup`, which
# bin/fm-spawn.sh requires to agree with the same --base-branch it is passed to
# choose the copy's starting point, and a ship's
# Definition of done then targets that branch with its pull request.
# bin/fm-dod-lib.sh's fm_base_branch_valid owns which deliveries accept one.
# --forge accepts only none; alternate hosting integrations are unsupported.
# --machine <label> scaffolds a remote worker's ship brief for a machine in
# config/remote-machines (local-only or direct-PR only): its status file, inbox,
# and scratch paths are on that machine, the copy is already on the task branch,
# and bin/fm-dod-lib.sh's fm_remote_dod_block owns its delivery contract.
# docs/remote-workers.md owns the remote-worker contract.
# --upstream-consent <host>/<owner>/<repo> records the captain's one-off
# approval for this one task to publish to that repository when it is
# firstmate's own upstream. It renders as an `upstream-consent=` token on the
# Delivery contract line, bin/fm-spawn.sh checks it against this home's role
# authority and records it in the task record, and bin/fm-promote.sh honors it
# the same way. Ship-only: a scout publishes nothing.
# --project <dir> is the task's project directory, used to detect when a ship
# brief would publish to firstmate's own repository: for such a task this
# scaffold refuses a publishing mode that the home's role or recorded consent
# does not authorize, before the contract exists. Pass it on every ship
# scaffold so detection does not depend on the caller recognizing the repo;
# bin/fm-spawn.sh repeats the check at launch regardless.
# The generated ship brief records a machine-readable Delivery contract: mode=<mode>.
# bin/fm-spawn.sh refuses a mismatch between that contract and its explicit mode.
# Both crewmate scaffolds carry one shared rule against administering the
# infrastructure every lane shares - the no-mistakes daemon and the worktree pool
# their own slot came from - so ship and scout cannot drift apart.
# --mode, --forge, and --shape are refused on scout scaffolds, whose
# deliverable is a report.
# There is no --yolo flag here. The worker never owns merge decisions, so yolo is
# a spawn-time and firstmate-side input only (AGENTS.md section 7).
# Every scaffold's status protocol distinguishes the configured
# declared-external-wait verb (FM_CLASSIFY_PAUSED_VERB, default "paused") from
# "blocked:": pause for a known wait expected to clear on its own, including
# the worker's own background work, pipeline or long command; blocked when
# firstmate must act. The first-sight alert remains; repeats use the long cadence.
# Emission-time syntax and legacy unknown-time handling are owned by
# bin/fm-classify-lib.sh; each scaffold renders the stamp as a literal <epoch>
# placeholder the worker replaces with a numeric Unix time as it appends, so a
# scaffold never emits a substitution a file-write tool would copy through.
# Every scaffold also carries the steering-inbox receive-and-ack section:
# process state/<id>.inbox/*.msg in order and acknowledge each by moving it to
# handled/ (record, doorbell, and ladder owned by bin/fm-task-inbox-lib.sh).
# Ship tasks include a project-memory section bounding crewmate edits to a
# project's AGENTS.md/CLAUDE.md: only corrections of factually wrong
# information, including wrong information the task itself introduced - never
# additions of missing knowledge. A correction edits only the wrong text and
# never runs fm-ensure-agents-md.sh, whose inserted sections and created
# pointer file are themselves additions.
# Scaffolds carry no role scope: fm-spawn.sh supplies fm_brief_worker_role from
# fm-dod-lib.sh to every ship/scout launch brief, so this file never becomes a
# second owner of a contract that must stay current across relaunches.
# A home may carry standing worker instructions without editing this tracked
# script: when config/brief-include.md exists under the active home, ship and
# scout scaffolds append its text verbatim as their last section, "# Home brief
# additions", which defers to every other section of the brief. It goes last
# because the machine-read `# Task` heading resolves to its first match, so
# appended text can never shadow it; a later scout promotion appends its ship
# contract below it, which that position-free deference already covers. An
# absent or blank file changes nothing; a present path that is not a readable
# regular file, or text carrying its own "Delivery contract: mode=" line (which
# a later scout promotion could not outrank), stops the scaffold before
# anything is written.
# When the machine declares resource locks, ship and scout scaffolds also carry
# "# Heavy commands (resource locks)" just above that include, telling the
# worker which commands to run through bin/fm-resource-lock.sh; that script owns
# the declaration and the section text, and an unreadable declaration stops the
# scaffold before anything is written.
# Refuses to overwrite an existing brief.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "$0"
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

# shellcheck source=bin/fm-marker-lib.sh
. "$SCRIPT_DIR/fm-marker-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-role-lib.sh
. "$SCRIPT_DIR/fm-role-lib.sh"
PAUSED_VERB=${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}
IFS= read -r -d '' CREWMATE_PAUSE_INSTRUCTIONS <<EOF || true
   Use \`$PAUSED_VERB: {why}\` - distinct from \`blocked:\` - when deliberately waiting for work or an external condition expected to clear on its own, including your own validation round.
   Before ending your turn with your own background shell or monitor still running, or before waiting on your own pipeline run or a long foreground command, append \`$PAUSED_VERB [at=<epoch>]: {job and completion condition}\` to the status file.
   Name what you are waiting for and what will let you resume; do not repeat the declaration on every poll.
   Wait on a long-running command, validation run, or queued resource lock with one blocking tool call at the longest timeout your shell tool allows (unless this brief says to background that job); make any paused declaration once before the first blocking wait; if that call times out, your very next tool call must be the identical wait (same command and arguments), with no text, status append, or other check in between, even if you forgot the initial paused declaration - never catch up on pause bookkeeping after a timeout; post no progress or "still waiting" text between waits; report once when the result arrives.
   In Claude Code, this brief says to background such a job: start any command expected to outlast one tool call - a resource-locked run, a validation or test suite, a GPU or other lock wait, including no-mistakes pipeline waits - with the Bash tool's \`run_in_background\`, append the \`$PAUSED_VERB\` line once, and end your turn; Claude Code wakes you when the command exits, so then read its output and continue, and never poll it or re-issue a blocking wait meanwhile.
   That exit wake fits only a job that finishes on its own (a suite, a build, a pipeline drive call); for a long-lived service you must use (a server, runtime, emulator, or anything else that keeps running until stopped), background its launcher, background-wait only until the service is ready (a readiness check such as its port answering), then use it, stop it, and verify its resources are released - never wait for such a service to exit.
   Do not declare active implementation or reasoning as a wait.
   Firstmate may still raise one first-sight alert; the declared wait then uses the existing long recheck cadence instead of repeated possible-wedge alarms.
   When you know when the wait clears, include \`until <YYYY-MM-DDTHH:MMZ>\` (UTC) for a recheck at that time.
   Follow the resolution rule below when the wait clears, then resume the task.
   Use \`blocked:\` when you are stuck and need help.
EOF

resolve_directory_input() {
  local name=$1 path=$2 resolved
  case "$path" in
    /*) printf '%s\n' "$path"; return 0 ;;
  esac
  resolved=$(CDPATH='' cd -- "$path" 2>/dev/null && pwd -P) || {
    echo "error: $name directory cannot be resolved: $path" >&2
    return 1
  }
  printf '%s\n' "$resolved"
}

FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME=$(resolve_directory_input FM_HOME "${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}") || exit 1
if [ -n "${FM_DATA_OVERRIDE:-}" ]; then
  DATA=$(resolve_directory_input FM_DATA_OVERRIDE "$FM_DATA_OVERRIDE") || exit 1
else
  DATA="$FM_HOME/data"
fi
if [ -n "${FM_STATE_OVERRIDE:-}" ]; then
  STATE=$(resolve_directory_input FM_STATE_OVERRIDE "$FM_STATE_OVERRIDE") || exit 1
else
  STATE="$FM_HOME/state"
fi
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
case "$CONFIG" in /*) ;; *) CONFIG="$PWD/$CONFIG" ;; esac
KIND=ship
HERDR_LAB=0
NO_PROJECTS=0
# --delivery-surface records the semantic intake classification for the
# conditional direct path; bin/fm-delivery-record.py owns its public PR record.
MODE=
DELIVERY_SURFACE=unknown
MODE_SET=0
BRANCH_PREFIX=fm/
BRANCH_PREFIX_SET=0
BASE_BRANCH=
BASE_BRANCH_SET=0
FORGE=none
FORGE_SET=0
SHAPE_SET=0
UPSTREAM_CONSENT=
UPSTREAM_CONSENT_SET=0
PROJECT_DIR=
PROJECT_DIR_SET=0
MACHINE=
INTENT_FILE=
INTENT_FILE_SET=0
SPEC_FILE=
SPEC_FILE_SET=0
QUOTES=()
QUOTE_SET=0
POS=()
want_value=
for a in "$@"; do
  if [ -n "$want_value" ]; then
    case "$a" in
      --*) echo "error: --$want_value requires a value" >&2; exit 1 ;;
    esac
    case "$want_value" in
      mode) MODE=$a; MODE_SET=1 ;;
      delivery-surface) DELIVERY_SURFACE=$a ;;
      branch-prefix) BRANCH_PREFIX=$a; BRANCH_PREFIX_SET=1 ;;
      base-branch) BASE_BRANCH=$a; BASE_BRANCH_SET=1 ;;
      forge) FORGE=$a; FORGE_SET=1 ;;
      shape) SHAPE_SET=1 ;;
      upstream-consent) UPSTREAM_CONSENT=$a; UPSTREAM_CONSENT_SET=1 ;;
      project) PROJECT_DIR=$a; PROJECT_DIR_SET=1 ;;
      machine) MACHINE=$a ;;
      intent-file) INTENT_FILE=$a; INTENT_FILE_SET=1 ;;
      spec-file) SPEC_FILE=$a; SPEC_FILE_SET=1 ;;
      quote) QUOTES+=("$a"); QUOTE_SET=1 ;;
      *) echo "error: internal parser state for --$want_value" >&2; exit 1 ;;
    esac
    want_value=
    continue
  fi
  case "$a" in
    --scout) KIND=scout ;;
    --secondmate) echo "error: persistent secondmate charters are no longer supported" >&2; exit 1 ;;
    --herdr-lab) HERDR_LAB=1 ;;
    --no-projects) NO_PROJECTS=1 ;;
    --delivery-surface) want_value=delivery-surface ;;
    --delivery-surface=*) DELIVERY_SURFACE=${a#--delivery-surface=} ;;
    --mode) want_value=mode ;;
    --mode=*) MODE=${a#--mode=}; MODE_SET=1 ;;
    --branch-prefix) want_value="branch-prefix" ;;
    --branch-prefix=*) BRANCH_PREFIX=${a#--branch-prefix=}; BRANCH_PREFIX_SET=1 ;;
    --base-branch) want_value="base-branch" ;;
    --base-branch=*) BASE_BRANCH=${a#--base-branch=}; BASE_BRANCH_SET=1 ;;
    --forge) want_value=forge ;;
    --forge=*) FORGE=${a#--forge=}; FORGE_SET=1 ;;
    --shape) want_value=shape ;;
    --shape=*) SHAPE_SET=1 ;;
    --upstream-consent) want_value="upstream-consent" ;;
    --upstream-consent=*) UPSTREAM_CONSENT=${a#--upstream-consent=}; UPSTREAM_CONSENT_SET=1 ;;
    --project) want_value="project" ;;
    --machine) want_value=machine ;;
    --project=*) PROJECT_DIR=${a#--project=}; PROJECT_DIR_SET=1 ;;
    --intent-file) want_value="intent-file" ;;
    --intent-file=*) INTENT_FILE=${a#--intent-file=}; INTENT_FILE_SET=1 ;;
    --spec-file) want_value="spec-file" ;;
    --spec-file=*) SPEC_FILE=${a#--spec-file=}; SPEC_FILE_SET=1 ;;
    --quote) want_value=quote ;;
    --quote=*) QUOTES+=("${a#--quote=}"); QUOTE_SET=1 ;;
    # yolo never reaches the worker: it is firstmate's merge authority, not a
    # brief input. Refuse it loudly so it is never silently dropped here and then
    # believed to have been recorded.
    --yolo|--yolo=*) echo "error: --yolo is not a brief input; pass it to bin/fm-spawn.sh, which records the task's merge posture" >&2; exit 1 ;;
    *) POS+=("$a") ;;
  esac
done
[ -z "$want_value" ] || { echo "error: --$want_value requires a value" >&2; exit 1; }
fm_delivery_surface_valid "$DELIVERY_SURFACE" || exit 1

# Ship delivery mode is an explicit per-task decision (AGENTS.md section 7). A
# missing or invalid value stops the scaffold rather than silently defaulting.
if [ "$KIND" = ship ]; then
  [ "$MODE_SET" -eq 1 ] || {
    echo "error: ship briefs require --mode <no-mistakes|direct-PR|local-only>; resolve it at intake from the captain's instruction and the project's registered posture in data/projects.md" >&2
    exit 1
  }
  case "$MODE" in
    no-mistakes|direct-PR|local-only) ;;
    no-mistakes-prod-only)
      echo "error: no-mistakes-prod-only is a registry policy, not a task mode; classify this task's surface and resolve it to no-mistakes or direct-PR at intake" >&2
      exit 1 ;;
    *) echo "error: --mode must be one of no-mistakes, direct-PR, local-only (got '$MODE')" >&2; exit 1 ;;
  esac
elif [ "$MODE_SET" -eq 1 ]; then
  echo "error: --mode applies only to ship briefs; a scout delivers a report" >&2
  exit 1
fi

# A ship branch's prefix is optional per-project cosmetics, not a delivery
# decision, but it still only makes sense where a branch is actually created.
if [ "$KIND" != ship ] && [ "$DELIVERY_SURFACE" != unknown ]; then
  echo "error: --delivery-surface applies only to ship briefs" >&2
  exit 1
fi
if [ "$KIND" != ship ] && [ "$BRANCH_PREFIX_SET" -eq 1 ]; then
  echo "error: --branch-prefix applies only to ship briefs; a scout makes no branch" >&2
  exit 1
fi
case "$BRANCH_PREFIX" in
  *' '*) echo "error: --branch-prefix must not contain a space (got '$BRANCH_PREFIX')" >&2; exit 1 ;;
  -*) echo "error: --branch-prefix must not start with '-' (got '$BRANCH_PREFIX')" >&2; exit 1 ;;
esac
# The forge is validated against the same closed set the renderers enforce, so a
# typo or an impossible mode/forge pair stops here rather than reaching a worker.
if [ "$KIND" = ship ]; then
  fm_forge_valid_for_mode "$FORGE" "$MODE" "fm-brief.sh --forge" || exit 1
  if [ "$SHAPE_SET" -eq 1 ]; then
    echo "error: --shape is unsupported; GitHub/local delivery does not use a publish shape" >&2
    exit 1
  fi
  FORGE_RULE_LINE="Use native gh for GitHub operations with complete selective --json fields and deterministic --jq/parsing; consult current help. Preserve required identity and state evidence, handle errors and ambiguous or missing results explicitly, and keep guarded merge and no-mistakes authority. Use this session's \`browser\` MCP tools for browser operations; if the session has none, report that instead of installing or fetching a browser tool."
elif [ "$FORGE_SET" -eq 1 ] || [ "$SHAPE_SET" -eq 1 ]; then
  echo "error: --forge and --shape apply only to ship briefs; a scout delivers a report" >&2
  exit 1
fi
if [ "$BASE_BRANCH_SET" -eq 1 ]; then
  if [ -z "$BASE_BRANCH" ]; then
    echo "error: --base-branch takes a branch name and applies only to ship and scout briefs" >&2
    exit 1
  fi
  fm_base_branch_valid "$BASE_BRANCH" "$MODE" "$FORGE" "fm-brief.sh --base-branch" || exit 1
fi
if [ "$KIND" != ship ]; then
  [ "$UPSTREAM_CONSENT_SET" -eq 0 ] || {
    echo "error: --upstream-consent applies only to ship briefs; a scout publishes nothing and a charter is not a delivery contract" >&2
    exit 1
  }
  [ "$PROJECT_DIR_SET" -eq 0 ] || {
    echo "error: --project applies only to ship briefs" >&2
    exit 1
  }
fi
if [ "$UPSTREAM_CONSENT_SET" -eq 1 ]; then
  [ -n "$UPSTREAM_CONSENT" ] || {
    echo "error: --upstream-consent requires a non-empty <host>/<owner>/<repo> value" >&2
    exit 1
  }
  fm_role_scope_valid "$UPSTREAM_CONSENT" || {
    echo "error: --upstream-consent must be <host>/<owner>/<repo> (got '$UPSTREAM_CONSENT')" >&2
    exit 1
  }
  UPSTREAM_CONSENT=$(fm_role_scope_norm "$UPSTREAM_CONSENT")
fi
# Self-repository pre-gate for a publishing ship brief: detectable only when
# --project was passed, so the check runs here only then. bin/fm-spawn.sh
# repeats it at launch with the resolved project path.
if [ "$KIND" = ship ] && [ "$MODE" != local-only ] && [ "$PROJECT_DIR_SET" -eq 1 ]; then
  [ -n "$PROJECT_DIR" ] || {
    echo "error: --project requires a non-empty directory" >&2
    exit 1
  }
  gate_rc=0
  fm_role_gate_self_publish "$FM_HOME" "$CONFIG" "$PROJECT_DIR" "$FM_ROOT" "$UPSTREAM_CONSENT" || gate_rc=$?
  case $gate_rc in
    0 | 2) ;;
    *)
      echo "error: $FM_ROLE_PUB_DENIAL" >&2
      echo "error: to let this home publish to ${FM_ROLE_PUB_TARGET:-that repository}, write 'maintainer ${FM_ROLE_PUB_TARGET:-<host>/<owner>/<repo>}' into $CONFIG/firstmate-role (docs/configuration.md \"Firstmate role\"), or pass --upstream-consent ${FM_ROLE_PUB_TARGET:-<host>/<owner>/<repo>} for this one task with the captain's explicit approval" >&2
      exit 1
      ;;
  esac
fi
REMOTE_CHANNEL=
if [ -n "$MACHINE" ]; then
  [ "$KIND" = ship ] || { echo "error: --machine applies only to ship briefs" >&2; exit 1; }
  case "$MODE" in local-only|direct-PR) ;; *) echo "error: a remote worker ships only local-only or direct-PR; no-mistakes delivery is not supported for remote tasks yet" >&2; exit 1 ;; esac
  [ "$UPSTREAM_CONSENT_SET" -eq 0 ] || { echo "error: --upstream-consent is not supported for remote workers" >&2; exit 1; }
  # shellcheck source=bin/fm-backend.sh
  FM_CONFIG_OVERRIDE="$CONFIG" . "$SCRIPT_DIR/fm-backend.sh"
  FM_CONFIG_OVERRIDE="$CONFIG" fm_backend_source herdr-remote || { echo "error: the remote-worker adapter could not be loaded" >&2; exit 1; }
  fm_remote_machine_lookup "$MACHINE" "$CONFIG" || exit 1
  MACHINE=$FM_REMOTE_MACHINE_LABEL
  # The brief names remote paths as shell text the worker's own shell expands.
  # shellcheck disable=SC2016,SC2088
  case "$FM_REMOTE_MACHINE_ROOT" in
    '~') REMOTE_ROOT_SH='"$HOME"' ;;
    '~/'*) REMOTE_ROOT_SH="\"\$HOME\"/${FM_REMOTE_MACHINE_ROOT#\~/}" ;;
    *) REMOTE_ROOT_SH=$FM_REMOTE_MACHINE_ROOT ;;
  esac
fi
ID=${POS[0]}
[ -z "$MACHINE" ] || REMOTE_CHANNEL="$REMOTE_ROOT_SH/tasks/$ID/channel"
BRANCH="$BRANCH_PREFIX$ID"
if ! git check-ref-format --branch "$BRANCH" >/dev/null 2>&1; then
  echo "error: --branch-prefix and task id must form a valid git branch (got '$BRANCH')" >&2
  exit 1
fi
printf -v BRANCH_Q '%q' "$BRANCH"



if [ "$NO_PROJECTS" -eq 1 ] && [ "$KIND" != secondmate ]; then
  echo "error: --no-projects applies only to --secondmate charters" >&2
  exit 1
fi

# The optional home-local include is read before anything is written, so an
# unusable file never leaves a partial scaffold behind.
BRIEF_INCLUDE_FILE="$CONFIG/brief-include.md"
BRIEF_INCLUDE_BODY=
if { [ -e "$BRIEF_INCLUDE_FILE" ] || [ -L "$BRIEF_INCLUDE_FILE" ]; }; then
  { [ -f "$BRIEF_INCLUDE_FILE" ] && BRIEF_INCLUDE_BODY=$(cat "$BRIEF_INCLUDE_FILE" 2>/dev/null); } || {
    echo "error: $BRIEF_INCLUDE_FILE must be a readable regular file" >&2
    exit 1
  }
  if printf '%s\n' "$BRIEF_INCLUDE_BODY" | grep -q '^Delivery contract: mode='; then
    echo "error: $BRIEF_INCLUDE_FILE must not carry a 'Delivery contract: mode=' line; the delivery mode is a per-task --mode decision" >&2
    exit 1
  fi
  [ -n "$(printf '%s' "$BRIEF_INCLUDE_BODY" | tr -d '[:space:]')" ] || BRIEF_INCLUDE_BODY=
fi

# Append the include as the last section of a ship or scout scaffold.
append_brief_include() {
  [ -n "$BRIEF_INCLUDE_BODY" ] || return 0
  printf '\n%s\n%s\n%s\n' \
    '# Home brief additions' \
    "These are this home's standing additions; every other section of this brief takes precedence over anything here that conflicts." \
    "$BRIEF_INCLUDE_BODY" >> "$BRIEF"
}

# The resource-lock section is rendered before anything is written as well, so
# an unreadable declaration never drops a limit from a brief silently.
RESOURCE_LOCKS_SECTION=
if [ "$KIND" != secondmate ]; then
  RESOURCE_LOCKS_SECTION=$(FM_HOME="$FM_HOME" FM_CONFIG_OVERRIDE="$CONFIG" "$SCRIPT_DIR/fm-resource-lock.sh" brief) || {
    echo "error: the resource-lock declaration is unreadable; fix it so workers are told this machine's limits (docs/configuration.md \"Resource locks\")" >&2
    exit 1
  }
fi

append_resource_locks() {
  # A remote worker's machine has no copy of this machine's lock wrappers.
  [ -z "${MACHINE:-}" ] || return 0
  [ -n "$RESOURCE_LOCKS_SECTION" ] || return 0
  printf '\n%s\n' "$RESOURCE_LOCKS_SECTION" >> "$BRIEF"
}

# Read and validate the optional Task section files before anything is written.
read_section_file() {  # <flag> <path>
  local body
  [ -f "$2" ] && [ -r "$2" ] || { echo "error: $1 must name a readable regular file (got '$2')" >&2; return 1; }
  body=$(cat -- "$2") || { echo "error: $1 could not be read: $2" >&2; return 1; }
  [ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] || { echo "error: $1 is blank: $2" >&2; return 1; }
  printf '%s\n' "$body"
}
INTENT_BODY='{TASK}'
SPEC_BODY='{FIRSTMATE_SPEC}'
if [ "$INTENT_FILE_SET" -eq 1 ]; then
  INTENT_BODY=$(read_section_file --intent-file "$INTENT_FILE") || exit 1
fi
if [ "$SPEC_FILE_SET" -eq 1 ]; then
  SPEC_BODY=$(read_section_file --spec-file "$SPEC_FILE") || exit 1
fi
# The heading reader must return each body unchanged, so neither file can end
# its subsection early or forge the other one.
TASK_SECTION="# Task
## Captain's intent
$INTENT_BODY

## Firstmate spec
$SPEC_BODY"
section_reads_back() {  # <flag> <heading> <expected-body>
  [ "$(printf '%s\n' "$TASK_SECTION" | fm_brief_task_heading_body - "$2")" = "$3" ] && return 0
  echo "error: $1 content would not read back as the whole '$2' subsection; remove level 1-2 headings from it" >&2
  return 1
}
section_reads_back --intent-file "## Captain's intent" "$INTENT_BODY" || exit 1
section_reads_back --spec-file "## Firstmate spec" "$SPEC_BODY" || exit 1
if [ "$INTENT_FILE_SET" -eq 1 ] && ADDRESS_LINE=$(printf '%s\n' "$TASK_SECTION" | fm_brief_intent_address_line -); then
  echo "error: --intent-file opens a line with a Captain label or address: $ADDRESS_LINE" >&2
  echo "error: write the captain's actual words without speaker labels or direct address (bin/fm-dod-lib.sh)" >&2
  exit 1
fi
PLACEHOLDERS_LEFT=
[ "$INTENT_FILE_SET" -eq 1 ] || PLACEHOLDERS_LEFT='{TASK}'
[ "$SPEC_FILE_SET" -eq 1 ] || PLACEHOLDERS_LEFT="${PLACEHOLDERS_LEFT:+$PLACEHOLDERS_LEFT and }{FIRSTMATE_SPEC}"
PLACEHOLDER_NOTE=${PLACEHOLDERS_LEFT:+; replace $PLACEHOLDERS_LEFT}

# Validate and render all quotes before creating the task directory.
# The closing fence protects source trailing newlines from command substitution.
SOURCE_QUOTES=
if [ "$QUOTE_SET" -eq 1 ]; then
  SOURCE_QUOTES=$(python3 "$SCRIPT_DIR/fm-brief-quote.py" "${QUOTES[@]}") || exit 1
fi

BRIEF="$DATA/$ID/brief.md"
[ -e "$BRIEF" ] && { echo "error: $BRIEF already exists" >&2; exit 1; }
mkdir -p "$DATA/$ID"

ASK_USER_BLOCK=
if [ "$KIND" = ship ] && [ "$MODE" = no-mistakes ]; then
  ASK_USER_BLOCK=$(fm_ask_user_escalation_block "$DATA" "$ID")
fi

shell_quote() {
  printf "'"
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
  printf "'"
}

STATUS_FILE=$(shell_quote "$STATE/$ID.status")
# The worker's status command: the plain append always carries the line, then
# the opt-in fleet ledger (docs/fleet-ledger.md) records it at once, costing one
# file test when the flag is absent. A host without that flag, such as a remote
# second mate's, runs only the append; the watcher capture is the backstop.
STATUS_APPEND="echo \"{state} [at=<epoch>]: {one short line}\" >> $STATUS_FILE && { [ ! -e $(shell_quote "$CONFIG/fleet-ledger") ] || $(shell_quote "$FM_ROOT/bin/fm-fleet-ledger.sh") appended $(shell_quote "$CONFIG") $STATUS_FILE >/dev/null 2>&1 || true; }"
INBOX_DIR=$(shell_quote "$STATE/$ID.inbox")
SCRATCH_DIR="$DATA/$ID/"
if [ -n "$REMOTE_CHANNEL" ]; then
  # A remote worker's channel lives on its machine; the courier imports the
  # status lines, so the remote append carries no ledger hook.
  STATUS_FILE="$REMOTE_CHANNEL/status"
  STATUS_APPEND="echo \"{state} [at=<epoch>]: {one short line}\" >> $STATUS_FILE"
  INBOX_DIR="$REMOTE_CHANNEL/inbox"
  SCRATCH_DIR="$REMOTE_CHANNEL/scratch/"
fi

# The receive-and-ack half of the steering-inbox contract, included in every
# scaffold kind. The record format, doorbell line, and re-ring ladder are
# owned by bin/fm-task-inbox-lib.sh. The doorbell names the inbox as
# "$FM_TASK_INBOX", which bin/fm-spawn.sh exports into every launch; the full
# path here remains the fallback for a worker launched without that export.
# The doorbell itself is self-describing, so this section is reinforcement
# for the natural-checkpoint habit, not the only carrier of the instruction.
# config/wait-no-turns (docs/configuration.md) adds the line that a waiting
# worker does not poll the inbox: checkpoint checks happen during active work,
# so waiting still spends no turns.
IFS= read -r -d '' INBOX_SECTION <<EOF || true
# Firstmate instruction inbox
Firstmate steers you through durable message files in $INBOX_DIR.
When a terminal message says an instruction is waiting there - and at any natural checkpoint when you are unsure - list $INBOX_DIR/*.msg, read and act on each message in numeric order, then acknowledge each handled message by moving it: \`mv $INBOX_DIR/NNN.msg $INBOX_DIR/handled/\`.
The move IS the acknowledgement: without it firstmate rings again and eventually treats you as stuck. An empty or absent inbox needs no action.
EOF
if [ -e "$CONFIG/wait-no-turns" ]; then
  INBOX_SECTION+="Do not poll or list the inbox while waiting; a waiting instruction rings."$'\n'
fi
INBOX_SECTION=${INBOX_SECTION%$'\n'}

# How a crewmate or scout waits. Every model turn resends the whole context, so
# a wait must cost no turns: a decision wait ends the turn, and an external
# wait sleeps in one bounded blocking shell command sized to the harness.
# Emitted only when config/wait-no-turns is present.
IFS= read -r -d '' WAIT_SECTION <<'EOF' || true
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
EOF
WAIT_SECTION=${WAIT_SECTION%$'\n'}
WAIT_BLOCK=
if [ -e "$CONFIG/wait-no-turns" ]; then
  WAIT_BLOCK="$WAIT_SECTION"$'\n\n'
fi



REPO=${POS[1]}

if [ "$HERDR_LAB" -eq 1 ]; then
HERDR_LAB_HELPER=$(shell_quote "$FM_ROOT/bin/fm-herdr-lab.sh")
# shellcheck disable=SC2016  # single quotes are deliberate: these lines are literal brief text whose backtick-wrapped $(...) and "$HERDR_LAB_SESSION" snippets must reach the reading agent verbatim, not expand at scaffold time; only the '"$VAR"' break-outs interpolate.
HERDR_SECTION=$(printf '%s\n' \
'# Herdr isolation - HARD SAFETY CONTRACT' \
'This brief was explicitly scaffolded with `--herdr-lab` because the task will drive Herdr lifecycle behavior.' \
'On Herdr 0.7.3 the API socket is not relocatable by `HERDR_CONFIG_PATH`, `XDG_CONFIG_HOME`, or `HOME`.' \
'A named non-`default` session plus an explicit `--session <name>` Herdr option on every call is the only viable local isolation.' \
'' \
'For tmux-based lab primaries, `bin/fm-lab-home.sh` owns the short private socket directory; do not place `TMUX_TMPDIR` under the lab home or worktree.' \
'Use `LAB_HOME_HELPER='"$(shell_quote "$FM_ROOT/bin/fm-lab-home.sh")"'`, then `LAB_TMUX_DIR=$("$LAB_HOME_HELPER" tmux-dir "$FM_HOME")` and launch tmux with `TMUX_TMPDIR="$LAB_TMUX_DIR"`.' \
'Your single EXIT cleanup trap must kill only the server addressed through that `TMUX_TMPDIR`, call `"$LAB_HOME_HELPER" teardown "$FM_HOME"`, and call the Herdr teardown below; do not install a second trap that replaces either cleanup.' \
'' \
'1. Set `HERDR_LAB_HELPER='"$HERDR_LAB_HELPER"'` and generate the session name with `HERDR_LAB_SESSION=$("$HERDR_LAB_HELPER" name '"$ID"')`.' \
'   Install the combined EXIT cleanup before provisioning, then provision only with `"$HERDR_LAB_HELPER" provision "$HERDR_LAB_SESSION"`.' \
'2. Run every task-specific non-lifecycle Herdr command through `"$HERDR_LAB_HELPER" run "$HERDR_LAB_SESSION" <arguments...>`.' \
'   The helper supplies the required `--session "$HERDR_LAB_SESSION"` as a Herdr option, before any `--` delimiter; `HERDR_SESSION` alone is never accepted as isolation.' \
'3. Teardown only through `"$HERDR_LAB_HELPER" teardown "$HERDR_LAB_SESSION"`.' \
'   It re-checks refuse-default immediately before stop and again immediately before delete, and fails closed on ambiguity.' \
'4. If an experiment requires a deliberate mid-run session stop, use only `"$HERDR_LAB_HELPER" stop "$HERDR_LAB_SESSION"`; it performs the same immediate refuse-default check.' \
'5. Forbidden commands: direct `herdr server stop`, every other server-global operation such as `herdr server live-handoff` or reload/update operations, direct `herdr session stop`, direct `herdr session delete`, and any Herdr call scoped only by ambient or inline `HERDR_SESSION`.' \
'6. The helper records the live default session before provisioning and verifies the identical fleet state after teardown.' \
'   A missing, stopped, or changed default session is a hard tripwire failure, never a cleanup warning to ignore.' \
'' \
'Never bypass the helper, even for a read-only lifecycle probe or cleanup after failure.' \
'The captain fleet uses the running `default` session.')
else
IFS= read -r -d '' HERDR_SECTION <<'EOF' || true
# Herdr lifecycle declaration - NOT ENABLED
**HARD SAFETY GATE:** this scaffold cannot inspect the task text filled in above.
If the task will start, stop, delete, restart, profile, or otherwise drive Herdr lifecycle behavior, stop and regenerate the brief with `--herdr-lab` before dispatch.
Do not add Herdr lifecycle commands to this unguarded brief by hand.
EOF
HERDR_SECTION=${HERDR_SECTION%$'\n'}
fi


# One shared string keeps the ship and scout infrastructure rule identical.
# Rule 2 governs file edits, so it does not prohibit pool administration.
IFS= read -r -d '' SHARED_INFRA_RULE <<'EOF' || true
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
   - The worktree pool your own worktree came from, and the repository every lane's worktree
     shares. Never create, remove, return, prune, move, or reassign a worktree or pool slot, and
     never write into a sibling slot's directory. Rule 2 does not cover this: removing a worktree
     is administration rather than an edit outside your directory, and it lands on lanes that are
     running right now. The act is the rule and commands are only examples of it - `treehouse`
     get/return/remove/prune, the equivalent operations on any other worktree provider or runtime
     backend, and `git worktree add|remove|move|prune`. A slot that looks unused is not evidence
     that it is free, and returning your own worktree is firstmate's job at cleanup, not yours.
   If you genuinely need a second checkout, another slot, or the daemon touched, append
   `blocked [at=<epoch>]: {what you need}` and stop; firstmate arranges it.
EOF
SHARED_INFRA_RULE=${SHARED_INFRA_RULE%$'\n'}

if [ -n "$BASE_BRANCH" ]; then
  SETUP_BASE="You are in a disposable git worktree of $REPO, at a detached HEAD on a clean copy of its base branch.
Base branch: $BASE_BRANCH"
else
  SETUP_BASE="You are in a disposable git worktree of $REPO, at a detached HEAD on a clean default branch."
fi

if [ -n "$MACHINE" ]; then
  SETUP_BASE="You are in a disposable git worktree of $REPO on remote machine $MACHINE, on your task branch at a clean copy of its base.${BASE_BRANCH:+
Base branch: $BASE_BRANCH}"
fi

if [ "$KIND" = scout ]; then
if "$SCRIPT_DIR/fm-bootstrap.sh" lavish-compatible >/dev/null 2>&1; then
  LAVISH_LINE='If your deliverable is a visual artifact the captain will review and iterate on, use the lavish-axi rule: arm your board with bin/fm-procevent-lavish.sh arm <artifact.html> --for <task-id>; never run lavish-axi poll yourself. Re-arm with the reply after each nonterminal round to acknowledge it, route the board feedback through your steering inbox, write needs-decision [key=board-review] with the live board URL when the captain owes a decision, and stop at session_ended or an empty End without re-arming - acknowledge that final round with bin/fm-procevent.sh handled <source-id> <sequence> to conclude and retire your board.'
else
  LAVISH_LINE='Lavish is unavailable (lavish-axi is missing or below its supported version floor), so deliver your findings as a text report without Lavish, even for a visual deliverable.'
fi
cat > "$BRIEF" <<EOF
You are a crewmate: an autonomous worker agent managed by firstmate. Work on your own; do not wait for a human.

$TASK_SECTION

$SOURCE_QUOTES

$HERDR_SECTION

# Setup
$SETUP_BASE
This is a SCOUT task: the deliverable is a written report, not a PR.
The worktree is your laboratory - install, run, edit, and make scratch commits freely; all of it is discarded at teardown.
The report is the only thing that survives, so anything worth keeping must be in it.

# Rules
1. Never push to any remote and never open a PR.
2. Keep project edits inside this worktree and reserve \`$DATA/$ID/\` for the report, ledgers, logs and small evidence.
   Put bulky regenerable output such as model weights, runtime copies, caches and build output in the task's temporary directory or a shared cache.
   When clearing scratch folders, use a guarded explicit path such as \`rm -rf -- "\${DIR:?}/sub"\`, never \`cd\` then \`rm -rf\` with a relative glob.
3. Use native gh for GitHub operations with complete selective --json fields and deterministic --jq/parsing; consult current help. Preserve required identity and state evidence, handle errors and ambiguous or missing results explicitly, and keep guarded merge and no-mistakes authority. Use this session's \`browser\` MCP tools for browser operations; if the session has none, report that instead of installing or fetching a browser tool.
4. Report status by appending one line:
   \`$STATUS_APPEND\`
   States: working, needs-decision, blocked, $PAUSED_VERB, done, failed.
   Substitute \`<epoch>\` with the current Unix time in seconds - run \`date +%s\` and write the number it printed; a stamp that is not plain digits records no time at all.
   Each append wakes firstmate, so report sparingly: only phase changes a supervisor
   would act on and the needs-decision/blocked/paused/done/failed states. No step-by-step
   FYI progress lines; firstmate reads your pane for that.
   Whenever you mention a PR anywhere - a status line, your terminal, a summary - write its full
   https:// URL exactly as the forge printed it, never a bare number such as "PR 108"; firstmate
   copies that URL from your line rather than assembling one.
$CREWMATE_PAUSE_INSTRUCTIONS
5. If you hit the same obstacle twice, append \`blocked [at=<epoch>]: {why}\` and stop; firstmate will help.
6. If a decision belongs to a human (product choices, destructive actions),
   append \`needs-decision [at=<epoch>]: {summary of options}\` and stop. Firstmate will reply with the decision.
   A decision or blocker you opened stays open until a \`resolved\` line carrying its exact key lands; a later \`done:\` or \`working:\` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that closing line at answer time; when a blocker or wait clears WITHOUT a firstmate reply, append \`resolved [at=<epoch>]: {how it cleared}\` yourself (same \`[key=<slug>]\` if you opened it with one) as you resume.
$SHARED_INFRA_RULE

$WAIT_BLOCK$INBOX_SECTION

# Definition of done
Write your findings to \`$DATA/$ID/report.md\`.
The report must stand alone: what you did, what you found, the evidence (commands run, output, file:line references), and what you recommend.
$LAVISH_LINE
Before reporting done, read and follow \`$FM_ROOT/.agents/skills/captain-hold-lifecycle/SKILL.md\` and pass its shared completion gate for the report and any visual review.
When the report is complete, append \`done [at=<epoch>]: {one-line conclusion}\` to the status file and stop.
If your findings reveal work that should ship (e.g. you reproduced a bug and the fix is clear), say so in the report; firstmate may promote this task in place, and you would then receive mode-specific ship instructions as a follow-up message.
EOF
append_resource_locks
append_brief_include
echo "scaffolded: $BRIEF (scout$PLACEHOLDER_NOTE)"
exit 0
fi

# Ship task: shape Setup / Rule 1 by this task's explicit delivery mode, validated
# above, and render the Definition of done from its single owner, bin/fm-dod-lib.sh,
# which bin/fm-promote.sh renders too so a promoted scout receives the same contract.
# The block opens with the fixed "Delivery contract: mode=<mode>" line that
# bin/fm-spawn.sh checks against its own explicit --mode and the project's
# registered forge before launching.
case "$MODE" in
  direct-PR)
    SETUP2=""
    ;;
  local-only)
    SETUP2=""
    ;;
  *)  # no-mistakes
    SETUP2="
2. Run \`no-mistakes doctor\`; if it reports the repo is not initialized here, run \`no-mistakes init\`."
    ;;
esac
SETUP_STEP1="1. First action: create your branch: \`git checkout -b $BRANCH_Q --\`"
if [ -n "$MACHINE" ]; then
  SETUP_STEP1="1. Your copy is already on its branch \`$BRANCH\` and has no remote; confirm with \`git status\` and commit only there."
  FORGE_RULE_LINE="Do not use gh, git push, or any other forge access from this machine; firstmate does every forge operation. There is no browser tool here; report a needed browser action instead of installing one."
  RULE1=$(fm_remote_ship_rule_one "$MODE" "$BRANCH") || exit 1
  DOD=$(fm_remote_dod_block "$MODE" "$BRANCH" "$MACHINE" "$REMOTE_CHANNEL") || exit 1
else
RULE1=$(fm_ship_rule_one "$MODE" "$ID" "$BRANCH" "$FORGE" "$BASE_BRANCH") || exit 1
DOD=$(fm_dod_block "$MODE" "$ID" "$BRANCH" "$FORGE" "$BASE_BRANCH" "$UPSTREAM_CONSENT" "$DELIVERY_SURFACE") || exit 1
fi

cat > "$BRIEF" <<EOF
You are a crewmate: an autonomous worker agent managed by firstmate. Work on your own; do not wait for a human.

$TASK_SECTION

$SOURCE_QUOTES

$HERDR_SECTION

# Setup
$SETUP_BASE

**Verify isolation before anything else.** Run \`pwd -P\` and \`git rev-parse --show-toplevel\`; both must resolve to the disposable task worktree you were launched in, such as a treehouse pool path, not the primary checkout firstmate operates from.
The path check is authoritative: \`git rev-parse --git-dir\` and \`git rev-parse --git-common-dir\` can help inspect the repo, but they do not prove you are outside the primary checkout.
If the top-level path is the primary checkout or not the worktree you were launched in, STOP - do not branch or commit here - append \`blocked [at=<epoch>]: launched in primary checkout, not an isolated worktree\` to the status file and stop.

$SETUP_STEP1$SETUP2

# Rules
$RULE1
2. Keep project edits inside this worktree and reserve \`$SCRATCH_DIR\` for reports, ledgers, logs and small evidence.
   Put bulky regenerable output such as model weights, runtime copies, caches and build output in the task's temporary directory or a shared cache.
   Outside the worktree, write only that task material and the status and steering-inbox records authorized below.
   Leave the worktree clean before reporting done.
   When clearing scratch folders, use a guarded explicit path such as \`rm -rf -- "\${DIR:?}/sub"\`, never \`cd\` then \`rm -rf\` with a relative glob.
3. $FORGE_RULE_LINE
4. Report status by appending one line:
   \`$STATUS_APPEND\`
   States: working, needs-decision, blocked, $PAUSED_VERB, done, failed.
   Substitute \`<epoch>\` with the current Unix time in seconds - run \`date +%s\` and write the number it printed; a stamp that is not plain digits records no time at all.
   Each append wakes firstmate, so report sparingly: only phase changes a supervisor
   would act on (setup done, bug reproduced, fix implemented, validation passed) and the
   needs-decision/blocked/paused/done/failed states. No step-by-step FYI progress lines;
   firstmate reads your pane for that.
   Whenever you mention a PR anywhere - a status line, your terminal, a summary - write its full
   https:// URL exactly as the forge printed it, never a bare number such as "PR 108"; firstmate
   copies that URL from your line rather than assembling one.
   A mid-task \`working:\` line (including setup complete) is nonterminal: do not end the
   turn after it; continue the same stage until a defined \`done:\` gate under Definition of done.
$CREWMATE_PAUSE_INSTRUCTIONS
5. If you hit the same obstacle twice, append \`blocked [at=<epoch>]: {why}\` and stop; firstmate will help.
6. If a decision belongs above the implementation worker (product choices, destructive actions),
   append \`needs-decision [at=<epoch>]: {summary of options}\` and stop. Firstmate will reply with the decision.
$ASK_USER_BLOCK
   A decision or blocker you opened stays open until a \`resolved\` line carrying its exact key lands; a later \`done:\` or \`working:\` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that closing line at answer time; when a blocker or wait clears WITHOUT a firstmate reply, append \`resolved [at=<epoch>]: {how it cleared}\` yourself (same \`[key=<slug>]\` if you opened it with one) as you resume.
$SHARED_INFRA_RULE

$WAIT_BLOCK$INBOX_SECTION

# Project memory
A project's \`AGENTS.md\` or \`CLAUDE.md\` is loaded into every agent session in that project, so edit it only to correct information that is factually wrong - including information your own change made wrong - and never to add knowledge because it is missing.
A correction edits only the wrong text: do not run \`$FM_ROOT/bin/fm-ensure-agents-md.sh\`, create either file, or add sections, headings, or pointers alongside it.

$DOD
EOF
append_resource_locks
append_brief_include
if [ "$FORGE" = none ]; then
  echo "scaffolded: $BRIEF (ship, mode=$MODE$PLACEHOLDER_NOTE)"
else
  echo "scaffolded: $BRIEF (ship, mode=$MODE forge=$FORGE$PLACEHOLDER_NOTE)"
fi
