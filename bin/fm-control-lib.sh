#!/usr/bin/env bash
# fm-control-lib.sh - the ONE executable owner of firstmate's agent lifecycle
# CONTROL-PLANE mechanics.
#
# Data plane vs control plane (captain-approved root architecture, 2026-07-13).
# bin/fm-send.sh is the DATA plane: conversational text for the agent to read.
# Text is exactly wrong for a lifecycle command: a "/quit" sent as a message
# arrives as ordinary chat that the agent reasons ABOUT instead of executing.
# bin/fm-control.sh is the CONTROL plane: allowlisted lifecycle verbs addressed to an exact task id, with the per-harness mechanics owned
# here rather than improvised per harness in agent prose.
#
# This file owns three capability tables plus their pure artifact-path tables.
# It also owns the per-backend endpoint-absence proof and the stop receipt.
# Sourcing this file has no side effects:
#
#   1. Verb allowlist. There is no arbitrary-text and no generic raw-key entry
#      point on the control plane; a caller either names an allowlisted verb or
#      is refused.
#   2. Per-harness control mechanics: which key interrupts a running turn, how
#      many times it must be sent, whether the composer needs clearing after
#      that key, which adapter-owned cancellation acknowledgement is observable,
#      which command exits the agent, and which task kinds the adapter is
#      verified to run. These are the empirically verified facts previously
#      carried only in the harness-adapters skill's per-adapter tables; that
#      skill now points here so one executable owner holds them, and
#      bin/fm-send.sh's --key path reads the same table rather than a second
#      copy of it.
#   3. Per-backend capability: which named keys a runtime backend can deliver,
#      and whether the backend has a recovery-grade agent-state classifier
#      (bin/fm-backend.sh's fm_backend_agent_state) able to PROVE that an agent
#      stopped. A verb whose postcondition cannot be proven on the recorded
#      backend is refused rather than performed blind.
#
# `resume` is deliberately NOT a verb: it is not deterministic across the
# verified adapters (docs/agent-control.md owns the per-adapter resume facts).
# `relaunch` uses the brief on disk rather than a harness-private session as
# its durable instruction. The relaunch-time exception is
# fm_control_relaunch_resume_flag below: a reference the endpoint's runtime
# bound as its status authority is returned to a replacement with that adapter.

# The complete control-plane verb allowlist, one per line.
fm_control_verbs() {
  cat <<'EOF'
interrupt
exit
relaunch
EOF
}

fm_control_verb_allowed() {  # <verb>
  case "${1-}" in
    interrupt|exit|relaunch) return 0 ;;
  esac
  return 1
}

# The harnesses whose control mechanics are verified. Mirrors AGENTS.md
# section 4's verified-adapter list; an unverified adapter is refused rather
# than guessed at, exactly as a spawn on it would be.
fm_control_harnesses() {
  printf '%s\n' claude codex pi omp agy
}

fm_control_harness_supported() {  # <harness>
  local harness found=1
  while read -r harness; do
    [ "$harness" = "${1-}" ] && found=0
  done < <(fm_control_harnesses)
  return "$found"
}

# The verified adapter a RECORDED harness value belongs to. Every table below
# is keyed by the exact verified adapter name, but a task launched from a raw
# command records the command's basename instead (bin/fm-spawn.sh derives
# harness= that way), which is why the spawn adapters match `claude*` and
# `codex*`. This is the one place that prefix rule is stated. `pi` is exact
# because a `pi*` prefix would claim unrelated commands, `omp` is exact because
# an `omp*` prefix would claim unrelated commands, `agy` is exact for the same
# reason on an even shorter name, and an unrecognized value returns nonzero
# rather than being guessed into a family.
fm_control_harness_family() {  # <recorded-harness>
  case "${1-}" in
    pi) printf 'pi' ;;
    omp) printf 'omp' ;;
    agy) printf 'agy' ;;
    claude*) printf 'claude' ;;
    codex*) printf 'codex' ;;
    *) return 1 ;;
  esac
}

# Which task kinds an adapter is verified to run: every verified adapter runs
# ship and scout tasks, and no other kind. The control plane asks this BEFORE
# it stops anything, so an incompatible relaunch target is refused while the
# current agent is still running rather than after it has been stopped.
fm_control_harness_supports_kind() {  # <harness> <kind>
  local harness=${1-} kind=${2-}
  fm_control_harness_supported "$harness" || return 1
  case "$kind" in
    ship|scout) return 0 ;;
  esac
  return 1
}

# The key that cancels a running turn: a single Escape for every verified
# adapter. agy cancels on a single Escape, printing the Interrupted row with
# an idle composer and no repollution (verified live, agy 1.2.0 through
# Herdr). omp (Oh My Pi) shares Pi's single Escape, empty composer afterwards,
# and /quit exit (verified omp 18.1.2 in a PTY, re-verified 18.1.11 through
# Herdr).
fm_control_interrupt_key() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) printf 'Escape' ;;
    *) return 1 ;;
  esac
}

# How many times the interrupt key must be delivered: every verified adapter
# interrupts on a single press.
fm_control_interrupt_repeat() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) printf '1' ;;
    *) return 1 ;;
  esac
}

# The rendered proof, read from the visible viewport between presses, that the
# first interrupt press landed on a RUNNING turn; empty when the adapter sends
# its presses blind.
fm_control_interrupt_arm_signal() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) ;;
    *) return 1 ;;
  esac
}

# The minimum seconds between two presses of an armed interrupt.
fm_control_interrupt_press_gap() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) printf '0.2' ;;
    *) return 1 ;;
  esac
}

# A rendered surface that a mistimed interrupt press can open and that must be
# dismissed with one more interrupt key before anything else is typed; empty
# when the adapter has none.
fm_control_interrupt_hazard_signal() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) ;;
    *) return 1 ;;
  esac
}

# The key that must follow the interrupt key to leave the composer empty, or
# nothing when the adapter needs none. Prints the key or nothing; a harness
# with no verified mechanics returns nonzero, matching the tables above.
fm_control_interrupt_clear_key() {  # <harness>
  case "${1-}" in
    claude|codex|pi|omp|agy) ;;
    *) return 1 ;;
  esac
}

# The command that exits the agent from its own composer.
fm_control_exit_command() {  # <harness>
  case "${1-}" in
    claude) printf '/exit' ;;
    codex|pi|omp|agy) printf '/quit' ;;
    *) return 1 ;;
  esac
}

# The launch argument that makes a RELAUNCH of <harness> RESUME an exact agent
# session instead of starting a fresh one, printed only when <registered-agent>
# is the label that session reference belongs to; nothing otherwise.
#
# This exists for one runtime failure, not as a general resume feature. Herdr
# gives a pane one status authority, and for Pi with its installed integration
# that authority is the lifecycle hooks, which also suppress Herdr's screen
# detection for the pane. That registration outlives its agent process in the
# crew shape - a nested worktree shell under the pane's top shell - and Herdr
# then applies only reports carrying the session identity it bound. A
# replacement agent started fresh in that same pane reports a NEW session, so
# its state reports are ignored and the pane stays frozen at whatever the
# previous agent last reported: a working crewmate reads idle until its task
# ends (reproduced and fixed live 2026-09-21, herdr 0.9.1; the read that
# supplies the reference is
# bin/backends/herdr.sh's fm_backend_herdr_pane_agent_session_ref).
#
# So the reference is not chosen from what looks recent - it is the exact
# identity the endpoint's own runtime recorded, which is why a matched
# registered-agent label is required: resuming a reference reported by a
# DIFFERENT agent would inject another agent's conversation into this launch.
# `pi` is the label Pi reports.
# Every other harness returns nothing and keeps today's fresh-session
# relaunch, which is what the adapter tables above (and the absence of a
# verified resume form for those harnesses) require.
#
# Prints the flag name only; the caller quotes and appends the reference, since
# shell quoting belongs to the owner of the launch line (bin/fm-spawn.sh).
fm_control_relaunch_resume_flag() {  # <harness> <registered-agent>
  case "${1-}" in
    pi)
      [ "${2-}" = pi ] && printf -- '--session'
      ;;
  esac
  return 0
}

fm_control_relaunch_resume_binding() {  # <harness> <backend> <target>
  local harness=$1 backend=$2 target=$3 identity agent ref flag
  [ "$harness" = pi ] && [ "$backend" = herdr ] && [ -n "$target" ] || return 1
  fm_backend_source herdr && fm_backend_herdr_parse_target "$target" || return 1
  identity=$(fm_backend_herdr_pane_agent_session_ref "$FM_BACKEND_HERDR_SESSION" "$FM_BACKEND_HERDR_PANE") || return 1
  agent=${identity%%$'\t'*}
  ref=${identity#*$'\t'}
  flag=$(fm_control_relaunch_resume_flag "$harness" "$agent") || return 1
  [ -n "$flag" ] && [ -n "$ref" ] || return 1
  printf '%s\t%s' "$flag" "$ref"
}

fm_control_rotation_deferred() {  # <task> <status-file>
  local line state source
  line=$(status_current_line "$2" "$(_fm_status_kind "$2")")
  status_is_paused_or_captain_held "$line" && return 0
  status_is_terminal_verb "$line" && return 0
  line=$(FM_CREW_STATE_NO_FORGE=1 FM_CREW_STATE_NO_CONTEXT=1 "$FM_CREW_STATE_BIN" "$1" 2>/dev/null) || line=
  case "$line" in state:*) ;; *) return 1 ;; esac
  state=${line#state: }; state=${state%% *}
  source=${line#*source: }; source=${source%% *}
  case "$state" in
    parked|blocked|paused|failed|done) return 0 ;;
    working) [ "$source" = run-step ] && return 0 ;;
  esac
  return 1
}

# shellcheck disable=SC2034 # Shared by fm-control.sh and fm-context-rotate.sh after sourcing.
FM_CONTROL_ROTATION_DEFERRED_EXIT=75

# Relaunch notes and historical rotation markers.
FM_CONTROL_RELAUNCH_NOTES_BASENAME=relaunch-notes.md
FM_CONTROL_RELAUNCH_RECORD_PREFIX='<!-- firstmate:relaunch-record:'
FM_CONTROL_PROMOTION_NOTES_PREFIX='<!-- firstmate:notes-before-promotion:'
FM_CONTROL_ROTATION_POINTER_START='<!-- firstmate:rotation-pointer:start -->'
FM_CONTROL_ROTATION_POINTER_END='<!-- firstmate:rotation-pointer:end -->'

fm_control_render_brief() (  # <brief> <task-id> <pipeline:0|1>
  set -o pipefail
  local brief=$1 notes="${1%/*}/$FM_CONTROL_RELAUNCH_NOTES_BASENAME"
  {
    fm_brief_heading_parse "$brief" "" tagged &&
      if [ -f "$notes" ]; then
        printf '!\n' && fm_brief_heading_parse "$notes" "" tagged
      fi
  } |
    LC_ALL=C FM_REPLAY_DRIVE_RECOVERY="$(fm_nm_recovery_pointer "${brief%/*}")" awk -v task="$2" -v pipeline="$3" \
      -v start="$FM_CONTROL_ROTATION_POINTER_START" -v end="$FM_CONTROL_ROTATION_POINTER_END" \
      -v record_prefix="$FM_CONTROL_RELAUNCH_RECORD_PREFIX" -v promotion_prefix="$FM_CONTROL_PROMOTION_NOTES_PREFIX" "$FM_BRIEF_FENCE_AWK"'
    function line(i, expected) {
      return plain[i] && text[i] == expected
    }
    function block(i, expected,    first_end, parts, n, j) {
      first_end = index(expected, "\n")
      if (!line(i, substr(expected, 1, first_end - 1))) return 0
      n = split(expected, parts, "\n")
      for (j = 2; j <= n; j++) if (!line(i + j - 1, parts[j])) return 0
      return n
    }
    function remove(from, to,    i) {
      for (i = from; i <= to; i++) drop[i] = 1
    }
    function select_rotation(from, to) {
      if (last_from) remove(last_from, last_to)
      last_from = from
      last_to = to
    }
    function emit(from, to,    i) {
      for (i = from; i <= to && i <= NR; i++) {
        if (!(i in drop)) print text[i]
        if (i in close_after) print close_after[i]
      }
    }
    function ends_with(value, suffix) {
      return length(value) >= length(suffix) && substr(value, length(value) - length(suffix) + 1) == suffix
    }
    function legacy_pointer(note, action,    seq, path) {
      if (!match(note, /^Context rotation [0-9]+: read /)) return 0
      seq = substr(note, 18, RLENGTH - 24)
      path = substr(note, RLENGTH + 1)
      return ends_with(path, "/" task "/rotation-notes-" seq ".md first and continue from its " action)
    }
    function older_pause(i,    pause_clause) {
      if (!match(text[i + 1], /append the `[^`]+` line once/)) return 0
      pause_clause = substr(text[i + 1], RSTART, RLENGTH)
      return block(i, "   Wait on a long-running command, validation run, or queued resource lock with one blocking tool call at the longest timeout your shell tool allows (unless this brief says to background that job); make any paused declaration once before the first blocking wait; if that call times out, your very next tool call must be the identical wait (same command and arguments), with no text, status append, or other check in between, even if you forgot the initial paused declaration - never catch up on pause bookkeeping after a timeout; post no progress or \"still waiting\" text between waits; report once when the result arrives." \
        "\n   In Claude Code, this brief says to background such a job: start any command expected to outlast one tool call - a resource-locked run, a validation or test suite, a GPU or other lock wait, including no-mistakes pipeline waits - with the Bash tool\047s `run_in_background`, " pause_clause ", and end your turn; Claude Code wakes you when the command exits, so then read its output and continue, and never poll it or re-issue a blocking wait meanwhile." \
        "\n   That exit wake fits only a job that finishes on its own (a suite, a build, a pipeline drive call); for a long-lived service you must use (a server, runtime, emulator, or anything else that keeps running until stopped), background its launcher, background-wait only until the service is ready (a readiness check such as its port answering), then use it, stop it, and verify its resources are released - never wait for such a service to exit.")
    }
    function older_wait(i) {
      return block(i, "# Waiting" \
        "\nEvery turn you take resends your whole context, so a wait must cost no turns." \
        "\nAfter you append `needs-decision:` or `blocked:`, end your turn at once: do not check the inbox, the status file, or anything else, because the answer arrives as a terminal message that starts your next turn." \
        "\nThe Definition of done owns the CI-only handoff below; once confirmed, end the turn instead of reissuing a wait." \
        "\nIn harnesses other than Claude Code, wait on other external work - a pipeline gate, PR checks before handoff, a heavy-test slot - with ONE blocking shell command that returns when the state changes: `no-mistakes axi run` or `respond` with `--wait`, `gh pr checks <pr> --watch`, or `until <condition>; do sleep 30; done` for anything else." \
        "\nNever spend turns on `sleep` followed by a status check, and never background a command in order to poll it." \
        "\nIn Claude Code, run any such command expected to outlast one tool call - the `until` loop included - with `run_in_background` and end your turn, as the status-reporting rule says, because Claude Code wakes you when it exits; never chain `sleep` ahead of a check to stay in the foreground." \
        "\nBound that command by what your harness lets one command run: in Pi pass the bash tool a `timeout` of at most 2700 seconds, because Pi sets none by default; in Claude Code pass the Bash tool its maximum `timeout` of 600000 ms, because its default is 2 minutes; in Codex keep waiting on a still-running command with empty `write_stdin` polls of up to 300000 ms; elsewhere pass your shell tool its largest timeout and assume at most 10 minutes." \
        "\nGive any `--wait` a duration a little under that bound." \
        "\nIn harnesses other than Claude Code, when the bound passes with nothing changed, run the same blocking command again, with no status check in between other than the one that decides the CI-only handoff." \
        "\nThe one exception is `respond`: it sent its answer before it began waiting, so reattach with `no-mistakes axi run --wait` instead, and never send the same `respond` again, because it would answer whichever gate parks next without you reading it." \
        "\nFor foreground waits, a wait your shell can watch this way needs no `paused:` line, except your own pipeline run, a long foreground command, or your own validation round, which you declare once just before its blocking hold: append `paused:` once just before its first blocking command, then stay in the command, and never append it again as you reissue that command.")
    }
    function older_daemon(i) {
      return block(i, "   - The `no-mistakes` daemon - one instance serving every lane/home, so stopping, restarting, or" \
        "\n     updating it kills other lanes\047 in-flight pipeline runs; only firstmate manages the daemon." \
        "\n     Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and" \
        "\n     `no-mistakes axi status`. If the daemon socket refuses connections or is missing, append" \
        "\n     `blocked [at=<epoch>]: {the daemon error}` and stop even when the local run record still says running or" \
        "\n     fixing, because that record can be stale after the daemon exits. A run record failed with a" \
        "\n     daemon error is also a real block." \
        "\n     Only after ruling out socket refusal, if the run is still running or fixing, reattach and keep" \
        "\n     going. A drive-call error, timeout, slow read, or generic unreachability is NOT a daemon error:" \
        "\n     the daemon accepts `respond` immediately and runs the round in the background, so a killed or" \
        "\n     timed-out call was only waiting for a read while the run kept working.")
    }
    function older_drive(i,    n, m) {
      n = block(i, "In Claude Code, start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool\047s `run_in_background`, including reattachment calls." \
        "\nDeclare that wait using the brief\047s status-reporting rule once, then end your turn; Claude Code wakes you when the command exits." \
        "\nDo not poll the background task or re-issue a blocking wait while it runs." \
        "\nOn wake, read the returned output and handle its gate or outcome using the rules below." \
        "\nOnly a drive call\047s return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome." \
        "\nIf the call returned without a gate or outcome because its wait elapsed, or it was killed or timed out, run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach with `no-mistakes axi run` without flags using `run_in_background` again, never resend the same `respond`, and end your turn until its exit wake; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`." \
        "\n" \
        "\nFor harnesses other than Claude Code:")
      if (!n) return 0
      m = block(i + n, "Drive the run with ONE foreground `no-mistakes axi run` and let it block." \
        "\nIt bounds its own hold for you: `--wait` (default 8m) exists precisely so a harness with a ten-minute command cap gets a structured return instead of being killed mid-hold." \
        "\nDeclare that wait using the brief\047s status-reporting rule before the foreground drive call." \
        "\nNever background a wait, and never arm a timer to stand in for one: a backgrounded call returns in milliseconds, so it does not wait at all, and every timer left behind fires later as a paid wake for nothing." \
        "\nOnly a drive call\047s return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome." \
        "\nWhenever a drive call returns without a gate or an outcome - its own wait elapsed, or it was killed or timed out - that is not a failure: run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach at once by re-running `no-mistakes axi run` without flags, and issue the same foreground call again, one at a time, until a gate or outcome comes back; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.")
      if (!m) m = block(i + n, "One drive call blocks until the next gate or outcome, which routinely outlives what your harness lets a single command run: Claude Code kills a command at ten minutes maximum, while one fix round is capped around thirty minutes and up to three rounds chain." \
        "\nSo background the drive call instead of sitting in one blocking hold your harness will kill, and read its return when it finishes." \
        "\nDeclare that wait using the brief\047s status-reporting rule before waiting on the backgrounded drive call." \
        "\nWhere a harness\047s own command limit is not established, assume it bounds commands and use that same backgrounded shape." \
        "\nOnly a drive call\047s return reports the green PR: `no-mistakes axi status` shows progress but never reports `checks-passed` while the ci step is still monitoring the PR for merge, so never wait on a status poll for the next gate or outcome." \
        "\nWhenever a drive call returns without a gate or an outcome - its own wait elapsed, or it was killed or timed out - run `no-mistakes axi status` once and apply the CI-only handoff below when it qualifies; otherwise reattach at once by re-running `no-mistakes axi run` without flags, backgrounded the same way; once checks are green it returns `checks-passed` immediately, and if it refuses because no run is active, read the finished outcome from `no-mistakes axi status`.")
      return m ? n + m : 0
    }
    $0 == "!" { history_at = NR; next }
    {
      text[NR] = substr($0, 2)
      if (NR <= record_end) {
        if (manual) {
          scan_fence(text[NR])
          if (NR == record_end && fenced && fence_closer != "") close_after[NR] = fence_closer
        }
        next
      }
      if (history_at && index(text[NR], record_prefix) == 1 &&
                 substr(text[NR], length(record_prefix) + 1) ~ /^(manual|rotation):[1-9][0-9]* -->$/) {
        split(substr(text[NR], length(record_prefix) + 1), record, ":")
        record_end = NR + (record[2] + 0)
        manual = record[1] == "manual"
        fenced = 0
        if (!manual) rotation_from[record_end] = NR + 1
        drop[NR] = 1
      } else {
        plain[NR] = substr($0, 1, 1) == "+"
      }
    }
    END {
      for (i = 1; i <= NR; i++) {
        if (i in rotation_from) select_rotation(rotation_from[i], i)
        if (!plain[i]) continue
        if (text[i] ~ /^# /) {
          previous_section = section
          section = text[i]
        }
        if (text[i] ~ /^## Progress note \([0-9]+-[0-9]+-[0-9]+T[0-9]+:[0-9]+:[0-9]+Z\)$/ &&
            line(i - 1, "") && block(i + 1, "\nThis task was relaunched. Continue from here; the local copy and every" \
              "\nuncommitted change are exactly as the previous worker left them.\n") &&
            plain[i + 5] && index(text[i + 5], "First, check your instruction inbox: list ") == 1 &&
            block(i + 6, "Follow the receipt and completion instructions in the Current worker role contract" \
              "\nfor each message in numeric order. A steer sent before the relaunch survives there.\n") &&
            plain[i + 9] && text[i + 9] != "") {
          marked = line(i - 2, start)
          closed = line(i + 10, end)
          legacy_inbox = (!history_at || i < history_at) && ends_with(text[i + 5], "/" task ".inbox/*.msg.")
          if (marked && !closed && legacy_inbox && (legacy_pointer(text[i + 9], "next step.") ||
              legacy_pointer(text[i + 9], "next action. Open earlier rotation notes only for a detail it points to."))) {
            remove(i - 2, i + 9)
          } else if ((marked && closed) ||
                     (!marked && legacy_inbox && legacy_pointer(text[i + 9], "next step.") &&
                      (i + 9 == NR || i + 10 == history_at || line(i + 10, "") || line(i + 10, start)))) {
            select_rotation(marked ? i - 2 : i - 1, marked ? i + 10 : i + 9)
            if (marked) drop[last_from] = drop[last_to] = 1
          }
        }
        if (history_at && i > history_at) continue
        if (index(text[i], promotion_prefix) == 1 && line(i + 1, "# Current ship Firstmate spec") &&
            substr(text[i], length(promotion_prefix) + 1) ~ /^(0|[1-9][0-9]*) -->$/) {
          promotion_at = i
          notes_before = substr(text[i], length(promotion_prefix) + 1) + 0
        }
        if (section == "# Rules") {
          n = block(i, "   Follow the Definition of done for no-mistakes drive calls and their recovery." \
            "\n   For other jobs that finish on their own and may outlast one tool call:" \
            "\n   - In Claude Code, use the Bash tool\047s `run_in_background`, declare the wait, and end your turn for the exit wake. While it runs, never poll or re-issue the wait." \
            "\n   - In other harnesses, wait with one blocking tool call at the longest timeout your shell tool allows unless told to background it. If the wait times out, repeat the identical wait at once, with no intervening text, status append, or check." \
            "\n   For a long-lived service, background its launcher and wait only for readiness. In Claude Code, background a separate readiness check and end your turn for the check\047s exit wake. After use, stop the service and verify its resources are released.")
          if (!n) n = older_pause(i)
          if (n) {
            text[i] = "   For non-pipeline waits, follow `# Waiting`."
            remove(i + 1, i + n - 1)
          }
          n = block(i, "   - The `no-mistakes` daemon: stopping, restarting, or updating it kills other lanes\047 runs, so only firstmate manages it." \
              "\n     Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status`." \
              "\n     If the daemon socket refuses connections or is missing, or the run failed with a daemon error, append `blocked [at=<epoch>]: {the daemon error}` and stop, even when the run record still says running or fixing." \
              "\n     Otherwise, if the run is still running or fixing, reattach and keep going as directed by the Definition of done. A drive-call error, timeout, slow read, or generic unreachability alone does not establish a daemon failure.")
          if (n) { legacy_daemon_from = i + 1; legacy_daemon_to = i + n - 1 }
          n = older_daemon(i)
          if (n) { older_daemon_from = i; older_daemon_to = i + n - 1 }
        }
        n = block(i, "# Waiting\nEvery turn you take resends your whole context, so a wait must cost no turns." \
          "\nAfter you append `needs-decision:` or `blocked:`, end your turn at once and check nothing: the answer arrives as a terminal message that starts your next turn." \
          "\nFor external conditions, use rule 4 to run a command that returns when the state changes, such as `gh pr checks <pr> --watch` or `until <condition>; do sleep 30; done`." \
          "\nNever spend turns on `sleep` followed by a status check, and never background a command in order to poll it." \
          "\nFor foreground waits, Pi needs a `timeout` of at most 2700 seconds and Claude Code allows a `timeout` of up to 600000 ms. If Codex yields a session, block on empty `write_stdin` polls of up to 300000 ms. Elsewhere assume at most 10 minutes.")
        if (line(i, "# Waiting") && previous_section == "# Rules") {
          if (!n) n = older_wait(i)
          if (n) remove(i, i + n - 1)
        }
        if (line(i, "# Firstmate instruction inbox") &&
            (previous_section == "# Rules" || previous_section == "# Waiting") &&
            plain[i + 1] && index(text[i + 1], "Firstmate steers you through durable message files in ") == 1) {
          n = line(i + 2, "When a terminal message says one is waiting, or at a natural checkpoint when you are unsure, handle its `*.msg` files in numeric order by the receipt steps in the Current worker role contract; an empty or absent inbox needs no action.")
          if (!n) {
            inbox_path = substr(text[i + 1], length("Firstmate steers you through durable message files in ") + 1)
            sub(/\.$/, "", inbox_path)
            n = block(i + 2, "When a terminal message says an instruction is waiting there - and at any natural checkpoint when you are unsure - list " inbox_path "/*.msg and follow the receipt and completion instructions in the Current worker role contract for each message in numeric order." \
              "\nAn empty or absent inbox needs no action.")
          }
          if (n) {
            remove(i, i + n + 1)
            if (line(i + n + 2, "Do not poll or list the inbox while waiting; a waiting instruction rings.")) drop[i + n + 2] = 1
          }
        }
        if (section == "# Definition of done") {
          n = older_drive(i)
          if (n && pipeline) {
            text[i] = "Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry.\n" ENVIRON["FM_REPLAY_DRIVE_RECOVERY"]
            remove(i + 1, i + n - 1)
            drive_recovery_moved = 1
          }
          if (line(i, "When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - and before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and `no-mistakes axi status` once each.") ||
              index(text[i], "Before your first drive call in each session, read ") == 1)
            drive_recovery_moved = 1
          n = block(i, "A killed or timed-out call is never evidence the daemon died: the daemon accepts your response immediately and runs the round in the background, so the call was only ever waiting for a read while the run kept working." \
            "\nReattach and keep going rather than reporting the pipeline blocked; rule 7 owns the checks that decide when a pipeline block is real.")
          if (n && pipeline) remove(i, i + n - 1)
          n = block(i, "Declare pipeline pauses by rule 4. Reattaching to the same hold is a retry." \
            "\nIn Claude Code, start every drive/wait call (`no-mistakes axi run` or `no-mistakes axi respond`) with the Bash tool\047s `run_in_background`, including reattachment calls. End your turn and read its return on the exit wake." \
            "\nDo not poll the background task, re-issue a blocking wait, or start another drive while it runs." \
            "\nFor harnesses other than Claude Code:")
          if (n) {
            m = block(i + n, "Use one foreground drive call at a time. When starting `no-mistakes axi run`, set `--wait` (default 8m) below your command limit." \
              "\nDo not substitute a timer for the drive.")
            if (!m) m = line(i + n, "Always background the drive call, including reattachments, and read its return when it finishes.")
            if (m) {
              text[i + 1] = "Make every drive call as your `# Pipeline drive calls` instructions say."
              remove(i + 2, i + n + m - 1)
            }
          }
          if (index(text[i], "When a drive call returns without a gate or outcome - its wait elapsed, or it was killed or timed out - run `no-mistakes daemon status` and `no-mistakes axi status` once each. If rule 7 confirms daemon failure, report it and stop.") == 1)
            legacy_drive_recovery = 1
        }
      }
      if (older_daemon_from && (!pipeline || drive_recovery_moved)) {
        text[older_daemon_from] = "   - Never stop, restart, or update the `no-mistakes` daemon: that kills other lanes\047 runs, so only firstmate manages it."
        remove(older_daemon_from + 1, older_daemon_to)
      }
      if (legacy_daemon_from && !(pipeline && legacy_drive_recovery)) remove(legacy_daemon_from, legacy_daemon_to)
      brief_end = history_at ? history_at - 1 : NR
      if (promotion_at) {
        emit(1, promotion_at - 1)
        if (history_at) emit(history_at + 1, history_at + notes_before)
        emit(promotion_at + 1, brief_end)
      } else {
        emit(1, brief_end)
      }
      if (history_at) emit(history_at + notes_before + 1, NR)
    }
  '
)

fm_control_rotation_terminal() {  # <status-file>
  case "$(status_line_verb "$(last_status_line "$1")")" in
    done|failed) return 0 ;;
    *) return 1 ;;
  esac
}

fm_control_rotation_span_allowed() {  # <status-file> <classified-offset>
  local rc=0 needs_decision=0 _rotation_status_record='' lifecycle_events line
  status_span_first_actionable_record "$1" "$2" \
    _rotation_status_record needs_decision lifecycle_events || rc=$?
  while IFS= read -r line; do
    case "$(status_line_verb "$line")" in done|failed) return 2 ;; esac
  done <<< "$lifecycle_events"
  [ "$rc" -eq 1 ] && [ "$needs_decision" -eq 0 ] && [ -n "$_rotation_status_record" ]
}

fm_control_rotation_relaunch_allowed() {  # <state> <task> <generation>
  local dir=$1 task=$2 expected=$3 meta="$1/$2.meta" statusf="$1/$2.status" gen
  _fm_wake_require_classify || return 1
  [ -f "$meta" ] && fm_meta_is_worker "$meta" || return 2
  gen=$(fm_meta_get "$meta" spawn_gen)
  [ "${gen:-legacy}" = "$expected" ] || return 2
  fm_control_rotation_terminal "$statusf" && return 2
  fm_control_rotation_span_allowed "$statusf" "$(fm_wake_signal_seen_size "$dir" "$statusf")" || return $?
  ! fm_control_rotation_deferred "$task" "$statusf"
}

# Which named keys a backend adapter can deliver.
fm_control_backend_supports_key() {  # <backend> <key>
  local backend=${1-} key=${2-}
  case "$backend" in
    herdr|herdr-core)
      case "$key" in
        Escape|Enter|C-c) return 0 ;;
        C-u) [ "$backend" = herdr ] && return 0 ;;
      esac
      ;;
  esac
  return 1
}

# Whether <backend> has a recovery-grade agent-state classifier. herdr
# implements fm_backend_agent_state; any other backend reports
# `unverified`, so no reading of its can prove an agent stopped. The control
# plane refuses a stop-proving verb there instead of reporting an unprovable
# transition as success.
fm_control_backend_state_verified() {  # <backend>
  case "${1-}" in
    herdr|herdr-core) return 0 ;;
  esac
  return 1
}

# fm_control_endpoint_absence_verdict: the ONE owner of the per-backend proof
# that an endpoint reading `missing` is actually GONE rather than merely
# unreachable from this seat. Call it only for a `missing` raw state.
#
# Prints "<verdict>\t<reason>" - always exactly one TAB, so a caller splits
# unambiguously with ${raw%%$'\t'*} and ${raw#*$'\t'}. The reason is empty
# except on `unproven`, where it is the concrete sentence the caller's refusal
# message embeds. It is returned on stdout rather than set in a variable
# because every caller reads this through a command substitution, where an
# assignment made here could never reach them.
#
# The verdicts:
#   gone     - absence is PROVEN. There is no endpoint and therefore no agent.
#   dead     - the endpoint is there after all and holds no agent.
#   alive    - the endpoint is there and an agent is running in it.
#   unproven - neither could be established; the caller must refuse.
#
# Legacy Herdr's `missing` conflates "the endpoint was DESTROYED"
# with "the endpoint is UNREACHABLE from here right now". An unreachable
# endpoint can still hold a live agent on the task's worktree, so every caller
# that would act on absence - `exit` claiming the agent stopped, `relaunch`
# re-creating the endpoint - must come through here rather than trusting the
# raw verdict.
#
# Whether absence is provable AT ALL is a property of the backend, not of the
# reading:
#   herdr CAN prove it. Every read goes through fm_backend_herdr_cli, which
#     passes `--session <session>`, so the recheck starts and reads the session
#     the RECORD names, through that session's own socket. The answer is about
#     the task's endpoint and nothing else.
#   herdr-core requires a second missing verdict from the same live Core
#     and absence of the recorded launcher PID. A changed answer refuses.
#   Any other backend returns `unproven`, and both verbs refuse.
#
# Both control-plane callers share this one implementation so the proof cannot
# drift into two answers for the same endpoint.
fm_control_endpoint_absence_verdict() {  # <backend> <target>
  local backend=${1-} target=${2-}
  fm_backend_source "$backend" \
    || { printf 'unproven\tbackend %s could not be loaded to prove anything about that endpoint' "'$backend'"; return 0; }
  case "$backend" in
    herdr-core)
      case "$(fm_backend_agent_state "$backend" "$target")" in
        missing) printf 'gone\t' ;;
        alive|dead) printf 'unproven\tCore terminal changed during recheck' ;;
        *) printf 'unproven\tCore is unreachable or its identity changed' ;;
      esac ;;
    herdr)
      # Start the RECORDED session's server (only the server - nothing is
      # created) and re-read the recorded pane. A pane that comes back with the
      # server was never destroyed.
      case "$(fm_backend_herdr_endpoint_absence_recheck "$target")" in
        dead) printf 'dead\t' ;;
        alive) printf 'alive\t' ;;
        missing) printf 'gone\t' ;;
        *) printf 'unproven\tthe recorded herdr session'"'"'s server could not be started, or its pane could not be classified once it was running' ;;
      esac
      ;;
    *)
      printf 'unproven\tbackend %s has no recovery-grade classifier, so absence cannot be proven on it at all' "'$backend'"
      ;;
  esac
}

# The per-task wiring artifacts a harness leaves behind, so a relaunch that
# changes harness (or re-arms the same one with a fresh busy generation) can
# clear the previous incarnation's wiring instead of leaving a stale hook
# pointing at a retired generation. Prints zero or more absolute paths, one per
# line: worktree-resident hook files and firstmate-owned state tokens only,
# never a harness's own managed config.
fm_control_harness_wiring_paths() {  # <harness> <worktree> <state-dir> <id> [kind]
  local harness=${1-} wt=${2-} state=${3-} id=${4-} tracked
  [ -n "$wt" ] && [ -n "$state" ] && [ -n "$id" ] || return 1
  case "$harness" in
    claude)
      # A raw launch may own an excluded project copy, identified by the
      # byte-identical private artifact. Retire that copy before its owner.
      tracked=$(git -C "$wt" ls-files -- .claude/settings.local.json 2>/dev/null) || return 1
      if [ -z "$tracked" ] && [ -f "$state/$id.claude-settings.json" ] \
        && cmp -s "$state/$id.claude-settings.json" "$wt/.claude/settings.local.json"; then
        printf '%s\n' "$wt/.claude/settings.local.json"
      fi
      printf '%s\n' "$state/$id.claude-settings.json"
      ;;
    pi) printf '%s\n' "$state/$id.pi-ext.ts" ;;
    omp) printf '%s\n' "$state/$id.omp-ext.ts" ;;
  esac
}

fm_control_record_worker_stop_locked() {  # <meta-file>
  local meta=$1 tmp generation
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 1
  generation=$(fm_meta_get "$meta" spawn_gen)
  generation=${generation:-legacy}
  [ "$(fm_meta_get "$meta" worker_stopped)" != "$generation" ] || return 0
  tmp=$(mktemp "$meta.stopped.XXXXXX") || return 1
  if ! awk '!/^worker_stopped=/' "$meta" > "$tmp" \
    || ! printf 'worker_stopped=%s\n' "$generation" >> "$tmp" \
    || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$meta"; then
    rm -f "$tmp"
    return 1
  fi
}
