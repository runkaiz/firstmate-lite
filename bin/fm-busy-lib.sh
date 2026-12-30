#!/usr/bin/env bash
# fm-busy-lib.sh - the ONE owner of firstmate's semantic busy-state contract.
#
# Design source: the captain-approved semantic busy-state redesign
# (2026-07-28): each harness adapter reports turn lifecycle through a
# machine-readable semantic source it owns, classification always exposes
# which source produced it, and missing, malformed, stale, unsupported, or
# unverified semantic data is UNKNOWN - never idle. Endpoint death is the only
# process-level override and yields dead, never busy. Child processes, CPU,
# process sleep state, marker mtimes, and the old global UI-regex OR are not
# state signals here; state/<id>.turn-ended files remain wake NOTIFICATIONS
# owned by the watcher, not current-state truth.
#
# Record file: state/<id>.busy-state - exactly one line, atomically replaced
# by bin/fm-busy-event.sh (the only writer):
#
#   v1 gen=<token> seq=<uint> state=<busy|idle|unknown> source=<token> event=<token> ts=<epoch> [started=<epoch>] [jobs=<count|-1>]
#
# Gen sidecar: state/<id>.busy-gen - one token minted when the task's busy
# wiring is armed (fm-spawn, or a documented recovery re-arm). Every event
# must present the current gen; an event or record carrying any other gen is
# a stale incarnation and is rejected (written events) or classified unknown
# (read records). seq is a strictly increasing integer per gen, advanced
# under the writer's lock, so an out-of-order apply can never regress a
# newer record.
#
# Semantic sources written by adapters (fm_busy_sources_for_harness owns the
# per-harness trust table; a record whose source is not trusted for the
# task's recorded harness classifies unknown, so one adapter's writer can
# never classify another adapter):
#   pi-ext           Pi per-task extension (agent_start/agent_settled)
#   omp-ext          omp (Oh My Pi) per-task extension (agent_start/agent_end without willContinue)
#   claude-hook      Claude lifecycle hooks (UserPromptSubmit/Stop/StopFailure/SessionEnd)
#   codex-hook, codex-appserver  reserved: Codex, gated by
#                    fm_busy_codex_semantic_source
# Firstmate-owned sources accepted for every converted adapter:
#   fm-spawn         the launch-brief turn seeded at spawn
#   fm-interrupt     the legacy Claude fm-send --key Escape idle event
#   fm-recovery      a documented recovery reset after relaunch
# Classifier-only sources (never written into a record):
#   endpoint-gone, herdr-native, agy-regex, missing, malformed, gen-mismatch,
#   source-mismatch, codex-unverified, capture-failed, no-target, launch-prompt
#
# Classification (fm_busy_classify): busy | idle | unknown | dead, always
# with the producing source as the second token. Precedence:
#   1. dead endpoint (fm_busy_classify_live only) -> dead endpoint-gone
#   2. a valid, gen-matching, source-trusted record -> its state and source,
#      UNLESS the record is still the untouched seed fm-spawn wrote at arm
#      time (state=busy source=fm-spawn - no adapter hook has posted since
#      launch) AND the caller supplied a captured tail that matches that
#      harness's own recognized interactive-prompt signature (a trust
#      dialog, sign-in screen, or first-run menu - fm_busy_launch_prompt_parked
#      owns the per-harness table). That combination classifies unknown
#      launch-prompt instead: the launch never actually started the brief, so
#      it must not read as proof of an active turn. A record that has
#      advanced past fm-spawn (any real hook event) is NEVER reclassified
#      this way, however its rendered tail looks, so a genuinely working turn
#      keeps its ordinary busy verdict and the general BUSY_TURN_MAX_SECS
#      bound is unchanged.
#   3. no record at all: herdr's native busy verdict is trusted as busy
#      (generation state is sufficient for busy, not for idle), then the
#      AGY temporary regex fallback classifies an agy task from its rendered
#      tail, then unknown missing
#   4. malformed, stale, or untrusted records -> unknown, never a fallback
#
# fm_busy_launch_prompt_parked (the launch-prompt classifier-only source): a
# launch whose busy record never advanced past the fm-spawn seed is
# indistinguishable, from the record alone, between "still reading its
# brief" and "parked on an interactive prompt the harness never gets past
# without a human" - a Claude or Pi workspace-trust dialog, a sign-in or
# auth-method picker, or a first-run setup menu. Left alone this reads as
# ordinary busy for the full BUSY_TURN_MAX_SECS (one hour) before the
# separate wedge-suspect bound even looks at it. The signature table matches
# each harness's own verified rendered dialog text (see
# .agents/skills/harness-adapters/references/harness/*.md and
# docs/verification/*.md for the evidence), scoped to the exact harness that
# renders it so one adapter's ordinary output can never match another's
# dialog. This is a best-effort backstop, not prevention: it never suppresses
# a real busy verdict once any hook has posted, and it defers to whatever
# harness-specific trust pre-registration already exists (fm-claude-trust.sh)
# to stop the dialog from appearing at all.
# Apart from the launch-prompt backstop above, AGY is the ONLY rendered-text
# busy fallback that survives the redesign, because agy has no Firstmate worker
# busy hook (see references/harness/agy.md); it is scoped to harness=agy and
# can never classify another adapter. The delivery guards in
# bin/fm-composer-lib.sh match rendered footers for submit acknowledgement;
# they are not a recorded worker state source.
#
# Codex negotiation (fm_busy_codex_appserver_observable,
# fm_busy_codex_hooks_verified): the approved contract prefers Codex's
# app-server turn lifecycle with capability negotiation, and sanctions its
# stable lifecycle hooks as the intermediate. Neither is usable on the
# installed binary, so Codex classifies unknown codex-unverified rather than
# falling back to idle, and fm-spawn installs no Codex busy wiring.
# docs/verification/supervision.md owns the evidence for both probes.
#
# Sourcing: set -u and set -e safe; no subshell-unfriendly globals.

FM_BUSY_LIB_VERSION=v1

# fm_busy_codex_appserver_observable: capability/version negotiation for the
# Codex app-server turn lifecycle. Returns 0 only when a pane worker's turns
# are observable through the app-server protocol on the installed binary.
# codex-cli 0.145.0 verdict (live, 2026-07-28): NOT observable. The v2
# protocol does define the needed turn lifecycle (turn/started plus a
# turn/completed status of completed, interrupted, failed, or inProgress),
# but an interactive TUI worker neither starts nor attaches to the
# app-server daemon, and `codex app-server daemon start` refuses outside the
# managed standalone install, so no client can observe a pane worker's turns.
fm_busy_codex_appserver_observable() {
  return 1
}

# fm_busy_codex_hooks_verified: the sanctioned intermediate - Codex's stable
# hooks engine (UserPromptSubmit to open a turn, Stop and SessionEnd to close
# it). Returns 0 only once those hooks are live-verified to fire for a
# firstmate-launched worker. codex-cli 0.145.0 verdict (live, 2026-07-28):
# NOT verified. Firstmate-written project hooks under <worktree>/.codex/
# never fired in an interactive pane whose directory trust was granted, nor
# under `codex exec`, in either case with --dangerously-bypass-hook-trust,
# while global hooks fired in the same runs. Codex additionally exposes no
# StopFailure hook, so an API-error turn end would need separate coverage
# even after the discovery problem is solved.
fm_busy_codex_hooks_verified() {
  return 1
}

# fm_busy_codex_semantic_source: 0 when ANY verified Codex semantic source
# exists. fm-spawn arms and wires Codex only behind this gate, and the
# classifier reports unknown codex-unverified until it opens.
fm_busy_codex_semantic_source() {
  fm_busy_codex_appserver_observable || fm_busy_codex_hooks_verified
}

fm_busy_record_path() {  # <state-dir> <id>
  printf '%s/%s.busy-state' "$1" "$2"
}

fm_busy_gen_path() {  # <state-dir> <id>
  printf '%s/%s.busy-gen' "$1" "$2"
}

# fm_busy_token_valid: conservative token charset shared by gen, source, and
# event fields. Anything else is malformed.
fm_busy_token_valid() {  # <value>
  case "${1:-}" in
    ''|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# fm_busy_current_gen: the task's armed gen token, or failure when the busy
# contract has never been armed for this task.
fm_busy_current_gen() {  # <state-dir> <id>
  local gen_file gen
  gen_file=$(fm_busy_gen_path "$1" "$2")
  [ -f "$gen_file" ] || return 1
  IFS= read -r gen < "$gen_file" 2>/dev/null || gen=
  fm_busy_token_valid "$gen" || return 1
  printf '%s' "$gen"
}

# fm_busy_sources_for_harness: the semantic sources trusted to classify a
# task recorded with <harness>. One line, space-separated, possibly empty.
# The firstmate-owned sources are appended for every converted adapter.
# agy deliberately trusts nothing: it has no semantic WRITER, so it is not
# armed, and reads its rendered tail on demand in the classifier rather than
# through a stored record. Listing a source here without a writer that can
# clear it would seed a busy record nothing could ever settle.
fm_busy_sources_for_harness() {  # <harness>
  local adapter=
  case "${1:-}" in
    claude*) adapter=claude-hook ;;
    codex*)
      fm_busy_codex_semantic_source || { printf ''; return 0; }
      adapter='codex-hook codex-appserver'
      ;;
    pi) adapter=pi-ext ;;
    omp) adapter=omp-ext ;;
    *) printf ''; return 0 ;;
  esac
  printf '%s fm-spawn fm-interrupt fm-recovery' "$adapter"
}

fm_busy_source_trusted() {  # <harness> <source>
  local trusted
  trusted=$(fm_busy_sources_for_harness "$1")
  case " $trusted " in
    *" $2 "*) return 0 ;;
  esac
  return 1
}

fm_busy_time_us() {  # [path, for mtime instead of now]
  perl -MTime::HiRes=time,stat -e '
    if (@ARGV) {
      @info = stat($ARGV[0]);
      exit 1 unless @info;
      printf "%.0f", $info[9] * 1000000;
    } else {
      printf "%.0f", time() * 1000000;
    }
  ' "$@"
}

fm_busy_parse_time_us() {  # <serialized epoch>
  if [[ "$1" =~ ^(0|[1-9][0-9]{0,9})([.]([0-9]{6}))?$ ]]; then
    if [ -n "${BASH_REMATCH[3]:-}" ]; then
      printf '%s' "$((BASH_REMATCH[1] * 1000000 + 10#${BASH_REMATCH[3]}))"
    else
      printf '0'
    fi
    return 0
  fi
  return 1
}

# fm_busy_record_read: parse and validate state/<id>.busy-state against the
# armed gen. Prints "<state> <source> <event> <seq> <ts-us> <started-us> <jobs>" for a valid record.
# Non-zero returns name the reason on stdout instead:
#   missing      no record file (or no armed gen and no record)
#   malformed    unparseable line, bad tokens, or a missing armed gen for an
#                existing record
#   gen-mismatch a record from a stale incarnation
fm_busy_record_read() {  # <state-dir> <id>
  local state=$1 id=$2 rec gen line extra ver f
  local r_gen='' r_seq='' r_state='' r_source='' r_event='' r_ts='' r_started=0 r_jobs=-1
  rec=$(fm_busy_record_path "$state" "$id")
  if [ ! -f "$rec" ]; then
    printf 'missing'
    return 1
  fi
  if ! gen=$(fm_busy_current_gen "$state" "$id"); then
    # A record without an armed gen has no incarnation to bind to.
    printf 'malformed'
    return 1
  fi
  # shellcheck disable=SC2034 # extra exists only to prove the record is one line
  { IFS= read -r line && ! IFS= read -r extra; } < "$rec" 2>/dev/null || {
    printf 'malformed'
    return 1
  }
  # `read -a` rather than `set --`: it never glob-expands a field and never
  # touches the caller's positional parameters or shell options.
  local -a fields
  IFS=' ' read -r -a fields <<< "$line"
  ver=${fields[0]:-}
  [ "$ver" = "$FM_BUSY_LIB_VERSION" ] || { printf 'malformed'; return 1; }
  for f in "${fields[@]:1}"; do
    case "$f" in
      gen=*) r_gen=${f#gen=} ;;
      seq=*) r_seq=${f#seq=} ;;
      state=*) r_state=${f#state=} ;;
      source=*) r_source=${f#source=} ;;
      event=*) r_event=${f#event=} ;;
      ts=*) r_ts=${f#ts=} ;;
      started=*) r_started=${f#started=} ;;
      jobs=*) r_jobs=${f#jobs=} ;;
      *) printf 'malformed'; return 1 ;;
    esac
  done
  fm_busy_token_valid "$r_gen" || { printf 'malformed'; return 1; }
  fm_busy_token_valid "$r_source" || { printf 'malformed'; return 1; }
  fm_busy_token_valid "$r_event" || { printf 'malformed'; return 1; }
  case "$r_seq" in ''|*[!0-9]*) printf 'malformed'; return 1 ;; esac
  r_ts=$(fm_busy_parse_time_us "$r_ts") || { printf 'malformed'; return 1; }
  r_started=$(fm_busy_parse_time_us "$r_started") || { printf 'malformed'; return 1; }
  case "$r_jobs" in -1) ;; ''|*[!0-9]*) printf 'malformed'; return 1 ;; esac
  [ "$r_started" -le "$r_ts" ] || { printf 'malformed'; return 1; }
  case "$r_state" in busy|idle|unknown) : ;; *) printf 'malformed'; return 1 ;; esac
  if [ "$r_gen" != "$gen" ]; then
    printf 'gen-mismatch'
    return 1
  fi
  printf '%s %s %s %s %s %s %s' "$r_state" "$r_source" "$r_event" "$r_seq" "$r_ts" "$r_started" "$r_jobs"
}

fm_busy_adapter_record() {  # <state-dir> <id> <harness>
  local out source
  out=$(fm_busy_record_read "$1" "$2") || return 1
  source=${out#* }
  source=${source%% *}
  case "$source" in *-hook|*-ext) ;; *) return 1 ;; esac
  fm_busy_source_trusted "$3" "$source" || return 1
  printf '%s' "$out"
}

fm_busy_stopped_turn() {  # <state-dir> <id> <harness> <turn-ended-us>
  local out state source event seq ts started jobs ended=$4
  case "$ended" in ''|*[!0-9]*) return 1 ;; esac
  out=$(fm_busy_adapter_record "$1" "$2" "$3") || return 1
  read -r state source event seq ts started jobs <<< "$out"
  [ "$state:$source:$event" = idle:claude-hook:stop ] || return 1
  [ "$started" -gt 0 ] && [ "$started" -lt "$ended" ] || return 1
  [ "$ts" -ge "$((ended - 2000000))" ] && [ "$ts" -le "$((ended + 2000000))" ] || return 1
  printf '%s %s %s %s' "$started" "$seq" "$ts" "$jobs"
}

# fm_busy_agy_tail_busy: the AGY-only temporary rendered-tail fallback.
# Consumes the tail on stdin; 0 when any of AGY's independent busy signatures
# matches at its rendered position (docs/verification/agy.md):
#   - the `esc to cancel` token in the status row the TUI pins to the bottom of
#     the pane while a turn runs (verified live on agy 1.2.0 and 1.6.1; the
#     idle status row shows `? for shortcuts` instead);
#   - the `Press up to edit queued messages` status row that replaces it while
#     a turn runs with queued messages, a state Herdr reports as idle;
#   - a multi-step progress row such as `✻ 0/5 steps · ...` above the composer.
# The `Generating...` and `Running command...` spinner words are deliberately
# NOT matched: they are free-floating output, so ordinary worker output echoing
# them would classify an idle worker as busy. agy has no Firstmate worker busy
# hook, so this is the only pane-side source; it is never armed as a semantic
# writer (fm_busy_sources_for_harness trusts nothing for agy).
fm_busy_agy_tail_busy() {
  fm_busy_agy_footer foreground
}

# fm_busy_agy_tail_background: 0 when the AGY tail on stdin shows a background
# task still running: a task-panel row such as `● [13:23:15] <command> running`
# that agy 1.6.1 renders below the composer's closing rule. Between steps agy
# ends its turn while that task runs (the status row reads `? for shortcuts`
# and Herdr reads idle) and resumes on its own when the task finishes, so this
# is working-on-a-background-step evidence, never a running foreground turn:
# a doorbell typed then starts a turn rather than queueing.
fm_busy_agy_tail_background() {
  fm_busy_agy_footer background
}

fm_busy_agy_footer() {  # [background|foreground]
  awk -v mode="${1:-context}" '
    NF { last = $0 }
    rule == "" && /^[[:blank:]]*(✻|∙)[[:blank:]]+[0-9]+\/[0-9]+[[:blank:]]+steps[[:blank:]]+·/ {
      progress = 1; divider = 0; next
    }
    rule == "" && progress && /^[[:blank:]]*▸[[:blank:]]/ { next }
    /^[[:blank:]]*>([[:blank:]]|$)/ {
      composer = 1; composer_progress = progress
      rule = ""; status = ""; progress = 0; next
    }
    /^[[:blank:]]*────(─)* ctx [0-9]+% ─(─)*[[:blank:]]*$/ {
      rule = composer ? $0 : ""
      if (composer) labelled = 1
      composer = panel = running = 0
      status = ""
      next
    }
    rule != "" && status == "" && panel < 2 &&
      /^[[:blank:]]*[^[:blank:][:alnum:]]+[[:blank:]]+\[[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\][[:blank:]]/ {
      panel = 1
      if ($0 ~ /^[[:blank:]]*●[[:blank:]].*[[:blank:]]running[[:blank:]]*$/) running = 1
      next
    }
    /^[[:blank:]]*────(─)*[[:blank:]]*$/ {
      if (rule != "" && panel == 1) { panel = 2; next }
      if (rule == "" && progress && !divider) { divider = 1; next }
      composer = 0; rule = ""; progress = 0; next
    }
    NF && rule != "" {
      if (panel == 1 || (status != "" && status !~ /^[[:blank:]]*press esc again to browse or rewind[[:blank:]]*$/))
        rule = ""
      status = $0
    }
    NF { progress = 0 }
    END {
      valid = rule != "" && panel != 1 &&
        status ~ /^[[:blank:]]*(\? for shortcuts|esc to cancel|[Pp]ress up to edit queued messages|auto ·)/
      if (mode == "background") exit !(valid && panel == 2 && running)
      if (mode == "foreground") {
        if (valid)
          exit !(composer_progress || status ~ /^[[:blank:]]*(esc to cancel([[:blank:]]|$)|[Pp]ress up to edit queued messages([[:blank:]]|$))/)
        exit !(!labelled && last ~ /^[[:blank:]]*esc to cancel([[:blank:]]|$)/)
      }
      if (valid) {
        sub(/^.* ctx /, "", rule)
        sub(/%.*/, "", rule)
        print rule
      }
    }'
}

# --- launch-prompt signatures (fm_busy_launch_prompt_parked) ----------------
#
# Each function consumes a captured pane tail on stdin (the caller's whole
# tail40): a bordered dialog box renders many short lines of pure
# border/padding (`│  ...  │`) that are NOT whitespace-only, so a 12-line
# non-blank reduction can push the box's own heading text outside the window
# entirely, silently defeating the match. Matching the full capture avoids that
# trap; a signature is still best-effort exactly like the footer fallback - a
# screen taller than the capture can still scroll a signature out, so absence
# never proves the pane is NOT parked, only that this check cannot confirm it.

# fm_busy_claude_launch_prompt_tail: Claude's workspace-trust dialog
# ("Quick safety check: Is this a project you created or one you trust?",
# re-verified live on Claude Code 2.1.278, docs/verification/runtime-backends.md
# "Launch-prompt backstop signatures") and its separate external-CLAUDE.md-
# imports dialog ("Allow external CLAUDE.md file imports?", verified by
# disassembly, .agents/skills/harness-adapters/references/harness/claude.md
# "Hook trust" sibling section). fm-claude-trust.sh pre-registers both before
# launch; this is the backstop for when that registration did not take effect.
# Each dialog's own question text is paired with one of its own rendered
# option/footer lines, both required together: the question text alone is
# plausible self-referential prose a firstmate-repo worker could easily render
# on its own (fm-claude-trust.sh's header literally quotes both questions),
# but the option/footer pairing only ever renders inside the real dialog.
fm_busy_claude_launch_prompt_tail() {
  local buf
  buf=$(cat)
  if printf '%s' "$buf" | grep -qiE "${FM_BUSY_CLAUDE_TRUST_PROMPT_REGEX:-Quick safety check: Is this a project you created or one you trust\\?}" \
    && printf '%s' "$buf" | grep -qiE 'No, exit|Enter to confirm'; then
    return 0
  fi
  printf '%s' "$buf" | grep -qiE "${FM_BUSY_CLAUDE_IMPORTS_PROMPT_REGEX:-Allow external CLAUDE\\.md file imports\\?}" \
    && printf '%s' "$buf" | grep -qiE 'No, disable external imports|Yes, allow external imports'
}

# fm_busy_pi_launch_prompt_tail: Pi's project-trust dialog. Live-verified on
# pi 0.86.1 (2026-09-22) in a fresh untrusted worktree carrying a project-local
# Pi extension file (the shape a real ship/scout spawn may launch
# into): the rendered heading is "Trust project folder?" and its declining
# option is literally "Do not trust". An initial guess sourced only from the
# installed binary's UI strings ("Project trust", the internal panel-title
# component name, not this dialog's own rendered heading) was proven wrong by
# that live run and never matched the real screen - which is exactly why this
# class of check must be proven end to end rather than read off strings or a
# name. Matching BOTH the heading and "Do not trust" keeps this from firing on
# a worker's own prose that happens to use the common word "trust" alone.
# Covers omp too: it shares Pi's engine and the same project-trust gate.
fm_busy_pi_launch_prompt_tail() {
  local buf
  buf=$(cat)
  printf '%s' "$buf" | grep -qiE "${FM_BUSY_PI_LAUNCH_PROMPT_REGEX:-Trust project folder\\?}" \
    && printf '%s' "$buf" | grep -qiE 'Do not trust'
}

# fm_busy_launch_prompt_parked: dispatch to the signature above for <harness>,
# or fail when this harness has none. Consumes the tail on stdin. Scoped to
# exactly the harnesses fm-spawn.sh arms with the fm-spawn busy source
# (claude*, pi, omp) since only those can ever read a pinned "busy fm-spawn"
# record; codex already classifies unknown before a record is ever consulted.
fm_busy_launch_prompt_parked() {  # <harness>
  case "${1:-}" in
    claude*) fm_busy_claude_launch_prompt_tail ;;
    pi | omp) fm_busy_pi_launch_prompt_tail ;;
    *) return 1 ;;
  esac
}

# fm_busy_classify: semantic classification for a task whose endpoint the
# caller has already established as present. Prints "<verdict> <source>":
# busy|idle|unknown plus the producing source (see header). Never probes
# process state. <tail40> is optional pre-captured plain output: the agy arm
# captures it itself through fm_backend_capture when it is absent (or reports
# unknown capture-failed if that is unavailable too), while the launch-prompt
# backstop below has no capture fallback of its own - without a supplied tail40
# it is skipped entirely and a record still pinned at the fm-spawn seed keeps
# reading busy fm-spawn, unchanged.
fm_busy_classify() {  # <backend> <target> <harness> <id> <state-dir> [tail40]
  local backend=$1 target=$2 harness=$3 id=$4 state=$5 tail40=${6-}
  local out rc r_state r_source native
  case "$harness" in
    codex*)
      if ! fm_busy_codex_semantic_source; then
        printf 'unknown codex-unverified'
        return 0
      fi
      ;;
  esac
  out=$(fm_busy_record_read "$state" "$id") && rc=0 || rc=$?
  if [ "$rc" = 0 ]; then
    r_state=${out%% *}
    out=${out#* }
    r_source=${out%% *}
    if fm_busy_source_trusted "$harness" "$r_source"; then
      if [ "$r_state" = busy ] && [ "$r_source" = fm-spawn ] && [ -n "$tail40" ] \
        && printf '%s' "$tail40" | fm_busy_launch_prompt_parked "$harness"; then
        printf 'unknown launch-prompt'
      else
        printf '%s %s' "$r_state" "$r_source"
      fi
    else
      printf 'unknown source-mismatch'
    fi
    return 0
  fi
  case "$out" in
    malformed|gen-mismatch)
      printf 'unknown %s' "$out"
      return 0
      ;;
  esac
  # No record at all. A native herdr busy verdict is semantic enough to trust
  # for BUSY (streaming means a turn is running); native idle is narrower
  # than turn state (a long foreground tool call reads idle) and stays
  # unknown here.
  if { [ "$backend" = herdr ] || [ "$backend" = herdr-core ]; } && command -v fm_backend_busy_state >/dev/null 2>&1; then
    native=$(fm_backend_busy_state "$backend" "$target" 2>/dev/null || true)
    if [ "$native" = busy ]; then
      printf 'busy %s-native' "$backend"
      return 0
    fi
  fi
  case "$harness" in
    agy)
      if [ -z "$tail40" ]; then
        if command -v fm_backend_capture >/dev/null 2>&1; then
          tail40=$(fm_backend_capture "$backend" "$target" 40 2>/dev/null) || {
            printf 'unknown capture-failed'
            return 0
          }
        else
          printf 'unknown capture-failed'
          return 0
        fi
      fi
      # Best-effort: a long turn can scroll the busy marker out of the captured
      # tail, so its absence means "can't tell," never idle.
      if printf '%s' "$tail40" | fm_busy_agy_tail_busy; then
        printf 'busy agy-regex'
      else
        printf 'unknown agy-regex'
      fi
      return 0
      ;;
  esac
  printf 'unknown missing'
}

# fm_busy_classify_live: fm_busy_classify behind the one process-level
# override - a gone endpoint is dead, never busy. Requires fm-backend.sh to
# be sourced for fm_backend_target_exists.
fm_busy_classify_live() {  # <backend> <target> <harness> <id> <state-dir> [expected-label]
  local backend=$1 target=$2 harness=$3 id=$4 state=$5 label=${6-}
  if [ -z "$target" ]; then
    printf 'unknown no-target'
    return 0
  fi
  if ! fm_backend_target_exists "$backend" "$target" "$label" 2>/dev/null; then
    if [ "$backend" = herdr-core ]; then
      case "$(fm_backend_agent_state "$backend" "$target")" in
        dead|missing) ;;
        *) printf 'unknown capture-failed'; return 0 ;;
      esac
    fi
    printf 'dead endpoint-gone'
    return 0
  fi
  fm_busy_classify "$backend" "$target" "$harness" "$id" "$state"
}

# fm_busy_classify_meta: classify a task from its recorded metadata, so every
# consumer resolves backend, target, and harness the same way instead of
# re-deriving them. Requires fm-backend.sh to be sourced. <tail40> is
# optional pre-captured plain output reused by the contract's rendered-text
# checks: the AGY busy fallback and the launch-prompt backstop.
fm_busy_classify_meta() {  # <meta-file> <id> <state-dir> [tail40]
  local meta=$1 id=$2 state=$3 tail40=${4-} backend target harness
  [ -f "$meta" ] || { printf 'unknown missing'; return 0; }
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  harness=$(fm_meta_get "$meta" harness)
  if [ -z "$target" ]; then
    printf 'unknown no-target'
    return 0
  fi
  fm_busy_classify "$backend" "$target" "$harness" "$id" "$state" "$tail40"
}

# fm_busy_is_busy: boolean view for callers that only gate on provable
# activity. 0 iff the classification verdict is exactly busy; idle, unknown,
# and dead all return 1, so an unknown can never be silently promoted to
# either boolean pole - callers that must distinguish idle from unknown read
# the full classification instead.
fm_busy_is_busy() {  # <backend> <target> <harness> <id> <state-dir> [tail40]
  local verdict
  verdict=$(fm_busy_classify "$@")
  [ "${verdict%% *}" = busy ]
}
