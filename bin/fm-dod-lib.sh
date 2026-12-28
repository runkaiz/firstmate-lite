#!/usr/bin/env bash
# Single owner of a ship task's mode-specific "Definition of done" block and of
# the named-head reachability gate that accepts a ship `done:` claim.
# Sourced by bin/fm-brief.sh, which renders it into a generated ship brief, and by
# bin/fm-promote.sh, which renders it into the ship instructions a promoted scout
# receives. Both paths must hand the worker the same contract: a promoted
# no-mistakes worker that never received the ask-user escalation rule or the
# `--yes` ban is the exact delivery hole this single owner exists to close.
# fm_dod_block <no-mistakes|direct-PR|local-only> <task-id> [branch] [<forge>]
# prints the block on stdout with no trailing blank line. The caller validates the
# mode; an unknown mode is refused rather than silently rendered as the pipeline
# contract.
# The optional third argument is the task's full ship-branch name (a project's
# registered prefix may replace the legacy `fm/` one); it defaults to `fm/<task-id>`
# and is the immutable task branch rendered in every delivery contract.
# The optional fifth argument is the task's base branch from bin/fm-brief.sh
# --base-branch; empty means the repository default. A named base is the branch
# the worker starts from, never pushes to, and targets with its pull request, and
# fm_base_branch_valid refuses it where no pull request carries the work.
# The optional sixth argument is the task's recorded upstream consent for a
# firstmate-repository contribution (bin/fm-role-lib.sh owns the boundary): a
# captain-approved <host>/<owner>/<repo> publication scope for this one task,
# rendered as an `upstream-consent=<scope>` suffix token on the Delivery
# contract line so brief, spawn record, and worker instructions agree.
# bin/fm-crew-state.sh checks current state, bin/fm-pr-check.sh checks PR
# registration, and bin/fm-pr-merge.sh rechecks a changed merge candidate.
# A ship `done:` cannot pass the gate while the named head exists only in
# the worker's disposable copy.
# The check tests that head, not whether some branch moved. In no-mistakes
# mode the pre-validation done summary is a pipeline handoff and is not gated;
# a CI-ready report or a report containing a recognized PR URL is gated against
# the named head, even without green-check wording.
# Recorded GitHub PR heads and confirmed merge receipts can prove reachability.
# In no-mistakes mode, reachability cannot prove that a rewritten push target
# still contains the validated work. The task run's recover_remote_rewritten
# action blocks completion even with a green forge head. Registration must
# resolve the current branch's run or establish its absence before accepting
# publication evidence. A failed inventory read cannot establish absence.
# Teardown remains the complete landed-work discard gate.
# The machine-readable Delivery contract and Ship branch lines bind dispatch
# to the worker instructions. Only GitHub/local delivery is supported.
# PR delivery requires a non-draft pull request read back from GitHub.
# bin/fm-pr-check.sh refuses draft monitoring using the merge-time draft reader.
# This file is the one owner of the no-mistakes `--intent` contract: only the
# brief's `## Captain's intent` subsection plus later captain words, never
# `## Firstmate spec` and never the worker's own tradeoffs.
# Author the subsection body and later relays as the actual words, without
# adding speaker labels or direct address: the heading supplies provenance and
# is not part of --intent. A legacy mixed Task instead marks each captain line
# with `[captain] `; the selector returns its words, not that metadata prefix,
# and fm_brief_intent_overlay delivers them.
# fm_brief_intent_overlay states that contract once per worker: bin/fm-spawn.sh
# closes every pipeline launch with it and bin/fm-promote.sh the ship
# instructions, so the Definition of done never repeats it.
# That selector skips fenced blocks and indented examples like the heading
# reader, so a quoted `Captain:` sample is never authorized intent.
# Previously stored speaker labels remain readable for compatibility only.
# Never scrub literal examples or other content the captain actually supplied.
# The string passed must be self-sufficient - it plus the codebase reconstructs
# roughly the same specification - so a report, decision, or PR the intent
# refers to is written into it as substance, never left as a pointer.
# bin/fm-brief.sh scaffolds those two `# Task` subsections; bin/fm-spawn.sh and
# bin/fm-promote.sh refuse leftover `{TASK}` / `{FIRSTMATE_SPEC}` placeholders
# and a `## Captain's intent` line opening with a Captain label or address
# through the helpers below. Other mentions of `--intent` point here rather than
# restating the rule.
# Every heredoc here stays outside a command substitution: `VAR=$(cat <<EOF ...)`
# breaks parsing of the whole file on Bash 3.2 (tests/fm-brief.test.sh).
# fm_brief_worker_role owns the ship/scout role scope. bin/fm-spawn.sh is its
# emitter, supplying it first in every ship/scout launch brief. It names the one task-owned steering inbox without
# relaxing isolation from every other home's endpoint namespace. Like
# fm_brief_intent_overlay it is a distinctly titled launch section that states
# its own precedence, so a brief or project instruction that authors a
# conflicting role is superseded rather than duplicated.
# See fm-spawn.sh for when to pass the optional Firstmate checkout path.
# With that path, the role includes Firstmate's project guidance and names
# the skill file as a fallback for sessions that do not register the skill.
# The Claude launch grants access to the skills directory holding that file.
# The role asks for context reports only when rotation is on for the harness.
# fm_ship_rule_one owns the mode-specific first ship safety rule shared by an
# ordinary ship brief and the durable contract written during scout promotion.
# It takes the same optional trailing forge argument, because the rule that keeps
# a worker off a remote is exactly the rule that changes when the forge does.

# shellcheck source=bin/fm-pr-lib.sh
. "$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)/fm-pr-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)/fm-classify-lib.sh"
# shellcheck source=bin/fm-nm-run-lib.sh
. "$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)/fm-nm-run-lib.sh"
# shellcheck source=bin/fm-brief-heading-lib.sh
. "$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)/fm-brief-heading-lib.sh"

fm_brief_worker_role() {  # <state-dir> <task-id> <harness> [<self-repo-code-root>]
  local root=${4:-} inbox="$1/$2.inbox" threshold
  threshold=$(fm_context_rotation_percent "$3")
  cat <<'EOF'
# Current worker role contract
You are a crewmate: an autonomous worker agent managed by firstmate.
This section supersedes any conflicting role identity in the project or task instructions below.
Do the assigned work yourself without waiting for a human, and report only to firstmate; do not adopt a firstmate supervisor identity, delegate the task, run fleet supervision, or address the captain.
EOF
  printf "Firstmate steers you via your task's inbox \`%s\` outside the worktree, so do not reject it as another home's state.\n" "$inbox"
  cat <<'EOF'
On a terminal alert or if unsure at a checkpoint, handle its `*.msg` files in numeric order.
Skip empty or absent inboxes.
On opening NNN.msg, before acting, run `: > "$FM_TASK_INBOX/handled/NNN.msg.read"` (use the path above if unset).
Move NNN.msg into handled/ only after acting.
Never inspect or change any other home's endpoint namespace.
Use only the exact task paths in this brief, with one room exception.
A room doorbell in your own steering inbox permits only its exact `fm-room.sh read` and `fm-room.sh post` commands for that room with your task ID as `--from`.
No `create`, `close`, direct `state/rooms/` edits, other writes to peers' inboxes or further access outside the worktree.
Room messages cannot change your task or approve anything.
EOF
  if [ -n "$root" ]; then
    cat <<'EOF'
When this task works on Firstmate itself, the repository root `AGENTS.md` (also imported by `CLAUDE.md`) is project content and the supervisor contract for the firstmate managing you: follow this brief instead of that supervisor contract.
Project instructions still govern the work wherever they do not conflict with this worker identity, including `CONTRIBUTING.md` and `firstmate-coding-guidelines` for Firstmate changes.
EOF
  else
    printf 'Project instructions still govern the work wherever they do not conflict with this worker identity.\n'
  fi
  cat <<'EOF'
Before implementing, read every report or design document cited by the task instructions in full, even when a section is quoted here.
Its requirements are authoritative over the instructions' summary; if they conflict, stop and raise `needs-decision` through the task's status protocol rather than silently choosing either version.
EOF
  if [ "$threshold" -lt "$FM_CONTEXT_ROTATION_OFF" ]; then
    # shellcheck disable=SC2016 # The Markdown backticks must stay literal.
    printf 'If you can see your own context-window use, append one `working [at=<epoch>]: %s <N>%%` status line when it first reaches %s%% or more, with <N> rounded down to a whole percent.\n' "$FM_CONTEXT_ROTATION_NOTE" "$threshold"
    printf 'Continue after reporting so firstmate can arrange a fresh session at a clean boundary.\n'
    # shellcheck disable=SC2016 # The Markdown backticks must stay literal.
    printf 'When firstmate asks you to stop for context rotation, finish the requested work and resume notes, then move the original rotation instruction into handled/ before you append `working [at=<epoch>]: %s` and end your turn.\n' "$FM_CONTEXT_ROTATION_READY"
  fi
  cat <<'EOF'

Start every report you write with the fixed heading `## Summary` on its first line.
Keep the section to 15 lines or fewer, including the heading.
State the verdict or result, decisions needed from the captain (or "none"), and paths to any review artifacts.
Put supporting detail under later headings.
EOF
  [ -z "$root" ] ||
    printf "If the \`firstmate-coding-guidelines\` skill name does not resolve in this session, read \`%s/.agents/skills/firstmate-coding-guidelines/SKILL.md\` instead.\n" "$root"
}

# How a worker on <harness> holds a wait, emitted by bin/fm-spawn.sh into every
# ship/scout launch because only the launch knows the runtime. Rule 4 of the
# brief owns how the wait is declared. config/wait-no-turns
# (docs/configuration.md) adds the lines that keep a waiting worker from
# spending turns.
# shellcheck disable=SC2016 # Literal Markdown backticks.
fm_worker_wait_block() {  # <harness>
  local ceiling='Assume a tool call lasts at most 10 minutes.'
  printf '# Waiting\n'
  if fm_worker_wait_no_turns; then
    cat <<'EOF'
Every turn resends your whole context, so a wait must cost no turns.
After you append `needs-decision:` or `blocked:`, end your turn at once and check nothing: the answer arrives as a terminal message that starts your next turn.
For external conditions outside a pipeline drive, run a command that returns when the state changes, such as `gh pr checks <pr> --watch` or `until <condition>; do sleep 30; done`.
Never spend turns on `sleep` followed by a status check, and never background a command in order to poll it.
Do not poll or list the inbox while waiting; a waiting instruction rings.
EOF
  fi
  case "$1" in
    claude*)
      cat <<'EOF'
For a non-pipeline job that finishes on its own and may outlast one tool call, use the Bash tool's `run_in_background`, declare the wait, and end your turn for the exit wake.
While it runs, never poll or re-issue the wait.
A foreground call allows a `timeout` of up to 600000 ms.
For a long-lived service, background its launcher and wait only for readiness: background a separate readiness check and end your turn for the check's exit wake.
EOF
      ;;
    *)
      case "$1" in
        pi*) ceiling='Give it a `timeout` of at most 2700 seconds.' ;;
        codex*) ceiling='If the tool yields a session, block on empty `write_stdin` polls of up to 300000 ms.' ;;
      esac
      printf '%s\n' \
        'For a non-pipeline job that finishes on its own and may outlast one tool call, use one blocking call at the longest timeout allowed unless told to background it.' \
        "$ceiling" \
        'If that wait times out, repeat it at once without text, a status append, or a check.' \
        'For a long-lived service, background its launcher and wait only for readiness.'
      ;;
  esac
  printf 'After use, stop the service and verify its resources are released.\n'
}

# How a worker on <harness> holds a no-mistakes drive call. bin/fm-spawn.sh puts
# it in a no-mistakes ship launch and bin/fm-promote.sh in the instructions a
# running scout receives, so the Definition of done stays runtime-neutral.
fm_worker_drive_block() {  # <harness>
  printf '# Pipeline drive calls\n'
  case "$1" in
    claude*)
      cat <<'EOF'
Start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool's `run_in_background`, including reattachment calls.
End your turn and read its return on the exit wake.
Do not poll the background task, re-issue a blocking wait, or start another drive while it runs.
EOF
      ;;
    *)
      if fm_worker_wait_no_turns; then
        cat <<'EOF'
Use one foreground drive call at a time.
When starting `no-mistakes axi run`, set `--wait` (default 8m) below your command limit.
Do not substitute a timer for the drive.
EOF
      else
        printf 'Always background the drive call, including reattachments, and read its return when it finishes.\n'
      fi
      ;;
  esac
}

fm_worker_wait_no_turns() {
  [ -e "${CONFIG:-${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}}/wait-no-turns" ]
}

# Closed-set gate shared by every forge-aware renderer and bin/fm-brief.sh, so a
# caller cannot reach a half-rendered contract. local-only is refused rather than
# rendered with an inert annotation: it publishes nothing, and its landing
# fast-forwards local main with content the review server has never seen.
fm_forge_valid_for_mode() {  # <forge> <mode> <caller>
  local forge=$1 mode=$2 caller=$3
  case "$forge" in
    none) ;;
    *)
      echo "error: $caller: unknown forge '$forge' (only GitHub/local delivery is supported; expected none)" >&2
      return 1 ;;
  esac
  if [ "$forge" != none ] && [ "$mode" = local-only ]; then
    echo "error: $caller: forge=$forge cannot ship mode=local-only - that mode publishes nothing, so a forge has no meaning there, and its landing would fast-forward local main with content the review server has never seen; ship no-mistakes or direct-PR, which publish through the forge" >&2
    return 1
  fi
  return 0
}

fm_base_branch_valid() {  # <base> <mode> <forge> <caller>
  local base=$1 mode=$2 forge=$3 caller=$4
  [ -n "$base" ] || return 0
  if [ "${base#-}" != "$base" ] || ! git check-ref-format --branch "$base" >/dev/null 2>&1; then
    echo "error: $caller: base branch '$base' is not a valid git branch name" >&2
    return 1
  fi
  if [ "$mode" = local-only ]; then
    echo "error: $caller: a base branch cannot ship mode=local-only, whose landing fast-forwards local main; ship no-mistakes or direct-PR, which open a pull request against the base" >&2
    return 1
  fi
  if [ "$forge" != none ]; then
    echo "error: $caller: a base branch is not supported on forge=$forge" >&2
    return 1
  fi
  return 0
}

# Print the value of every "Base branch: <name>" line that directly follows the
# base-variant Setup sentence bin/fm-brief.sh writes; return 1 when there is
# none. Any other "Base branch:" line is prose and ignored.
fm_brief_base_branches() {  # <brief>
  fm_brief_heading_parse "$1" '' unfenced | awk '
    setup && sub(/^Base branch: /, "") { print; n++ }
    { setup = /^You are in a disposable git worktree of .*, at a detached HEAD on a clean copy of its base branch\.$/ }
    END { exit !n }
  '
}

fm_ship_rule_one() {  # <no-mistakes|direct-PR|local-only> <task-id> [branch] [<forge>] [<base>]
  local mode=$1 id=$2 forge=${4:-none} base=${5:-}
  local branch=${3:-fm/$id} target='the default branch'
  fm_forge_valid_for_mode "$forge" "$mode" fm_ship_rule_one || return 1
  fm_base_branch_valid "$base" "$mode" "$forge" fm_ship_rule_one || return 1
  [ -z "$base" ] || target="the base branch \`$base\` or the default branch"
  case "$mode" in
    direct-PR)
      printf '%s\n' "1. Never push to $target (push only your \`$branch\` branch). Never merge a PR."
      ;;
    local-only)
      printf '%s\n' "1. Never push to any remote and never open a PR. Work only on your \`$branch\` branch; firstmate handles the merge into local \`main\`."
      ;;
    no-mistakes)
      printf '%s\n' "1. Never push to $target. Never merge a PR."
      ;;
    *)
      echo "error: fm_ship_rule_one: unknown delivery mode '$mode'" >&2
      return 1
      ;;
  esac
}

# Return 0 when a Task subsection still consists only of its scaffold
# placeholder. A missing file and legacy briefs carry no such placeholders.
fm_brief_task_placeholders_present() {  # <file>
  local file=$1 intent spec
  [ -f "$file" ] || return 1
  intent=$(fm_brief_task_heading_body "$file" "## Captain's intent")
  spec=$(fm_brief_task_heading_body "$file" "## Firstmate spec")
  [ "$(printf '%s' "$intent" | tr -d '[:space:]')" = '{TASK}' ] && return 0
  [ "$(printf '%s' "$spec" | tr -d '[:space:]')" = '{FIRSTMATE_SPEC}' ] && return 0
  return 1
}

# Print the words of every provenance-marked line in a legacy `# Task` body.
# The marker is read the way bin/fm-brief-heading-lib.sh reads a heading: a
# line inside a ``` or ~~~ fenced block, or indented four spaces or a tab as an
# indented example, is never a marked line, so a fenced `Captain:` sample cannot
# pass the provenance gate as the ship contract's intent (issue 3608).
fm_brief_marked_captain_words() {  # <task-body>
  fm_brief_heading_parse - '' unfenced <<< "$1" | awk '
    {
      scan = $0
      spaces = 0
      while (spaces < 3 && substr(scan, 1, 1) == " ") {
        scan = substr(scan, 2)
        spaces++
      }
      if (substr(scan, 1, 1) ~ /^[ \t]$/) next
      if (match(scan, /^(\[captain\]|Captain('\''s (words|ask|intent))?:)[[:space:]]*/)) {
        words = substr(scan, RLENGTH + 1)
        if (words ~ /[^[:space:]]/) print words
      }
    }
  '
}

# The launch's closing --intent contract. A brief with a `## Captain's intent`
# subsection already carries the exact words once, so it gets only the pointer;
# a legacy mixed Task passes its extracted words, which are rendered here.
fm_brief_intent_overlay() {  # [<legacy-captain-intent>]
  cat <<'EOF'

# Current no-mistakes intent contract
EOF
  if [ -n "${1:-}" ]; then
    cat <<'EOF'
This section supersedes every earlier brief instruction about constructing `--intent`, but not later clarifications actually supplied by the captain.
Use as `--intent` everything under the heading below through the end of this brief, including nested subheadings, plus any later words the captain actually supplied, without speaker labels or direct address; never include Firstmate specification, constraints, decisions, or other mixed Task content.
EOF
  else
    cat <<'EOF'
This section supersedes every earlier brief instruction about constructing `--intent`, and the no-mistakes skill's advice to enrich it.
Use as `--intent` the whole body of `## Captain's intent` under `# Task`, plus any later words the captain actually supplied, without speaker labels or direct address.
Include no other brief content: not `## Firstmate spec`, later Firstmate constraints, or your own decisions and tradeoffs.
EOF
  fi
  cat <<'EOF'
The string must be self-sufficient: with the codebase, it must let a reader reconstruct roughly the same specification.
Where it refers to a report, decision, or PR, write the substance of the referenced items into it in the captain's terms, not only the pointer.
EOF
  [ -z "${1:-}" ] || printf '\n## Captain intent authorized for --intent\n%s\n' "$1"
}

# Accept the current two-subsection contract only when both bodies have content;
# briefs predating that contract remain valid when their # Task body has content.
fm_brief_task_content_valid() {  # <file>
  local file=$1 intent spec task has_intent=0 has_spec=0
  [ -f "$file" ] && [ -r "$file" ] || return 1
  fm_brief_task_heading_present "$file" "## Captain's intent" && has_intent=1
  fm_brief_task_heading_present "$file" "## Firstmate spec" && has_spec=1
  if [ "$has_intent" -eq 1 ] || [ "$has_spec" -eq 1 ]; then
    [ "$has_intent" -eq 1 ] && [ "$has_spec" -eq 1 ] || return 1
    intent=$(fm_brief_task_heading_body "$file" "## Captain's intent")
    spec=$(fm_brief_task_heading_body "$file" "## Firstmate spec")
    [ -n "$(printf '%s' "$intent" | tr -d '[:space:]')" ] || return 1
    [ -n "$(printf '%s' "$spec" | tr -d '[:space:]')" ] || return 1
    return 0
  fi
  task=$(fm_brief_heading_body "$file" "# Task")
  [ -n "$(printf '%s' "$task" | tr -d '[:space:]')" ]
}

# Print the first `## Captain's intent` body line that opens with an operator
# address spelling; fail when there is none. The body is never rewritten.
fm_brief_intent_address_line() {  # <file>
  fm_brief_task_heading_body "$1" "## Captain's intent" | awk '
    /^[[:space:]]*(Captain('\''s (words|ask|intent))?:|Captain,)/ { print; found = 1; exit }
    END { exit !found }
  '
}

# The `nm-<run>-<step>` decision key this block mandates is the shape
# status_has_open_needs_decision in bin/fm-classify-lib.sh binds to a run.
fm_ask_user_escalation_block() {  # <data-dir> <task-id>
  local data=$1 id=$2
  cat <<EOF
   For a no-mistakes ask-user gate, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to \`$data/$id/nm-<run>-findings.txt\`, then report the gate with
   \`needs-decision [at=<epoch>] [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=$data/$id/nm-<run>-findings.txt\`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.
EOF
}

# The routine live-surface gate: no-mistakes' test step asks "this change has
# no live-validatable surface; proceed without live validation?" when nothing
# executable changed, and accepting it (approve, never skip) is the one obvious
# answer for a text-only change.
# Succeed only when <key> is an open needs-decision in <status-file> shaped
# nm-<run>-test, whose newest opening line names a regular snapshot file= (the
# format fm_ask_user_escalation_block above mandates) in which every finding is
# authority ask-user with that exact question opening its description.
# Callers source bin/fm-classify-lib.sh.
FM_ASK_USER_LIVE_SURFACE_QUESTION='this change has no live-validatable surface; proceed without live validation?'
fm_ask_user_live_surface_only() {  # <status-file> <key>
  local status=$1 key=$2 open line verb file=''
  case "$key" in nm-?*-test) ;; *) return 1 ;; esac
  [ -f "$status" ] && [ ! -L "$status" ] || return 1
  open=$(status_open_decisions "$status") || return 1
  [ "$(_fm_open_set_verb "$open" "$key")" = needs-decision ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    status_line_verb "$line" verb
    [ "$verb" = needs-decision ] && [ "$(_fm_decision_key "$line")" = "$key" ] || continue
    file=$(status_line_note "$line" | sed -n 's/.*[[:space:]]file=\([^[:space:]]*\).*/\1/p')
  done < "$status"
  [ -n "$file" ] && [ -f "$file" ] && [ ! -L "$file" ] || return 1
  awk -v q="$FM_ASK_USER_LIVE_SURFACE_QUESTION" '
    function finish() {
      if (open) { n++; if (auth != "ask-user" || index(desc, q) != 1) bad = 1 }
      open = 0; auth = ""; desc = ""
    }
    /^id:/ { finish(); open = 1; next }
    open && /^authority:/ { sub(/^authority:[[:space:]]*/, ""); auth = $0; next }
    open && /^description:/ { sub(/^description:[[:space:]]*"?/, ""); desc = $0; next }
    END { finish(); exit !(n > 0 && !bad) }
  ' "$file"
}

# Recovery and the CI-only handoff matter only once validation starts, so the
# launch carries fm_nm_recovery_pointer to a per-task file instead of the text.
# bin/fm-spawn.sh writes that file on every pipeline launch and relaunch, and
# bin/fm-promote.sh when a running scout becomes a pipeline ship.
FM_NM_RECOVERY_BASENAME=pipeline-recovery.md

fm_nm_recovery_pointer() {  # <task-data-dir>
  cat <<EOF
Make every drive call as your \`# Pipeline drive calls\` instructions say.
Before your first drive call in each session, read \`$1/$FM_NM_RECOVERY_BASENAME\`: it owns what to do when a drive call returns without a gate or outcome, and when to hand off a CI-only wait.
EOF
}

fm_nm_recovery_text() {  # <task-id>
  local ci_command
  printf -v ci_command 'FM_HOME=%q FM_STATE_OVERRIDE=%q %q arm %q' "${FM_HOME:-${FM_ROOT:-}}" "${STATE:-${FM_HOME:-${FM_ROOT:-}}/state}" "${BASH_SOURCE[0]%/*}/fm-procevent-ci.sh" "$1"
  cat <<EOF
# No-mistakes drive recovery
Only a drive call's return reports the green PR: \`no-mistakes axi status\` never reports \`checks-passed\` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome.

When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - and before you append \`blocked:\` about the pipeline, run \`no-mistakes daemon status\` and \`no-mistakes axi status\` once each.
If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append \`blocked [at=<epoch>]: {the daemon error}\` and stop, even when the run record still says running or fixing.
A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.
Otherwise apply the CI-only handoff below when it qualifies; if it does not, reattach at once by re-running \`no-mistakes axi run\` without flags, and never resend the same \`respond\`, which could answer the next gate unread.
Reattached, once checks are green it returns \`checks-passed\` immediately; if it refuses because no run is active, read the finished outcome from \`no-mistakes axi status\`.

CI-only handoff (always enabled): it qualifies when that status shows only CI still running and every preceding step completed (a skipped rebase is allowed).
Then do not reattach; delegate the next drive return using \`$ci_command\`.
On confirmed listener success, append one \`paused [at=<epoch>]: CI wait delegated for <the PR URL arming printed>; waiting for the bound no-mistakes gate or outcome\` status and END YOUR TURN.
Run no other drive, forge watch, inbox poll, timer or background monitor while that registration owns the wait.
If arming refuses before registration or confirms retirement, keep driving and report the refusal. On any other failure, including a timeout or an existing or uncertain registration, stop driving and report the ownership issue to firstmate. Never claim an unconfirmed handoff.
When firstmate returns the captured result, read it and resume the original run through its AXI commands; the capture never proves pipeline success.
EOF
}

fm_nm_write_recovery() {  # <task-data-dir> <task-id>
  local tmp="$1/.$FM_NM_RECOVERY_BASENAME.${BASHPID:-$$}"
  if fm_nm_recovery_text "$2" > "$tmp" && mv -f "$tmp" "$1/$FM_NM_RECOVERY_BASENAME"; then
    return 0
  fi
  rm -f -- "$tmp"
  echo "error: could not write $1/$FM_NM_RECOVERY_BASENAME" >&2
  return 1
}

fm_nm_driving_block() {  # <task-id>
  cat <<EOF
You drive no-mistakes by responding to its gates, not by implementing fixes: do not hand-edit, commit, or fix findings yourself while a run is active.
Follow the guidance no-mistakes itself provides for the mechanics: /no-mistakes, \`no-mistakes axi run --help\`, and the \`help\` lines in each \`axi\` response.

Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry.
EOF
  fm_nm_recovery_pointer "${DATA:-${FM_HOME:-${FM_ROOT:-}}/data}/$1"
  cat <<'EOF'

Two firstmate rules are absolute:
- ask-user findings are never yours to answer: escalate to firstmate using rule 6's ask-user format and stop.
  Firstmate applies `ask-user-authority` and obtains any required captain decision.
  When the decision comes back, feed it to the gate with `no-mistakes axi respond` and let the pipeline apply it.
- NEVER pass `--yes` (or `-y`) to `no-mistakes axi run` or `no-mistakes axi respond`. It is banned fleet-wide.
  It auto-resolves every gate including ask-user findings with no escalation, and answering your own ask-user finding is a hard rule violation.
EOF
}



fm_delivery_surface_valid() {  # <surface>
  case "$1" in
    internal-only|product-facing|mixed|unknown) return 0 ;;
    *) echo "error: --delivery-surface must be internal-only, product-facing, mixed, or unknown" >&2; return 1 ;;
  esac
}

fm_dod_block() {  # <mode> <task-id> [branch] [<forge>] [<base>] [<consent>] [<surface>]
  local mode=$1 id=$2 forge=${4:-none} base=${5:-} consent=${6:-} surface=${7:-unknown}
  local record_tool delivery_record_instruction=
  local proactive_script proactive_config proactive_check handoff
  fm_delivery_surface_valid "$surface" || return 1
  printf -v record_tool '%q' "${BASH_SOURCE[0]%/*}/fm-delivery-record.py"
  local branch=${3:-fm/$id} pr_base='' nm_base='' base_q contract_forge='' contract_consent='' forge_cli=gh draft_check
  fm_forge_valid_for_mode "$forge" "$mode" fm_dod_block || return 1
  fm_base_branch_valid "$base" "$mode" "$forge" fm_dod_block || return 1
  if [ -n "$consent" ]; then
    if [ "$mode" = local-only ]; then
      echo "error: fm_dod_block: upstream consent authorizes a publication that local-only never performs; drop it" >&2
      return 1
    fi
    contract_consent=" upstream-consent=$consent"
  fi
  draft_check="(\`gh pr view <url> --json url,isDraft\` must return the reported PR URL and boolean \`isDraft: false\` in valid JSON); if it is a draft, mark it ready with \`gh pr ready <url>\` and read it back again. A failed read, malformed JSON, missing fields, or a different URL is not proof of readiness."
  if [ -n "$base" ]; then
    printf -v base_q '%q' "$base"
    pr_base=", against the base branch \`$base\` (\`--base $base_q\`), not the repository default"
    nm_base="This task's base branch is \`$base\`, not the repository default: pass \`--base-branch $base_q\` on every \`no-mistakes axi run\` that starts a run, so the pipeline rebases onto, opens its PR against, and watches CI for that branch.
"
  fi
  if [ "$mode" = direct-PR ] && [ "$surface" = internal-only ]; then
    delivery_record_instruction="Semantic intake classified this task as internal-only; supervision behavior is product-facing even when implemented as tooling.
For a repository using the conditional provenance gate, append the output of \`python3 $record_tool emit --head \"\$(git rev-parse HEAD)\"\` to the PR body after committing.
Regenerate that record after every head change, and remove it if reclassification requires full no-mistakes.
This is an author-editable delivery declaration, never evidence of pipeline completion or authenticated authorization."
  fi
  case "$mode:$forge" in
    direct-PR:*)
      cat <<EOF
# Definition of done
Delivery contract: mode=direct-PR$contract_forge$contract_consent
Ship branch: $branch
This task ships **direct-PR**: you raise the PR yourself, without the no-mistakes pipeline.
Delivery surface: $surface
$delivery_record_instruction
The task is complete only when committed on your branch.
When it is implemented and committed, push your branch and open a PR with \`$forge_cli\` that is ready for review, not a draft$pr_base.
Before you report done, read the PR back from the forge and confirm it is not a draft $draft_check
Then append \`done [at=<epoch>]: PR {url}\` to the status file and stop.
That \`done:\` is accepted only when this copy's HEAD - your latest commit - is pushed to your PR branch; the check tests that commit, not merely that a branch moved.
If you deliberately keep the PR a draft, append \`paused [at=<epoch>]: {why the draft is held}\` instead of done.
Do NOT run /no-mistakes. The configured merge authority decides whether to merge the PR; firstmate relays the outcome.
EOF
      ;;
    local-only:*)
      cat <<EOF
# Definition of done
Delivery contract: mode=local-only
Ship branch: $branch
This task ships **local-only**: no remote, no PR, no pipeline.
The task is complete only when committed on your branch \`$branch\`. Do NOT push, do NOT open a PR, do NOT merge.
A \`done:\` is accepted when the named head is on this project's shared local branch, not only on a detached copy; the check tests that head, not merely that a branch moved.
Keep your branch a clean fast-forward onto the current default branch - if \`main\` has advanced, rebase onto it so the eventual merge stays a fast-forward.
When it is implemented and committed, append \`done [at=<epoch>]: ready in branch $branch\` to the status file and stop.
The configured merge authority approves the ready branch, then firstmate merges it into local \`main\` through the guarded fast-forward path.
EOF
      ;;
    no-mistakes:*)
      # shellcheck disable=SC2016 # Literal instructions for the worker.
      handoff='When you believe it is complete, append `done [at=<epoch>]: {summary}` to the status file and stop.
Firstmate will then instruct you to run /no-mistakes to validate and ship a PR.
That first `done:` is the handoff that starts the pipeline, which owns the push; it is not a request to push from this copy.'
      proactive_script="$(cd "${BASH_SOURCE[0]%/*}" && pwd)/fm-proactive.sh"
      proactive_config="${CONFIG:-${FM_CONFIG_OVERRIDE:-${FM_HOME:-${FM_ROOT_OVERRIDE:-${proactive_script%/bin/*}}}/config}}"
      if [ "$(FM_CONFIG_OVERRIDE="$proactive_config" "$proactive_script" status)" = 'PROACTIVE MODE: on' ]; then
        printf -v proactive_check 'FM_CONFIG_OVERRIDE=%q bash %q status' \
          "$proactive_config" "$proactive_script"
        handoff="When implementation is committed and ready for validation, run \`$proactive_check\` once.
If it reports \`PROACTIVE MODE: on\`, invoke /no-mistakes immediately on this same worker, without an intermediate done declaration.
Explicit validation stops, holds, unmet dependencies, and task constraints still win.
If mode is off or unreadable, append \`done [at=<epoch>]: {summary}\` to the status file and stop; firstmate will instruct you to run /no-mistakes.
The selected full pipeline owns the push in either case."
      fi
      cat <<EOF
# Definition of done
Delivery contract: mode=no-mistakes$contract_forge$contract_consent
Ship branch: $branch
The task is complete only when committed on your branch.
Do not add fallbacks, aliases, or compatibility branches the request does not need.
Fix every sibling site of a defect in one pass.
$handoff
${nm_base}
EOF
      fm_nm_driving_block "$id"
      cat <<EOF

After /no-mistakes reports CI green (do not wait for it to monitor until merge), read the PR back from the forge and confirm it is not a draft $draft_check
Then append \`done [at=<epoch>]: PR {url} checks green\` and stop.
That \`done:\` is accepted only when this copy's HEAD is a commit the /no-mistakes run pushed, so commit nothing after the run.
If you deliberately keep the PR a draft, append \`paused [at=<epoch>]: {why the draft is held}\` instead of done.
EOF
      ;;
    *)
      echo "error: fm_dod_block: unknown delivery mode '$mode'" >&2
      return 1 ;;
  esac
}

# 0 when <sha> is contained in a ref under <namespace> in <repo>.
# --contains tests that exact commit, so a branch that moved to a different
# tip does not count.
fm_dod_ref_contains() {  # <repo> <ref-namespace> <sha>
  local repo=$1 ns=$2 sha=$3 hit
  [ -n "$repo" ] && [ -d "$repo" ] || return 1
  [ -n "$sha" ] || return 1
  hit=$(git -C "$repo" for-each-ref --format='%(refname)' --contains="$sha" --count=1 "$ns" 2>/dev/null) || return 1
  [ -n "$hit" ]
}

# 0 when a done: note reports the no-mistakes CI-ready PR (`PR <url> checks
# green`, with any surrounding text). bin/fm-crew-state.sh takes its CI-ready
# path on this same test, so every CI-ready line it acts on is gated.
fm_dod_note_reports_ci_ready() {  # <note>
  case "$1" in
    *PR*"checks green"*|*"checks green"*PR*) return 0 ;;
  esac
  return 1
}



# 0 when this ship done: is one the named-head gate must accept or refuse.
# no-mistakes pre-validation done: is the pipeline handoff and is not gated.
# Empty mode is treated as no-mistakes, the unregistered-project default.
fm_dod_should_gate_ship_done() {  # <kind> <mode> <line>
  local note
  [ "$1" = ship ] || return 1
  [ "$(status_line_verb "$3")" = "done" ] || return 1
  note=$(status_line_note "$3")
  case "$2" in
    direct-PR|local-only) return 0 ;;
    no-mistakes|'')
      fm_dod_note_reports_ci_ready "$note" || [ -n "$(fm_dod_pr_url_from_done_note "$note")" ] ;;
    *) return 1 ;;
  esac
}

# The PR/MR URL from a `done: PR <url>...` note, or empty.
fm_dod_pr_url_from_done_note() {  # <note>
  local note=$1 url
  case "$note" in
    PR\ https://*|PR\ http://*) ;;
    *) return 1 ;;
  esac
  url=${note#PR }
  url=${url%% *}
  printf '%s\n' "$url"
}

# The last recorded <key>= value in <meta>, or empty.
fm_dod_meta_value() {  # <meta> <key>
  grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2-
}

# 0 when the forge's head for a PR is the head the done names. In no-mistakes
# mode the pipeline pushes it, possibly with commits the worker clone never
# fetched. A direct-PR worker pushes from its own copy, so its named head stays
# that copy's HEAD and a later unpushed commit is refused.
fm_dod_forge_head_is_named_head() {  # <mode>
  case "$1" in
    no-mistakes|'') return 0 ;;
  esac
  return 1
}

fm_dod_recorded_pr_on_forge() {  # <state> <id> <meta> <mode> <url>
  local state=$1 id=$2 meta=$3 mode=$4 url=$5
  [ -n "$meta" ] && [ -f "$meta" ] || return 1
  [ "$(fm_dod_meta_value "$meta" pr)" = "$url" ] || return 1
  ( fm_pr_url_parse "$url" ) || return 1
  if fm_dod_forge_head_is_named_head "$mode" && [ -n "$(fm_dod_meta_value "$meta" pr_head)" ]; then
    return 0
  fi
  ( fm_pr_url_parse "$url" \
    && fm_pr_poll_merge_already_notified "$state" "$id" \
        "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER" )
}

fm_dod_nm_target_intact() {
  local wt=$1 out=$2 branch current
  if [[ "$out" != *[![:space:]]* ]]; then
    printf '%s\n' 'no-mistakes status unavailable; cannot verify the push target'
    return 1
  fi
  fm_nm_remote_rewritten "$out" || return 0
  branch=$(fm_nm_branch_sync_nested "$out" local branch)
  [ -n "$branch" ] || branch=$(fm_nm_strip_quotes "$(fm_nm_field "$out" branch)")
  if [ -n "$branch" ] && current=$(git -C "$wt" symbolic-ref --quiet --short HEAD 2>/dev/null) \
    && [ "$branch" != "$current" ]; then
    return 0
  fi
  printf '%s\n' "the push target was rewritten outside the no-mistakes run (next action recover_remote_rewritten), so the published work is not proven to be the validated result"
  return 1
}

fm_dod_nm_publication_status() {
  local wt=$1 out branch overview choice id status rc=0
  [ -d "$wt" ] || { printf '%s\n' 'named head cannot be verified: worktree missing'; return 1; }
  out=$(fm_nm_run_checked "$wt" 15 axi status) || rc=$?
  fm_nm_repo_uninitialized "$out" && return 0
  [ "$rc" = 0 ] || out=
  branch=$(git -C "$wt" symbolic-ref --quiet --short HEAD 2>/dev/null) || {
    printf '%s\n' 'worktree branch unavailable; cannot verify the push target'
    return 1
  }
  if ! overview=$(fm_nm_run_checked "$wt" 15 axi); then
    printf 'run inventory unavailable; cannot verify the push target for %s\n' "$branch"
    return 1
  fi
  choice=$(fm_nm_select_run "$branch" "$overview" "$wt" 15)
  case "$choice" in
    selected\|*)
      IFS='|' read -r _ id status _ <<< "$choice"
      if fm_nm_run_identity_matches "$out" "$id" "$branch"; then
        fm_dod_nm_target_intact "$wt" "$out" || return 1
      fi
      out=$(fm_nm_selected_run_detail "$wt" 15 "$branch" "$id" "$status") || { printf '%s\n' "$out"; return 1; } ;;
    unknown\|*)
      printf '%s\n' "${choice#*|}"
      return 1 ;;
    absent)
      if [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" branch)")" != "$branch" ]; then
        [ -z "$out" ] || fm_dod_nm_target_intact "$wt" "$out"
        return
      fi ;;
    unavailable)
      if ! fm_nm_has_run_status "$out" || [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" branch)")" != "$branch" ]; then
        printf 'run inventory unavailable; cannot verify the push target for %s\n' "$branch"
        return 1
      fi ;;
  esac
  fm_dod_nm_target_intact "$wt" "$out" || return 1
  printf '%s\n' "$out"
}

fm_dod_nm_custody_returned() {  # <worktree>
  local wt=$1 out outcome code pipeline_head head_tree pipeline_tree
  out=$(fm_dod_nm_publication_status "$wt") || { printf '%s\n' "$out"; return 1; }
  if ! fm_nm_has_run_status "$out"; then
    printf '%s\n' "the no-mistakes run for this copy could not be read, so its fixes cannot be proven recovered"
    return 1
  fi
  outcome=$(fm_nm_strip_quotes "$(fm_nm_field "$out" outcome)")
  case "$outcome" in
    passed|passed-with-skips|passed-with-override|checks-passed|handed-off) ;;
    *)
      printf '%s\n' "the no-mistakes run for this copy has outcome ${outcome:-(none)}, not a pass, so the published work is not validated"
      return 1 ;;
  esac
  code=$(fm_nm_branch_sync_nested "$out" next_action code)
  case "$code" in
    recover_custody|continue_active_run)
      printf '%s\n' "the no-mistakes run still holds this copy's branch (next action $code), so its fixes are not recovered into the published work"
      return 1 ;;
  esac
  pipeline_head=$(fm_nm_branch_sync_nested "$out" pipeline current_head)
  [ -n "$pipeline_head" ] || pipeline_head=$(fm_nm_strip_quotes "$(fm_nm_field "$out" head_sha)")
  head_tree=$(git -C "$wt" rev-parse --verify --quiet 'HEAD^{tree}' 2>/dev/null) || head_tree=
  pipeline_tree=
  if fm_pr_head_valid "$pipeline_head"; then
    pipeline_tree=$(git -C "$wt" rev-parse --verify --quiet "$pipeline_head^{tree}" 2>/dev/null) || pipeline_tree=
  fi
  if [ -z "$head_tree" ] || [ -z "$pipeline_tree" ] || [ "$head_tree" != "$pipeline_tree" ]; then
    printf '%s\n' "this copy's HEAD does not carry the no-mistakes run's result ${pipeline_head:-(unknown head)}, so the pipeline's fixes are not in the published work"
    return 1
  fi
  return 0
}

# 0 when <sha> is reachable from a ref that survives the disposable worktree:
# any remote-tracking ref, or - for local-only - heads in the project clone.
fm_dod_named_head_reachable_outside_worktree() {  # <worktree> <project> <mode> <sha>
  local wt=$1 project=$2 mode=$3 sha=$4
  fm_dod_ref_contains "$wt" refs/remotes "$sha" && return 0
  fm_dod_ref_contains "$project" refs/remotes "$sha" && return 0
  [ "$mode" = local-only ] && fm_dod_ref_contains "$project" refs/heads "$sha"
}

fm_dod_accept_ship_done() {  # <kind> <mode> <worktree> <project> <line> [<state> <id> <meta> [<forge-head> [<axi-status>]]]
  local kind=$1 mode=$2 wt=$3 project=$4 line=$5 state=${6:-} id=${7:-} meta=${8:-} url sha
  local forge_head=${9:-} out=${10:-}
  fm_dod_should_gate_ship_done "$kind" "$mode" "$line" || return 0
  if fm_dod_forge_head_is_named_head "$mode"; then
    if [ "$#" -lt 10 ]; then
      out=$(fm_dod_nm_publication_status "$wt") || { printf '%s\n' "$out"; return 1; }
    else
      fm_dod_nm_target_intact "$wt" "$out" || return 1
    fi
    if fm_pr_head_valid "$forge_head"; then return 0; fi
  fi
  if url=$(fm_dod_pr_url_from_done_note "$(status_line_note "$line")") \
    && fm_dod_recorded_pr_on_forge "$state" "$id" "$meta" "$mode" "$url"; then
    return 0
  fi
  if [ -z "$wt" ] || [ ! -d "$wt" ]; then
    printf '%s\n' "named head cannot be verified: worktree missing"
    return 1
  fi
  if ! git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%s\n' "named head cannot be verified: worktree is not a git copy"
    return 1
  fi
  sha=$(git -C "$wt" rev-parse --verify HEAD 2>/dev/null) || {
    printf '%s\n' "named head could not be resolved"
    return 1
  }
  if fm_dod_named_head_reachable_outside_worktree "$wt" "$project" "$mode" "$sha"; then
    return 0
  fi
  printf '%s\n' "named head $sha is unreachable outside the worker copy"
  return 1
}

fm_dod_accept_pr_head() {
  local state=$1 id=$2 meta=$3 kind=$4 wt=$5 url=$6 head=$7 mode project
  mode=$(fm_dod_meta_value "$meta" mode)
  project=$(fm_dod_meta_value "$meta" project)
  fm_dod_accept_ship_done "${kind:-ship}" "$mode" "$wt" "$project" "done: PR $url" "$state" "$id" "$meta" "$head"
}
