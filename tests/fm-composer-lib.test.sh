#!/usr/bin/env bash
# tests/fm-composer-lib.test.sh - the shared composer-content classifier
# (bin/fm-composer-lib.sh), the ONE fleet-wide owner every backend adapter
# delegates its empty|pending|unknown verdict to.
#
# The load-bearing contract, task fm-composer-shellglyph-safety:
#   1. A BARE shell prompt glyph (`>`/`$`/`%`/`#`) on an unstructured row is a
#      dead shell, NOT an empty agent composer - it must read `unknown`
#      (unsafe-for-injection), never `empty`. This is the safety fix.
#   2. The SAME shell glyph INSIDE a bordered composer box is the harness's own
#      prompt and still reads `empty` (existing behavior preserved).
#   3. The AGENT prompt glyphs `❯` (claude), `›` (codex), `⟩` (muse), and `→`
#      (cursor) are a genuine empty agent composer either way, bordered or bare.
#   4. Real unsubmitted text reads `pending`; a known idle placeholder reads
#      `empty`.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-composer-lib.sh"

# classify <bordered> <content> [idle_re] -> echoes the verdict.
classify() { fm_composer_classify_content "$@"; }

# --- Safety fix: bare shell prompt is NOT an empty agent composer -----------

test_bare_shell_glyphs_are_unknown() {
  local g out
  for g in '>' '$' '%' '#'; do
    out=$(classify 0 "$g")
    [ "$out" = unknown ] \
      || fail "bare shell glyph '$g' must read unknown (dead shell, unsafe), got '$out'"
  done
  pass "fm_composer_classify_content: a bare shell prompt glyph (>/\$/%/#) reads unknown, never empty"
}

test_stripped_unbordered_content_uses_plain_content() {
  local plain out
  for plain in '$' 'user@host $'; do
    out=$(classify 0 '' '' sensitive "$plain")
    [ "$out" = unknown ] \
      || fail "stripped unbordered content '$plain' must retain its unknown safety verdict, got '$out'"
  done
  for plain in '❯' '›'; do
    out=$(classify 0 '' '' sensitive "$plain")
    [ "$out" = empty ] \
      || fail "a stripped agent glyph '$plain' must remain empty, got '$out'"
  done
  pass "fm_composer_classify_content: stripped unbordered content is unknown except verified agent glyphs"
}

test_bare_shell_prompt_with_command_is_not_empty() {
  local out
  # A dead shell showing a typed command must not read empty either.
  out=$(classify 0 '$ ls -la')
  [ "$out" != empty ] || fail "a bare shell prompt with a command must not read empty, got '$out'"
  pass "fm_composer_classify_content: a bare shell prompt carrying a command is not empty"
}

# --- Preserved: shell glyph inside a composer box is the harness prompt ------

test_bordered_shell_glyph_is_empty() {
  local g out
  for g in '>' '$' '%' '#'; do
    out=$(classify 1 "$g")
    [ "$out" = empty ] \
      || fail "a shell glyph '$g' inside a bordered composer box must read empty, got '$out'"
  done
  pass "fm_composer_classify_content: a bare prompt glyph inside a bordered composer box reads empty (claude's own idle composer)"
}

# --- Agent glyphs are empty either way --------------------------------------

test_agent_glyphs_are_empty_bordered_and_bare() {
  local out
  out=$(classify 0 '❯'); [ "$out" = empty ] || fail "bare claude '❯' should read empty, got '$out'"
  out=$(classify 0 '›'); [ "$out" = empty ] || fail "bare codex '›' should read empty, got '$out'"
  out=$(classify 1 '❯'); [ "$out" = empty ] || fail "bordered claude '❯' should read empty, got '$out'"
  out=$(classify 1 '›'); [ "$out" = empty ] || fail "bordered codex '›' should read empty, got '$out'"
  pass "fm_composer_classify_content: agent prompt glyphs (❯ claude, › codex) read empty bordered or bare"
}

# --- Empty content and idle placeholder -------------------------------------

test_empty_content_is_empty() {
  local out
  out=$(classify 0 ''); [ "$out" = empty ] || fail "empty bare content should read empty, got '$out'"
  out=$(classify 1 ''); [ "$out" = empty ] || fail "empty bordered content should read empty, got '$out'"
  pass "fm_composer_classify_content: an empty composer reads empty"
}

test_idle_placeholder_is_empty() {
  local idle='^Type a message\.\.\.$' out
  out=$(classify 1 'Type a message...' "$idle" sensitive 'Type a message...' 1 1)
  [ "$out" = pending ] || fail "placeholder-like text surviving a styled box capture should read pending, got '$out'"
  out=$(classify 1 '❯ Type a message...' "$idle" sensitive '❯ Type a message...' 1 0)
  [ "$out" = empty ] || fail "a glyph-bearing plain box placeholder should read empty, got '$out'"
  out=$(classify 0 '❯ Type a message...' "$idle" sensitive '❯ Type a message...' 0 1)
  [ "$out" = pending ] || fail "placeholder text on a styled bare input row must be pending, got '$out'"
  out=$(classify 0 '❯ Type a message...' "$idle" sensitive '❯ Type a message...' 0 0)
  [ "$out" = unknown ] || fail "placeholder text on a plain bare input row must be unknown, got '$out'"
  out=$(classify 1 'Type a message...')
  [ "$out" = pending ] || fail "without an idle regex the placeholder text is pending, got '$out'"
  pass "fm_composer_classify_content: idle matching is limited to proven placeholder positions"
}

test_idle_placeholder_case_mode_is_explicit() {
  local idle='^Type a message\.\.\.$' out
  out=$(classify 1 'type a message...' "$idle" sensitive 'type a message...' 1 0)
  [ "$out" = pending ] || fail "a case-variant idle placeholder should remain pending by default, got '$out'"
  out=$(classify 1 'type a message...' "$idle" insensitive 'type a message...' 1 0)
  [ "$out" = empty ] || fail "an explicitly insensitive plain placeholder should read empty, got '$out'"
  pass "fm_composer_classify_content: idle matching preserves the caller's case mode"
}

# --- Real text is pending ---------------------------------------------------

test_real_text_is_pending() {
  local out
  out=$(classify 0 '❯ fix findings 1 and 3'); [ "$out" = pending ] || fail "bare '❯ <text>' should be pending, got '$out'"
  out=$(classify 1 '> deploy staging now'); [ "$out" = pending ] || fail "bordered '> <text>' should be pending, got '$out'"
  # A slash-command popup argument-hint placeholder is still unsubmitted text.
  out=$(classify 1 '/compact compaction instructions'); [ "$out" = pending ] || fail "a popup placeholder fill should be pending, got '$out'"
  pass "fm_composer_classify_content: real unsubmitted text reads pending (including a popup argument-hint fill)"
}

# =============================================================================
# fm_composer_classify_screen: the adapter-facing screen classifier and the
# correctness matrix (audit data/fm-composer-consolidation-audit-s1, task
# fm-composer-thin-adapter-refactor-r1).
#
# Retained audit fixtures include byte-level captures of REAL idle harnesses:
# claude 2.1.226 (bare `❯` + U+00A0 NO-BREAK SPACE), codex 0.146.0 (bold `›`
# + SGR-2 dim hint), codex 0.154.0 (the same `›` amid a braille starfield over
# a status footer, captured through Herdr on 2026-09-15), pi (blank row
# between solid `─` rules), plus a claude prompt row
# whose glyph follows a bare SGR reset (`ESC[m` `❯` U+00A0).
#
# Capability profiles: herdr (styled+identity), styled-without-identity, and
# plain profiles. Every
# emptiness verdict is asserted under the ambient UTF-8 locale AND LC_ALL=C,
# pinning the locale-safe Unicode-space normalization (issue #1988).
# =============================================================================

ESC=$(printf '\033')
NBSP=$(printf '\302\240')
CAPS_STYLED=$'styled=1\nidentity=1\nrows=20'      # herdr
CAPS_STYLED_NOID=$'styled=1\nidentity=0\nrows=20'
CAPS_PLAIN=$'styled=0\nidentity=0\nrows=20'

# assert_screen <label> <want> <caps> <screen> [identity]: one
# verdict, asserted under the ambient locale AND LC_ALL=C.
assert_screen() {
  local label=$1 want=$2 out
  shift 2
  out=$(fm_composer_classify_screen "$@")
  [ "$out" = "$want" ] || fail "$label: expected $want, got '$out'"
  out=$(LC_ALL=C fm_composer_classify_screen "$@")
  [ "$out" = "$want" ] || fail "$label under LC_ALL=C: expected $want, got '$out'"
}

test_matrix_claude_bare_nbsp_row() {
  # Real idle claude: `❯` + U+00A0, borderless, between horizontal rules.
  # The audit's headline defect: this row read `pending` under LC_ALL=C
  # (issue #1988), deferring every away-mode escalation in daemon contexts.
  local screen typed
  screen=$'transcript line\n────────────────────────\n❯'"$NBSP"$'\n────────────────────────\n  bypass permissions'
  assert_screen "claude idle on herdr" empty "$CAPS_STYLED" "$screen" probe-absent
  assert_screen "claude idle styled without identity" empty "$CAPS_STYLED_NOID" "$screen"
  assert_screen "claude idle unstyled" empty "$CAPS_PLAIN" "$screen"
  typed=$'────────────────────────\n❯ fix the login bug\n────────────────────────'
  # Plain capture cannot tell typed text from claude's rotating suggestion:
  # the styled=0 degradation defers instead of fabricating pending.
  assert_screen "claude typed on plain backends" unknown "$CAPS_PLAIN" "$typed"
  pass "matrix: claude's ❯+NBSP row reads empty on every profile in both locales (#1988)"
}

test_matrix_claude_arrow_statusline_footer() {
  # Real claude 2.x on herdr (captured live 2026-09-20, herdr 0.8.0): the
  # composer is a bare `❯`+U+00A0 row between two solid rules, and the harness
  # draws a user statusLine plus its permission-mode hint directly BELOW the
  # closing rule. That statusLine opened with `→`, which is Cursor's own agent
  # prompt glyph, so the bottom-most-candidate rule selected the statusLine as
  # a bare composer, swallowed the hint row beneath it as wrapped input, and
  # every steer to a claude worker was refused with a `pending` verdict on a
  # visibly empty composer. A pair that closed over a bare agent-glyph row is
  # a proven composer container, so its contiguous non-blank footer rows are
  # furniture and cannot outrank the composer they sit under.
  local pair footer screen typed residue claude_idle
  claude_idle=$(printf 'claude\tidle')
  pair=$'transcript line\n────────────────────────\n❯'"$NBSP"$'\n────────────────────────'
  footer=$'\n  → repo git:(fm/branch)× | Opus 5 | ctx 15%\n  ⏵⏵ bypass permissions on (shift+tab to cycle)'
  screen="$pair$footer"
  assert_screen "claude idle under an arrow statusline on herdr" empty "$CAPS_STYLED" "$screen" "$claude_idle"
  assert_screen "claude idle under an arrow statusline styled without identity" empty "$CAPS_STYLED_NOID" "$screen"
  assert_screen "claude idle under an arrow statusline unstyled" empty "$CAPS_PLAIN" "$screen"
  # The protection this must NOT remove: real unsubmitted text in that same
  # composer, under that same statusline, still refuses.
  typed=$'transcript line\n────────────────────────\n❯ fix the login bug\n────────────────────────'"$footer"
  assert_screen "claude typed under an arrow statusline" pending "$CAPS_STYLED" "$typed" "$claude_idle"
  # The live second defect: a stray SGR mouse report left in the composer by
  # a click in the pane is real pending content, not furniture.
  residue=$'transcript line\n────────────────────────\n❯ <65;77;27M\n────────────────────────'"$footer"
  assert_screen "stray mouse report in the composer" pending "$CAPS_STYLED" "$residue" "$claude_idle"
  pass "matrix: claude's arrow statusline is footer furniture, not a composer holding text"
}

test_composer_footer_demotion_needs_a_proven_pair() {
  # The demotion is bounded in two directions, and each bound is a case
  # where a lower glyph row IS the live composer.
  local screen out claude_idle pi_idle
  claude_idle=$(printf 'claude\tidle'); pi_idle=$(printf 'pi\tidle')
  # 1. Contiguity: a blank row ends the footer zone, so a composer redrawn
  #    below an old rule pair still wins.
  screen=$'────────────────────────\n❯ old draft\n────────────────────────\n  › repo git:(main)\n\n›'
  assert_screen "blank row reopens lower candidates" empty "$CAPS_STYLED_NOID" "$screen"
  # 2. Proof: a pair that closed over NO agent-glyph row proves no composer,
  #    so nothing below it is demoted. pi's own blank pair is exactly that.
  screen=$'────────────────────────\n\n────────────────────────\n›'
  assert_screen "an unproven pair demotes nothing" empty "$CAPS_STYLED_NOID" "$screen"
  # A later pair WITHOUT a glyph row must reopen candidates the earlier proven
  # pair had closed, so the zone cannot leak down a screen.
  screen=$'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\n  › repo git:(main)\n────────────────────────\n────────────────────────\n›'
  assert_screen "a later unproven pair reopens candidates" empty "$CAPS_STYLED_NOID" "$screen"
  # And the strict posture is untouched: a footer row alone proves nothing.
  out=$(fm_composer_classify_screen "$CAPS_STYLED_NOID" $'transcript\n  → repo git:(main) | Opus 5')
  [ "$out" != empty ] \
    || fail "an unanchored statusline row must never prove an empty composer, got '$out'"
  out=$(fm_composer_classify_screen "$CAPS_STYLED_NOID" '→')
  [ "$out" = unknown ] || fail "a retired adapter glyph must not prove a composer, got '$out'"
  pass "fm_composer_classify_screen: footer demotion needs a contiguous, glyph-proven pair"
}

test_composer_footer_zone_is_shape_independent() {
  # The same captain-facing failure on the BORDERED composer: claude 2.x
  # renders its composer inside a rounded box on a wide pane, and a user
  # statusLine opening with a foreign prompt glyph (`›`, Codex's prompt glyph)
  # plus the permission hint still land on the two contiguous rows below the
  # closing border. The footer-zone invariant is a property of an envelope
  # proven by a glyph row inside it, not of the pi separator pair, so it must
  # hold here too.
  local box footer screen out claude_idle footer_glyph
  claude_idle=$(printf 'claude\tidle')
  box=$'transcript line\n╭───────────────────────────╮\n│ ❯'"$NBSP"$'                        │\n╰───────────────────────────╯'
  for footer_glyph in '→' '›'; do
    footer=$'\n '"$footer_glyph"$' repo git:(fm/branch)× | Opus 5 | ctx 15%\n ⏵⏵ bypass permissions on'
    screen="$box$footer"
    assert_screen "boxed claude idle under an arrow statusline on herdr" empty "$CAPS_STYLED" "$screen" "$claude_idle"
    assert_screen "boxed claude idle under an arrow statusline styled without identity" empty "$CAPS_STYLED_NOID" "$screen"
    assert_screen "boxed claude idle under an arrow statusline unstyled" empty "$CAPS_PLAIN" "$screen"
    out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$screen")
    case "$out" in
      *'repo git:'*|*'bypass permissions'*)
        fail "the statusline footer must never be extracted as composer content, got '$out'" ;;
    esac
    # The protection this must NOT remove: real unsubmitted text inside that same
    # bordered composer, under that same footer, still refuses.
    screen=$'transcript line\n╭───────────────────────────╮\n│ ❯ half-typed draft        │\n╰───────────────────────────╯'"$footer"
    assert_screen "boxed claude typed under an arrow statusline" pending "$CAPS_STYLED" "$screen" "$claude_idle"
    assert_screen "boxed claude typed under an arrow statusline without identity" pending "$CAPS_STYLED_NOID" "$screen"
    assert_screen "boxed claude typed under an arrow statusline unstyled" pending "$CAPS_PLAIN" "$screen"
    out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$screen")
    [ "$out" = 'half-typed draft' ] || fail "boxed draft extraction included footer furniture: '$out'"
  done
  # The deliberate counterexample, pinned as such: codex's startup banner has
  # no glyph row inside it, so it proves no composer, opens no footer zone, and
  # the live bare row contiguously below it keeps winning.
  screen=$'╭────────────────────────╮\n│ permissions: YOLO mode │\n╰────────────────────────╯\n❯'"$NBSP"
  assert_screen "unproven banner still yields to the bare row below it" empty "$CAPS_PLAIN" "$screen"
  pass "fm_composer_classify_screen: the footer zone holds for boxes, not only separator pairs"
}

test_composer_footer_zone_refuses_rather_than_allows() {
  # The footer-zone demotion is ASYMMETRIC: `empty` is the only verdict that
  # authorizes fm-send to type into the pane, so the rule may move a verdict
  # toward refusing but never toward `empty`. Every screen below classified
  # `pending` before the footer zone existed and must never read `empty`.
  local screen out
  # 1. Draft loss. A row leading with the SAME glyph the envelope was proven by
  #    is a live composer, not furniture, and must keep winning - otherwise the
  #    doorbell types over a draft the worker can see.
  screen=$'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\n❯ my typed draft'
  assert_screen "separated: a live draft below the pair keeps winning" pending "$CAPS_STYLED_NOID" "$screen"
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'my typed draft' ] \
    || fail "the live draft must be the extracted composer content, got '$out'"
  screen=$'╭────────────────────────╮\n│ ❯'"$NBSP"$'                     │\n╰────────────────────────╯\n❯ my typed draft'
  assert_screen "boxed: a live draft below the box keeps winning" pending "$CAPS_STYLED_NOID" "$screen"
  # 2. Working agent. Unclaimed activity below a proven envelope is not
  #    furniture in EITHER row order, even when one of the rows leads with a
  #    foreign agent glyph, so the envelope above it stays stale.
  for screen in \
    $'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\nWorking on request...\n› ran npm test (3 failures)' \
    $'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\n› ran npm test (3 failures)\nWorking on request...' \
    $'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\nWorking on request...\n› ran npm test (3 failures)' \
    $'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\n› ran npm test (3 failures)\nWorking on request...' \
    $'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\nWorking on request...\n→ ran npm test (3 failures)' \
    $'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\n→ ran npm test (3 failures)\nWorking on request...' \
    $'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\nWorking on request...\n→ ran npm test (3 failures)' \
    $'────────────────────────\n❯'"$NBSP"$'\n────────────────────────\n→ ran npm test (3 failures)\nWorking on request...'
  do
    out=$(fm_composer_classify_screen "$CAPS_STYLED_NOID" "$screen")
    [ "$out" != empty ] \
      || fail "a working agent below a proven envelope must never read empty, got '$out'"
    out=$(LC_ALL=C fm_composer_classify_screen "$CAPS_STYLED_NOID" "$screen")
    [ "$out" != empty ] \
      || fail "a working agent below a proven envelope must never read empty under LC_ALL=C, got '$out'"
  done
  # 3. The other direction, which the demotion must not invert either: a pair
  #    holding a QUOTED prompt in the transcript above a live, visibly empty
  #    composer row reads empty, and the quoted text is never composer content.
  screen=$'────────────────────────\ntranscript one\ntranscript two\n❯ some quoted prompt in the transcript\n────────────────────────\n❯'"$NBSP"
  assert_screen "a quoted prompt above a live empty row stays empty" empty "$CAPS_STYLED_NOID" "$screen"
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  case "$out" in
    *'some quoted prompt'*) fail "a quoted transcript prompt must never be composer content, got '$out'" ;;
  esac
  pass "fm_composer_classify_screen: the footer zone only ever refuses, never allows"
}

test_matrix_codex_dim_hint_row() {
  # Real idle codex: bold `›`, reset, then an SGR-2 dim hint. Styled captures
  # strip the ghost and prove empty; plain captures must defer as unknown -
  # NEVER the old false `pending` that read the hint as unsent text.
  local styled plain
  styled=$'banner\n'"${ESC}[1m›${ESC}[0m ${ESC}[2mUse /skills to list available skills${ESC}[0m"
  plain=$'banner\n› Use /skills to list available skills'
  assert_screen "codex idle on herdr" empty "$CAPS_STYLED" "$styled"
  assert_screen "codex idle styled without identity" empty "$CAPS_STYLED_NOID" "$styled"
  assert_screen "codex idle on plain backends" unknown "$CAPS_PLAIN" "$plain"
  pass "matrix: codex's dim hint is empty when styling proves it, unknown (never pending) when it cannot"
}

test_matrix_herdr_halfblock_rule_bounds_bare_wrap() {
  # Herdr draws a composer's rules with half-block glyphs (▄ above, ▀ below)
  # rather than the box-drawing family. Without treating those as edges, a bare
  # composer's WRAP region walks through its own closing rule and swallows the
  # footer, whose real content turns an idle pane into a false `pending`.
  local screen out
  fm_composer_row_has_edge ' ▀▀▀' \
    || fail "a half-block rule row must count as a structural edge"
  fm_composer_row_has_edge ' ▄▄▄' \
    || fail "the upper half-block rule must count as a structural edge"
  screen=$'transcript\n ▄▄▄▄▄▄▄▄\n  ❯'"$NBSP"$'\n ▀▀▀▀▀▀▀▀\n  Status footer · Run Everything\n  ~/wt · 64cdd3a'
  out=$(fm_composer_classify_screen "$CAPS_STYLED" "$screen")
  [ "$out" = empty ] \
    || fail "an idle bare composer inside herdr half-block rules must read empty, got '$out'"
  pass "matrix: herdr half-block rules bound a bare composer's wrap region"
}

test_matrix_omp_status_row_bounds_bare_composer() {
  # omp (Oh My Pi) draws its status line directly BELOW the borderless `❯`
  # composer. Captured live through Herdr on omp 18.1.11 under the captain's
  # unicode preset (idle), plus the nerd-preset idle row and the busy spinner
  # row from the 18.1.2 investigation. Without the status-row rule the bare
  # wrap region swallows that row and an idle omp pane reads `pending`, which
  # skipped the doorbell on the first live omp worker.
  local idle_unicode idle_nerd busy typed
  idle_unicode=$'transcript line

❯
 π  · ◔ GPT-6-Astra · 🌳 …-workspace · ⑂ detached · ◫ 15.4%/272K ⟲ · (sub)'
  idle_nerd=$'transcript line

❯
 󰵗  ·  qwen3:8b ·  kun-agent-workspace/… ·  detached ?1 ·  36.7%/41K'
  busy=$'transcript line

  ⎋ Working…

❯
 ⠧ 11s  · ◔ GPT-6-Astra · ◫ 15.4%/272K'
  typed=$'transcript line

❯ fix the flaky test
 π  · ◔ GPT-6-Astra · 🌳 …-workspace · ⑂ detached · ◫ 15.4%/272K ⟲ · (sub)'
  # Non-vacuousness: each status row is real non-blank content that the wrap
  # region would otherwise take as typed input.
  _fm_composer_row_is_omp_status ' π  · ◔ GPT-6-Astra · 🌳 …-workspace' \
    || fail "the unicode-preset omp status row must be recognized as furniture"
  _fm_composer_row_is_omp_status ' 󰵗  ·  qwen3:8b ·  kun-agent-workspace/… ·  detached ?1 ·  36.7%/41K' \
    || fail "the nerd-preset omp status row must be recognized as furniture"
  _fm_composer_row_is_omp_status ' ⠧ 11s  · ◔ GPT-6-Astra' \
    || fail "the busy omp spinner row must be recognized as furniture"
  _fm_composer_row_is_omp_status 'fix the flaky test' \
    && fail "ordinary typed text must not be mistaken for omp status furniture"
  _fm_composer_row_is_omp_status 'please rerun the suite and report' \
    && fail "ordinary prose must not be mistaken for omp status furniture"
  # Only omp's identity cell opens the row: a wrapped typed row that happens
  # to begin with a short word and a spaced middle dot is composer input.
  _fm_composer_row_is_omp_status 'fix · tests before pushing' \
    && fail "wrapped typed text with a middle dot must not be mistaken for omp status furniture"
  # The ascii preset's identity cell is `pi`, but that preset separates its
  # cells with ` - `, so a row opening `pi ·` is never omp furniture.
  _fm_composer_row_is_omp_status 'pi · e · phi as the three constants' \
    && fail "typed text opening 'pi ·' must not be mistaken for omp status furniture"
  _fm_composer_row_is_omp_status ' ⣾ 3s  · ◔ GPT-6-Astra' \
    || fail "the status-set omp spinner row must be recognized as furniture"
  assert_screen "idle omp (unicode preset)" empty "$CAPS_STYLED" "$idle_unicode"
  assert_screen "idle omp (nerd preset)" empty "$CAPS_STYLED" "$idle_nerd"
  assert_screen "busy omp keeps an empty composer" empty "$CAPS_STYLED" "$busy"
  assert_screen "typed omp text is pending" pending "$CAPS_STYLED" "$typed"
  assert_screen "idle omp on a plain capture" empty "$CAPS_PLAIN" "$idle_unicode"
  pass "matrix: omp's status row bounds the bare composer's wrap region"
}

test_matrix_omp_idle_followup_suggestion() {
  # Real omp 19.6.0 capture (titanium theme, borderless overlay): after a turn
  # finishes with composer.predictions enabled, omp draws a follow-up
  # suggestion directly after `❯ ` in muted slate grey 38;2;141;148;163 (no
  # SGR 2, luminance ~147.6, chroma 22), while real typed text renders bright
  # 38;2;229;229;231 (luminance ~229.2). Under the `dark` theme `dim` is
  # 38;2;143;151;165 (luma ~150.2, chroma 22). Styled captures must prove the
  # idle suggestion empty on Herdr, keep real typed text and
  # colored typed text in other harnesses pending, and degrade unstyled
  # captures safely to unknown.
  local status_row suggestion_titanium suggestion_dark suggestion_italic
  local typed_omp typed_prefix plain_suggestion claude_muted_ghost claude_muted_typed
  local colored_typed
  status_row=" ${ESC}[38;2;141;148;163mπ${ESC}[39m ${ESC}[38;2;42;48;56m·${ESC}[39m ${ESC}[38;2;0;180;255m◒ Qwen4-35B-A3B${ESC}[39m ${ESC}[38;2;42;48;56m·${ESC}[39m ${ESC}[38;2;0;255;136m⑂ main${ESC}[39m ${ESC}[38;2;42;48;56m·${ESC}[39m ◫ ${ESC}[38;2;156;163;176m16.0%/131K${ESC}[39m"
  suggestion_titanium="transcript line"$'\n\n'"❯ ${ESC}[38;2;141;148;163maye, now run them both in this repo and show me what you find${ESC}[39m"$'\n'"$status_row"
  suggestion_dark="transcript line"$'\n\n'"❯ ${ESC}[38;2;143;151;165mrun the targeted regression tests next${ESC}[39m"$'\n'"$status_row"
  suggestion_italic="transcript line"$'\n\n'"❯ ${ESC}[3m${ESC}[38;2;141;148;163mitalic muted follow-up suggestion${ESC}[0m"$'\n'"$status_row"
  typed_omp="transcript line"$'\n\n'"❯ ${ESC}[38;2;229;229;231mreal user typed text${ESC}[39m"$'\n'"$status_row"
  typed_prefix="transcript line"$'\n\n'"❯ ${ESC}[38;2;229;229;231mrun tests${ESC}[38;2;141;148;163m and check lint${ESC}[39m"$'\n'"$status_row"
  plain_suggestion=$(printf '%s\n' "$suggestion_titanium" | fm_composer_strip_ansi)

  assert_screen "omp 19.6.0 titanium follow-up suggestion on herdr" empty "$CAPS_STYLED" "$suggestion_titanium"
  assert_screen "omp 19.6.0 titanium follow-up suggestion styled without identity" empty "$CAPS_STYLED_NOID" "$suggestion_titanium"
  assert_screen "omp 19.6.0 dark-theme follow-up suggestion on herdr" empty "$CAPS_STYLED" "$suggestion_dark"
  assert_screen "omp italic+muted-grey follow-up suggestion on herdr" empty "$CAPS_STYLED" "$suggestion_italic"

  assert_screen "omp real typed text on herdr" pending "$CAPS_STYLED" "$typed_omp"
  assert_screen "omp typed prefix with trailing muted-grey completion on herdr" pending "$CAPS_STYLED" "$typed_prefix"

  assert_screen "omp unstyled trailing suggestion degrades to unknown" unknown "$CAPS_PLAIN" "$plain_suggestion"

  # Claude's muted-grey `❯` glyph (38;2;128;130;131) combined with a dim ghost
  # suggestion strips to empty on a styled capture and must still prove empty
  # via the bare agent-glyph proof, while real typed text stays pending and
  # unstyled trailing text stays unknown.
  claude_muted_ghost=$'transcript line\n\n'"${ESC}[0m${ESC}[38;2;128;130;131m❯${NBSP}${ESC}[0m${ESC}[2mTry \"fix the flaky test\"${ESC}[0m"
  claude_muted_typed=$'transcript line\n\n'"${ESC}[0m${ESC}[38;2;128;130;131m❯${NBSP}${ESC}[0mfix the flaky test"
  assert_screen "claude muted-grey glyph plus dim suggestion on herdr" empty "$CAPS_STYLED" "$claude_muted_ghost"
  assert_screen "claude muted-grey glyph plus real typed text on herdr" pending "$CAPS_STYLED" "$claude_muted_typed"
  assert_screen "claude muted-grey glyph plus unstyled suggestion stays unknown" unknown "$CAPS_PLAIN" "$(printf '%s\n' "$claude_muted_ghost" | fm_composer_strip_ansi)"

  # Saturated and bright colored real user input in other harnesses stays pending.
  for colored_typed in \
    "❯ ${ESC}[38;2;0;180;255mcyan typed input${ESC}[39m" \
    "› ${ESC}[38;2;90;160;90mgreen typed input${ESC}[39m" \
    "❯ ${ESC}[3m${ESC}[38;2;229;229;231mbright italic typed${ESC}[0m"; do
    assert_screen "colored real typed input stays pending ($colored_typed)" pending "$CAPS_STYLED" "$colored_typed"
  done
  pass "matrix: omp muted-grey idle follow-up suggestions read empty while typed, colored, and unstyled inputs stay safe"
}

test_matrix_omp_thinking_effort_hint() {
  # OMP 19.6.0's empty borderless row has a right-aligned bright key glyph
  # followed by italic muted text; normal typed copies must remain pending.
  local hint status screen typed plain out caps
  hint="${ESC}[38;2;0;180;255m⇧⇥${ESC}[39m ${ESC}[3m${ESC}[38;2;141;148;163mto change thinking effort"
  status="${ESC}[0m ${ESC}[38;2;141;148;163mπ${ESC}[39m · GPT-5.2 · 4.7%/400K"
  screen=$'transcript\n\n'"❯ ${ESC}[38;2;229;229;231m                         $hint"$'\n'"$status"
  plain=$(printf '%s\n' "$screen" | fm_composer_strip_ansi)
  for caps in "$CAPS_STYLED" "$CAPS_STYLED_NOID"; do
    assert_screen "omp bright thinking hint is empty" empty "$caps" "$screen"
    typed=${screen/"$hint"/"${hint}${ESC}[0m"}
    assert_screen "omp hint with same-row reset is empty" empty "$caps" "$typed"
    typed=$'transcript\n\n'"❯ ${ESC}[38;2;229;229;231m$hint"$'\n'"$status"
    assert_screen "hint styling without right-alignment gap is pending" pending "$caps" "$typed"
    typed=${screen/❯ /❯ real typed input}
    assert_screen "omp hint preserves typed prefix" pending "$caps" "$typed"
    typed=$'transcript\n\n'"❯ ${ESC}[38;2;229;229;231m⇧⇥ to change thinking effort${ESC}[39m"$'\n'"$status"
    assert_screen "omp typed copy of hint is pending" pending "$caps" "$typed"
    typed=$'transcript\n\n'"❯ ${ESC}[38;2;0;180;255m⇧⇥${ESC}[39m to change thinking effort"$'\n'"$status"
    assert_screen "bright key glyph alone is not furniture" pending "$caps" "$typed"
    typed=${screen/to change thinking effort/to change thinking effort typed suffix}
    assert_screen "omp hint with trailing text is pending" pending "$caps" "$typed"
    # Herdr Core's repaint of the same row closes each styled run with a reset.
    typed=$'transcript\n\n'"❯ ${ESC}[38;2;229;229;231m                         ${ESC}[0m${ESC}[38;2;0;180;255m⇧⇥${ESC}[0m ${ESC}[3m${ESC}[38;2;141;148;163mto change thinking effort${ESC}[0m"$'\n'"$status"
    assert_screen "omp hint as Core repaints it is empty" empty "$caps" "$typed"
    assert_screen "Core-repainted omp hint preserves typed prefix" pending "$caps" "${typed/❯ /❯ real typed input}"
    assert_screen "Core-repainted omp hint with trailing text is pending" pending "$caps" \
      "${typed/to change thinking effort/to change thinking effort typed suffix}"
    typed=${screen/π/not-an-omp-footer}
    # Keep the footer free of the independent context-usage status signature.
    typed=${typed/4.7%\/400K/no context stats}
    assert_screen "hint styling without omp status is pending" pending "$caps" "$typed"
    typed=$'transcript\n\n'"❯ ${ESC}[38;2;229;229;231m                         $hint"$'\nwrapped user input\n'"$status"
    assert_screen "hint-like text before wrapped user input is pending" pending "$caps" "$typed"
  done
  assert_screen "unstyled omp hint stays unknown" unknown "$CAPS_PLAIN" "$plain"
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$screen")
  [ -z "$out" ] || fail "omp hint must not be extracted as user input, got '$out'"
  typed=${screen/❯ /❯ real typed input}
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$typed")
  [ "$out" = 'real typed input' ] || fail "omp hint stripping must preserve typed input, got '$out'"
  pass "matrix: omp thinking hint is furniture only with styling and adjacent status; real input remains pending"
}

# codex_cell <grey> <glyph>: one codex 0.154 starfield cell exactly as the
# harness draws it - a truecolor grey foreground, the composer's grey
# background, the braille glyph, then a reset.
codex_cell() {
  printf '%s[38;2;%s;%s;%sm%s[48;2;57;57;57m%s%s[0m' "$ESC" "$1" "$1" "$1" "$ESC" "$2" "$ESC"
}

test_matrix_codex_idle_starfield_furniture() {
  # Real idle codex-cli 0.154.0 (gpt-6-astra, fast mode) captured byte-for-byte
  # through Herdr (`pane read --format ansi`) from a live codex pane:
  # an animated braille "starfield" on the row above the bold `›`, on the `›`
  # row behind the SGR-2 dim `Ask Codex to do anything` placeholder, and on
  # the row below, then a bright model/path/title status footer. The cells are
  # truecolor greys on BOTH sides of the 128 ghost-luma ceiling, so the
  # brighter ones survive the ghost strip, and the rows below the glyph carry
  # no structural edge. The bare shape therefore extended its wrap region over
  # the two rows beneath the glyph and read the survivors as wrapped typed
  # input: `pending`, which deferred every steering doorbell for that pane.
  local bg="${ESC}[48;2;57;57;57m" above glyph glyph2 below footer
  local screen screen2 plain plain2 ascii_screen stripped out
  above="${ESC}[0m${bg}                         ${ESC}[0m$(codex_cell 82 ⢀)${bg}      ${ESC}[0m$(codex_cell 136 ⠂)${bg} ${ESC}[0m$(codex_cell 163 ⠄)${bg}     ${ESC}[0m$(codex_cell 118 ⠈)"
  glyph="${ESC}[0m${ESC}[1m${bg}›${ESC}[0m${bg} ${ESC}[0m${ESC}[2m${bg}Ask Codex to do anything${ESC}[0m$(codex_cell 117 ⡀)${bg}  ${ESC}[0m$(codex_cell 88 ⠈)${bg}       ${ESC}[0m$(codex_cell 156 ⠂)${bg}        ${ESC}[0m$(codex_cell 71 ⠁)$(codex_cell 161 ⠐)${bg} ${ESC}[0m$(codex_cell 165 ⠁)"
  # A second live sample of the same pane, minutes later: the animation had
  # placed a bright cell BETWEEN the glyph and the placeholder.
  glyph2="${ESC}[0m${ESC}[1m${bg}›${ESC}[0m$(codex_cell 138 ⠁)${ESC}[2m${bg}Ask Codex to do anything${ESC}[0m$(codex_cell 163 ⡀)${bg}  ${ESC}[0m$(codex_cell 132 ⠈)"
  below="${ESC}[0m${bg}        ${ESC}[0m$(codex_cell 101 ⠐)${bg}    ${ESC}[0m$(codex_cell 111 ⠄)${bg}   ${ESC}[0m$(codex_cell 165 ⠠)${bg}  ${ESC}[0m$(codex_cell 121 ⢀)$(codex_cell 122 ⠠)$(codex_cell 81 ⡀)$(codex_cell 150 ⠄⠂)"
  footer="  ${ESC}[0m${ESC}[38;2;246;226;183mgpt-6-astra high fast${ESC}[0m${ESC}[2m · ${ESC}[0m${ESC}[38;2;171;223;167m~/Projects/purser${ESC}[0m${ESC}[2m · ${ESC}[0m${ESC}[38;2;156;222;211mLaunch Purser desk brief${ESC}[0m"
  screen=$'transcript line\n\n'"$above"$'\n'"$glyph"$'\n'"$below"$'\n'"$footer"
  screen2=$'transcript line\n\n'"$above"$'\n'"$glyph2"$'\n'"$below"$'\n'"$footer"
  plain=$(printf '%s\n' "$screen" | fm_composer_strip_ansi)
  plain2=$(printf '%s\n' "$screen2" | fm_composer_strip_ansi)

  # NON-VACUOUSNESS: the ghost strip really leaves braille survivors behind the
  # placeholder and on the row below (cells above the luma ceiling), and the
  # footer really is non-blank, edge-free content the wrap region would take.
  stripped=$(printf '%s\n' "$glyph" | fm_composer_strip_ghost)
  fm_composer_normalize_trim_var stripped
  [ "$stripped" != '›' ] \
    || fail "the glyph row's starfield cells must survive ghost stripping, or the furniture case is vacuous"
  stripped=$(printf '%s\n' "$stripped" | fm_composer_strip_braille)
  fm_composer_normalize_trim_var stripped
  [ "$stripped" = '›' ] \
    || fail "everything surviving ghost stripping behind the glyph must be braille, got '$stripped'"
  stripped=$(printf '%s\n' "$below" | fm_composer_strip_ghost)
  fm_composer_normalize_trim_var stripped
  [ -n "$stripped" ] \
    || fail "the row below the glyph must keep starfield cells after ghost stripping"
  _fm_composer_row_is_braille_furniture "$stripped" \
    || fail "the row below the glyph must be recognized as braille furniture"
  fm_composer_row_has_edge '  gpt-6-astra high fast · ~/Projects/purser · Launch Purser desk brief' \
    && fail "fixture drift: the footer must carry no structural edge, or the boundary rule is untested"

  # The verdicts: empty wherever styling can prove the placeholder ghost, on
  # both live samples, in both locales; unknown (never pending) on a plain
  # capture, exactly as the codex dim-hint row above.
  assert_screen "codex 0.154 idle on herdr" empty "$CAPS_STYLED" "$screen"
  assert_screen "codex 0.154 idle styled without identity" empty "$CAPS_STYLED_NOID" "$screen"
  assert_screen "codex 0.154 idle unstyled" unknown "$CAPS_PLAIN" "$plain"
  assert_screen "codex 0.154 idle (second sample) on herdr" empty "$CAPS_STYLED" "$screen2"
  assert_screen "codex 0.154 idle (second sample) unstyled" unknown "$CAPS_PLAIN" "$plain2"

  # DIVERGENCE: the same screen with every starfield cell replaced by a letter
  # is wrapped typed input and must stay pending, so the furniture verdict
  # above cannot come from anything but the braille rule.
  ascii_screen=$(printf '%s\n' "$screen" | LC_ALL=C sed 's/⢀/x/g; s/⠂/x/g; s/⠄/x/g; s/⠈/x/g; s/⡀/x/g; s/⠁/x/g; s/⠐/x/g; s/⠠/x/g')
  case "$ascii_screen" in *'⠂'*|*'⠁'*) fail "fixture drift: the divergence screen still carries braille" ;; esac
  assert_screen "starfield replaced by letters on herdr" pending "$CAPS_STYLED" "$ascii_screen"

  # NEGATIVES that keep the rule from over-stripping:
  # (i) a real message wrapped below the `›` row, footer beneath, stays pending.
  out=$'transcript line\n\n› please run the suite and then\ncontinue with the docs\n'"$footer"
  assert_screen "wrapped typed input above the codex footer on herdr" pending "$CAPS_STYLED" "$out"
  # (ii) braille mixed with typed text is typed text, on the glyph row and on
  # a wrapped row alike.
  assert_screen "braille mixed into the glyph row" pending "$CAPS_STYLED" $'transcript line\n\n› fix ⠂ the tests'
  assert_screen "braille mixed into a wrapped row" pending "$CAPS_STYLED" $'transcript line\n\n› please\nfix ⠂ the tests'
  # (iii) a typed row carrying a spaced middle dot is composer input.
  assert_screen "wrapped typed row with a middle dot on herdr" pending "$CAPS_STYLED" $'transcript line\n\n› deploy\nfix · tests before pushing'
  # (iv) the footer or a starfield row alone, with no bare glyph above, gains
  # no new verdict: still no container proof.
  assert_screen "codex footer alone on herdr" unknown "$CAPS_STYLED" $'transcript line\n\n'"$footer"
  assert_screen "starfield row alone on herdr" unknown "$CAPS_STYLED" $'transcript line\n\n'"$below"
  pass "matrix: codex 0.154's starfield rows are furniture; typed, mixed, and unanchored rows keep their verdicts"
}

test_matrix_pi_separated_needs_identity() {
  # Real idle pi: a blank row between two solid rules. The blank row alone is
  # exactly what the strict rule refuses; only structure PLUS a live
  # idle/done pi identity proves the composer.
  local screen typed pi_idle pi_working pi_blocked none
  screen=$'transcript\n────────────────────────\n\n────────────────────────\n footer'
  pi_idle=$(printf 'pi\tidle'); pi_working=$(printf 'pi\tworking'); none=$(printf 'zsh\t')
  pi_blocked=$(printf 'pi\tblocked')
  assert_screen "pi idle with identity" empty "$CAPS_STYLED" "$screen" "$pi_idle"
  assert_screen "pi idle styled without identity" unknown "$CAPS_STYLED_NOID" "$screen"
  # Identity-capable but unfetched: the adapter is asked to probe lazily.
  [ "$(fm_composer_classify_screen "$CAPS_STYLED" "$screen")" = need-identity ] \
    || fail "an identity-capable profile should request the lazy identity probe"
  # No identity capability: the shape is unprovable.
  assert_screen "pi pair without identity capability" unknown "$CAPS_PLAIN" "$screen"
  # A working pi cannot authorize injection into the blank region.
  assert_screen "working pi defers" unknown "$CAPS_STYLED" "$screen" "$pi_working"
  # A pi parked on an interactive prompt reports `blocked`: it is waiting on a
  # human keystroke, so the blank region is a menu's, not a free composer's.
  # Typing there answers the prompt and the text is discarded (issue #2797).
  assert_screen "blocked pi defers" unknown "$CAPS_STYLED" "$screen" "$pi_blocked"
  typed=$'────────────────────────\nfix the flaky test\n────────────────────────'
  assert_screen "pi typed" pending "$CAPS_STYLED" "$typed" "$pi_idle"
  typed=$'────────────────────────\n❯\n────────────────────────'
  assert_screen "pi lone-glyph draft with identity" pending "$CAPS_STYLED" "$typed" "$pi_idle"
  assert_screen "lone glyph without identity capability" empty "$CAPS_STYLED_NOID" "$typed"
  assert_screen "lone glyph on plain backend" empty "$CAPS_PLAIN" "$typed"
  assert_screen "lone glyph with non-pi identity" empty "$CAPS_STYLED" "$typed" "$none"
  pass "matrix: pi's separated composer needs identity + structure; the blank row alone never proves it"
}

test_matrix_pi_dollar_status_footer_is_empty() {
  # Pi's status row `$0.000 (sub) 5.4%/272k (auto)` at column 0 used to read
  # as a dead-shell prompt, so an idle separated composer classified unknown.
  # A counters-first footer never took that path. A real `$` or `$ ls` prompt,
  # and the same cost string typed between the separators, still refuse.
  local dollar typed dead_shell dead_cmd spaced footer_only inside wrap dollar_status
  local pi_idle pi_working none out
  pi_idle=$(printf 'pi\tidle'); pi_working=$(printf 'pi\tworking'); none=$(printf 'zsh\t')
  dollar_status=$'$0.000 (sub) 5.4%/272k (auto)'
  dollar=$'transcript\n────────────────────────\n\n────────────────────────\n'"$dollar_status"

  assert_screen "pi dollar-first status on herdr" empty "$CAPS_STYLED" "$dollar" "$pi_idle"

  [ "$(fm_composer_classify_screen "$CAPS_STYLED" "$dollar")" = need-identity ] \
    || fail "a dollar-first Pi footer must still request the lazy identity probe"
  assert_screen "dollar-first status without identity capability" unknown "$CAPS_PLAIN" "$dollar"
  assert_screen "working pi with dollar-first status defers" unknown \
    "$CAPS_STYLED" "$dollar" "$pi_working"
  assert_screen "non-pi identity with dollar-first status defers" unknown \
    "$CAPS_STYLED" "$dollar" "$none"

  typed=$'────────────────────────\nfix the flaky test\n────────────────────────\n'"$dollar_status"
  assert_screen "pi typed text above dollar-first status" pending \
    "$CAPS_STYLED" "$typed" "$pi_idle"
  inside=$'────────────────────────\n'"$dollar_status"$'\n────────────────────────'
  assert_screen "dollar-first string typed into the pi composer" pending \
    "$CAPS_STYLED" "$inside" "$pi_idle"

  dead_shell=$'transcript\n────────────────────────\n\n────────────────────────\n$'
  dead_cmd=$'transcript\n────────────────────────\n\n────────────────────────\n$ ls -la'
  spaced=$'transcript\n────────────────────────\n\n────────────────────────\n$ 0.000 (sub)'
  assert_screen "real dead shell below a pi pair" unknown "$CAPS_STYLED" "$dead_shell" "$pi_idle"
  assert_screen "dead-shell command below a pi pair" unknown "$CAPS_STYLED" "$dead_cmd" "$pi_idle"
  assert_screen "spaced dollar below a pi pair" unknown "$CAPS_STYLED" "$spaced" "$pi_idle"

  footer_only=$'transcript\n'"$dollar_status"
  assert_screen "dollar-first status with no pi pair" unknown \
    "$CAPS_STYLED" "$footer_only" "$pi_idle"

  wrap=$'❯\n$ ls -la'
  out=$(fm_composer_classify_screen "$CAPS_STYLED" "$wrap")
  [ "$out" = unknown ] \
    || fail "a real dead shell below a bare glyph must still invalidate cursorless selection, got '$out'"
  wrap=$'❯\n$ '
  out=$(fm_composer_classify_screen "$CAPS_STYLED" "$wrap")
  [ "$out" = unknown ] \
    || fail "a bare dollar prompt below a glyph must still invalidate cursorless selection, got '$out'"
  pass "matrix: a dollar-first pi status footer reads empty; dead shells still refuse"
}

test_matrix_agy_separated_needs_identity() {
  # Real agy 1.5.30 (captured live): `─` rule, `>` row with a palette-8
  # placeholder, `─` rule, `? for shortcuts` status row. Herdr re-serializes the
  # placeholder colour as 38;5;8; a raw terminal capture renders it as SGR 90.
  # The `>` is a shell glyph, so only a live agy identity proves the shape.
  local rule herdr_rule placeholder status herdr_status idle_herdr idle_sgr
  local typed_herdr after_turn dead_shell plain_idle plain_typed
  local blank_pair foreign_row agy_idle agy_done agy_working agy_blocked pi_idle
  rule='────────────────────────'
  herdr_rule="${ESC}[0m${ESC}[38;5;8m${rule}${ESC}[0m"
  placeholder='Auto mode: edits & safe commands auto-approved (shift+tab to cycle)'
  herdr_status="${ESC}[0m${ESC}[38;5;8m? for shortcuts   ${ESC}[0m${ESC}[38;5;3mauto${ESC}[0m${ESC}[2m · Gemini 4 Neon · high${ESC}[0m"
  status="${ESC}[90m? for shortcuts${ESC}[39m   ${ESC}[33mauto${ESC}[2m${ESC}[39m · Gemini 4 Neon · high"
  idle_herdr="transcript"$'\n'"$herdr_rule"$'\n'"${ESC}[0m${ESC}[38;5;12m>${ESC}[0m ${ESC}[0m${ESC}[38;5;8m${placeholder}${ESC}[0m"$'\n'"$herdr_rule"$'\n'"$herdr_status"
  idle_sgr="transcript"$'\n'"$rule"$'\n'"${ESC}[94m>${ESC}[39m ${ESC}[90m${placeholder}${ESC}[39m"$'\n'"$rule"$'\n'"$status"
  typed_herdr="transcript"$'\n'"$herdr_rule"$'\n'"${ESC}[0m${ESC}[38;5;12m>${ESC}[0m hello draft"$'\n'"$herdr_rule"$'\n'"$herdr_status"
  after_turn="transcript"$'\n'"$rule"$'\n'"${ESC}[94m>${ESC}[39m"$'\n'"$rule"$'\n'"$status"
  dead_shell="transcript"$'\n'"$rule"$'\n'"${ESC}[94m>${ESC}[39m"$'\n'"$rule"$'\n'"? for shortcuts"$'\n'"user@host:~\$ "
  agy_idle=$(printf 'agy\tidle'); agy_done=$(printf 'agy\tdone'); agy_working=$(printf 'agy\tworking')
  agy_blocked=$(printf 'agy\tblocked'); pi_idle=$(printf 'pi\tidle')

  # The divergence the empty verdicts rest on: the placeholder is real text in
  # the plain row, and only its palette-8 styling marks it as ghost text.
  [ -n "$(printf '%s\n' "${ESC}[38;5;8m${placeholder}${ESC}[0m" | fm_composer_strip_ansi)" ] \
    || fail "the agy placeholder must be visible in the plain row"
  [ -z "$(printf '%s\n' "${ESC}[38;5;8m${placeholder}${ESC}[0m" | fm_composer_strip_ghost)" ] \
    || fail "the Herdr-serialized agy placeholder must strip as ghost text"
  [ -z "$(printf '%s\n' "${ESC}[90m${placeholder}${ESC}[39m" | fm_composer_strip_ghost)" ] \
    || fail "the SGR 90 agy placeholder must strip as ghost text"

  # Idle agy with its placeholder: empty on Herdr.
  assert_screen "agy idle placeholder on herdr" empty "$CAPS_STYLED" "$idle_herdr" "$agy_idle"
  assert_screen "agy done placeholder on herdr" empty "$CAPS_STYLED" "$idle_herdr" "$agy_done"
  assert_screen "agy idle placeholder with SGR 90 cursorless" empty "$CAPS_STYLED" "$idle_sgr" "$agy_idle"
  [ "$(fm_composer_classify_screen "$CAPS_STYLED" "$idle_herdr")" = need-identity ] \
    || fail "an agy separated composer must request the lazy identity probe"

  # Real typed text refuses /quit and injection in every live state.
  assert_screen "agy typed draft on herdr" pending "$CAPS_STYLED" "$typed_herdr" "$agy_idle"
  assert_screen "agy typed draft while working" pending "$CAPS_STYLED" "$typed_herdr" "$agy_working"

  # A working or blocked agy never proves an empty composer.
  assert_screen "working agy defers" unknown "$CAPS_STYLED" "$after_turn" "$agy_working"
  assert_screen "blocked agy defers" unknown "$CAPS_STYLED" "$idle_herdr" "$agy_blocked"

  # Dead-shell invariant: without a live agy identity the same `>` between
  # rules stays unknown, whatever else the backend can see.
  assert_screen "agy shape with absent identity" unknown "$CAPS_STYLED" "$idle_herdr" probe-absent
  assert_screen "agy shape without identity capability" unknown "$CAPS_STYLED_NOID" "$idle_herdr"
  assert_screen "agy shape on a plain backend" unknown "$CAPS_PLAIN" "$after_turn"
  assert_screen "dead shell left under stale agy rules" unknown "$CAPS_STYLED" "$dead_shell" "$agy_idle"
  # On exit the shell prompt replaces agy's status row (live agy 1.5.30).
  dead_shell="transcript"$'\n'"$rule"$'\n'"${ESC}[94m>${ESC}[39m"$'\n'"$rule"$'\n'"${ESC}[32muser@host${ESC}[39m:~\$"
  assert_screen "shell prompt in place of agy's status row" unknown "$CAPS_STYLED" "$dead_shell" "$agy_idle"
  # A pi identity never borrows agy's reader: pi reads the `>` row as input.
  assert_screen "agy shape under a pi identity" pending "$CAPS_STYLED" "$idle_herdr" "$pi_idle"

  # Without a `>` row inside the pair there is no positive agy proof.
  blank_pair=$'transcript\n'"$rule"$'\n\n'"$rule"$'\n? for shortcuts'
  foreign_row=$'transcript\n'"$rule"$'\nsome transcript line\n'"$rule"$'\n? for shortcuts'
  assert_screen "agy identity over a blank pair" unknown "$CAPS_STYLED" "$blank_pair" "$agy_idle"
  assert_screen "agy identity over a non-prompt row" unknown "$CAPS_STYLED" "$foreign_row" "$agy_idle"

  # Unstyled reads: trailing text may be the placeholder, so it is unknown,
  # never a false empty or a false pending; a bare `>` is still provable.
  plain_idle=$(printf '%s\n' "$idle_herdr" | fm_composer_strip_ansi)
  plain_typed=$(printf '%s\n' "$typed_herdr" | fm_composer_strip_ansi)
  assert_screen "unstyled agy placeholder" unknown $'styled=0\nidentity=1' "$plain_idle" "$agy_idle"
  assert_screen "unstyled agy typed text" unknown $'styled=0\nidentity=1' "$plain_typed" "$agy_idle"
  assert_screen "unstyled agy bare prompt" empty $'styled=0\nidentity=1' \
    "$(printf '%s\n' "$after_turn" | fm_composer_strip_ansi)" "$agy_idle"
  pass "matrix: agy's separated composer needs identity + structure; a bare dead-shell \`>\` never proves it"
}

test_matrix_agy_labelled_rule_and_hint_footer() {
  # Real agy 1.5.32 (captured live): the closing rule carries a right-aligned
  # context label (`──── ctx 3% ──`), and after an Escape a transient hint row
  # sits above the `? for shortcuts` status row.
  local rule open close solid hint status agy_idle agy_done agy_working pi_idle
  local idle typed old_hint short_close tail_label shell_below dialog_below
  local activity_below two_hints invalid_close draft solid_draft copied_opener plain out
  local printed_capture after_scroll typed_status typed_without_hint
  rule='────────────────────────'
  open="${ESC}[38;5;64m────────────${ESC}[38;5;98m────────────"
  close="${ESC}[38;5;64m──────────────${ESC}[38;5;109m ctx ${ESC}[38;5;111m3%${ESC}[38;5;109m ${ESC}[38;5;98m──"
  solid="${ESC}[38;5;64m${rule}"
  hint="${ESC}[38;5;109m  press esc again to browse or rewind${ESC}[39m"
  status="${ESC}[38;5;109m? for shortcuts${ESC}[39m      ${ESC}[38;5;214mauto${ESC}[38;5;109m · Claude Opus 5.5 · medium · ▄ 49%(26m)"
  agy_idle=$(printf 'agy\tidle'); agy_done=$(printf 'agy\tdone')
  agy_working=$(printf 'agy\tworking'); pi_idle=$(printf 'pi\tidle')
  idle="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"$hint"$'\n'"$status"
  typed="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m typed draft"$'\n'"$close"$'\n'"$hint"$'\n'"$status"

  # The production shape: empty only behind a live idle/done agy identity.
  assert_screen "labelled agy rule with hint footer, idle" empty "$CAPS_STYLED" "$idle" "$agy_idle"
  assert_screen "labelled agy rule with hint footer, done" empty "$CAPS_STYLED" "$idle" "$agy_done"
  assert_screen "labelled agy rule without hint" empty "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"$status" "$agy_idle"
  [ "$(fm_composer_classify_screen "$CAPS_STYLED" "$idle")" = need-identity ] \
    || fail "a labelled agy composer must request the lazy identity probe"
  assert_screen "labelled agy rule while working" unknown "$CAPS_STYLED" "$idle" "$agy_working"
  assert_screen "labelled agy rule with absent identity" unknown "$CAPS_STYLED" "$idle" probe-absent
  assert_screen "labelled agy rule without identity capability" unknown "$CAPS_STYLED_NOID" "$idle"
  assert_screen "labelled agy rule on a plain backend" unknown "$CAPS_PLAIN" \
    "$(printf '%s\n' "$idle" | fm_composer_strip_ansi)"
  # A labelled close is agy furniture: a pi identity never accepts it.
  assert_screen "labelled rule under a pi identity" unknown "$CAPS_STYLED" "$idle" "$pi_idle"

  # The older solid layout still reads empty with one status row.
  assert_screen "solid agy rule with one status row" empty "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$solid"$'\n'"$status" "$agy_idle"
  old_hint="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$solid"$'\n'"$hint"$'\n'"$status"
  assert_screen "solid agy rule with hint footer" unknown "$CAPS_STYLED" "$old_hint" "$agy_idle"

  # Typed input stays pending when styled and unknown when unstyled.
  assert_screen "typed draft over a labelled rule" pending "$CAPS_STYLED" "$typed" "$agy_idle"
  assert_screen "typed draft over a labelled rule while working" pending "$CAPS_STYLED" "$typed" "$agy_working"
  typed_status='        auto · Gemini 4 Neon · high · ▁ 1%(1d)'
  typed_without_hint=${typed%$'\n'*}
  typed_without_hint=${typed_without_hint%$'\n'*}
  assert_screen "typed agy draft with only the right-hand status" pending "$CAPS_STYLED" \
    "$typed_without_hint"$'\n'"$typed_status" "$agy_idle"
  assert_screen "typed agy draft with credits in the right-hand status" pending "$CAPS_STYLED" \
    "$typed_without_hint"$'\n'"$typed_status · AI: 489 (/credits to add more)" "$agy_idle"
  assert_screen "a right-hand status alone cannot prove an empty composer" unknown "$CAPS_STYLED" \
    "$open"$'\n>\n'"$close"$'\n'"$typed_status" "$agy_idle"
  assert_screen "the right-hand status cannot follow the hint" unknown "$CAPS_STYLED" \
    "${typed%$'\n'*}"$'\n'"$typed_status" "$agy_idle"
  assert_screen "a dialog in place of the typed status" unknown "$CAPS_STYLED" \
    "$typed_without_hint"$'\nDo you want to allow this command?' "$agy_idle"
  assert_screen "a shell prompt in place of the typed status" unknown "$CAPS_STYLED" \
    "$typed_without_hint"$'\nuser@host:~$' "$agy_idle"
  plain=$(printf '%s\n' "$typed" | fm_composer_strip_ansi)
  assert_screen "unstyled typed draft over a labelled rule" unknown $'styled=0\nidentity=1' "$plain" "$agy_idle"
  assert_screen "unstyled bare prompt over a labelled rule" empty $'styled=0\nidentity=1' \
    "$(printf '%s\n' "$idle" | fm_composer_strip_ansi)" "$agy_idle"
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$typed") \
    || fail "content extraction must select the labelled agy composer"
  [ "$out" = 'typed draft' ] || fail "labelled agy extraction expected 'typed draft', got '$out'"

  draft="$open"$'\n>\n────────────── ctx 3% ──\nkeep this row\n'"$close"$'\n'"$hint"$'\n'"$status"
  solid_draft="$open"$'\n>\n────────────── ctx 3% ──\nkeep this row\n'"$solid"$'\n'"$status"
  assert_screen "agy draft containing a meter before its meter close" pending "$CAPS_STYLED" "$draft" "$agy_idle"
  assert_screen "agy draft containing a meter before its solid close" pending "$CAPS_STYLED" "$solid_draft" "$agy_idle"
  assert_screen "pi blockquote containing a meter before its solid close" pending "$CAPS_STYLED" "$solid_draft" "$pi_idle"
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$draft") \
    || fail "styled extraction must select the full agy draft containing a meter"
  [ "$out" = '────────────── ctx 3% ── keep this row' ] || fail "styled extraction truncated the agy draft, got '$out'"
  plain=$(printf '%s\n' "$draft" | fm_composer_strip_ansi)
  out=$(LC_ALL=C fm_composer_extract_selected_content "$CAPS_PLAIN" "$plain") \
    || fail "plain extraction must select the full agy draft containing a meter"
  [ "$out" = '────────────── ctx 3% ── keep this row' ] || fail "plain extraction truncated the agy draft, got '$out'"

  for copied_opener in \
    "$open"$'\n> inspect this capture\n'"$solid"$'\n>\n'"$close"$'\n'"$hint"$'\n'"$status" \
    "$open"$'\n> inspect this capture\n────────\n'"$solid"$'\n>\n'"$close"$'\n'"$status"; do
    assert_screen "copied solid rule and bare prompt mask a draft" unknown "$CAPS_STYLED" "$copied_opener" "$agy_idle"
    if fm_composer_extract_selected_content "$CAPS_STYLED" "$copied_opener" >/dev/null; then
      fail "extraction accepted the ambiguous agy opener"
    fi
    plain=$(printf '%s\n' "$copied_opener" | fm_composer_strip_ansi)
    assert_screen "copied solid rule and bare prompt on a plain capture" unknown $'styled=0\nidentity=1' "$plain" "$agy_idle"
    if fm_composer_extract_selected_content "$CAPS_PLAIN" "$plain" >/dev/null; then
      fail "plain extraction accepted the ambiguous agy opener"
    fi
  done
  assert_screen "different-width transcript rule before an idle agy composer" empty "$CAPS_STYLED" \
    $'────────\n> transcript\n'"$idle" "$agy_idle"
  printed_capture=$(printf '%s\n' "${idle#*$'\n'}" | fm_composer_strip_ansi)
  after_scroll=$'Capture review complete.\n'"${idle#*$'\n'}"
  assert_screen "same-width composer printed above an idle agy composer" unknown "$CAPS_STYLED" \
    "$printed_capture"$'\n'"$after_scroll" "$agy_idle"
  assert_screen "idle agy composer after the printed copy scrolls away" empty "$CAPS_STYLED" "$after_scroll" "$agy_idle"

  # The label must sit inside a rule of the opening rule's width, ending in a dash.
  short_close="${ESC}[38;5;64m──────────${ESC}[38;5;109m ctx 3% ${ESC}[38;5;98m──"
  tail_label="${ESC}[38;5;64m────────────────${ESC}[38;5;109m ctx 3% "
  assert_screen "labelled rule narrower than its opener" unknown "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$short_close"$'\n'"$status" "$agy_idle"
  assert_screen "label replacing the rule's tail" unknown "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$tail_label"$'\n'"$status" "$agy_idle"
  for invalid_close in '────────────── draft! ──' '────────────── ctx x% ──'; do
    assert_screen "invalid meter on a width-matched close: $invalid_close" unknown "$CAPS_STYLED" \
      "$open"$'\n>\n'"$invalid_close"$'\n'"$status" "$agy_idle"
  done
  # Without a `>` row the labelled rule proves no agy pair.
  assert_screen "labelled rule over a non-prompt row" unknown "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"some transcript line"$'\n'"$close"$'\n'"$status" "$agy_idle"

  # Anything but the declared hint above the status row refuses.
  shell_below="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"$hint"$'\n'"user@host:~\$"
  dialog_below="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"Do you want to allow this command?"$'\n'"$status"
  activity_below="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"Working on request..."$'\n'"$status"
  two_hints="transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"$hint"$'\n'"$hint"$'\n'"$status"
  assert_screen "shell prompt below the labelled rule" unknown "$CAPS_STYLED" "$shell_below" "$agy_idle"
  assert_screen "shell prompt in place of the status row" unknown "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$close"$'\n'"user@host:~\$ " "$agy_idle"
  assert_screen "dialog row above the status row" unknown "$CAPS_STYLED" "$dialog_below" "$agy_idle"
  assert_screen "dialog row after the hint in place of the status row" unknown "$CAPS_STYLED" \
    "${idle%$'\n'*}"$'\nDo you want to allow this command?' "$agy_idle"
  assert_screen "dialog row in place of the only meter footer row" unknown "$CAPS_STYLED" \
    "$open"$'\n>\n'"$close"$'\nDo you want to allow this command?' "$agy_idle"
  assert_screen "activity row above the status row" unknown "$CAPS_STYLED" "$activity_below" "$agy_idle"
  assert_screen "a third footer row" unknown "$CAPS_STYLED" "$two_hints" "$agy_idle"
  assert_screen "dialog row below the solid rule" unknown "$CAPS_STYLED" \
    "transcript"$'\n'"$open"$'\n'"${ESC}[38;5;111m>${ESC}[39m"$'\n'"$solid"$'\n'"Do you want to allow this command?"$'\n'"$status" "$agy_idle"
  pass "matrix: agy's labelled closing rule and hint footer read empty only behind a live idle agy"
}

test_agy_separated_content_extraction() {
  local rule caps prompt body screen out want
  rule='────────────────────────'
  for caps in "$CAPS_STYLED" styled=0; do
    for prompt in '>' "${ESC}[94m>${ESC}[39m" "${ESC}[0m${ESC}[38;5;12m>${ESC}[0m"; do
      for body in \
        ': Firstmate instruction waiting: read the inbox' \
        $': Firstmate instruction waiting:\nread the inbox' \
        $'\n: Firstmate instruction waiting:\nread the inbox' \
        $'> preserve the typed leading angle\n> preserve the wrapped angle'; do
        screen=$'transcript\n'"$rule"$'\n \n'"$prompt $body"$'\n'"$rule"$'\n? for shortcuts'
        case "$body" in
          '>'*) want='> preserve the typed leading angle > preserve the wrapped angle' ;;
          *) want=': Firstmate instruction waiting: read the inbox' ;;
        esac
        out=$(fm_composer_extract_selected_content "$caps" "$screen") \
          || fail "agy content extraction must select the separated composer"
        [ "$out" = "$want" ] \
          || fail "agy content extraction expected '$want', got '$out'"
        out=$(LC_ALL=C fm_composer_extract_selected_content "$caps" "$screen") \
          || fail "agy content extraction must select the separated composer under LC_ALL=C"
        [ "$out" = "$want" ] \
          || fail "agy content extraction under LC_ALL=C expected '$want', got '$out'"
      done
    done
    screen=$'transcript\n'"$rule"$'\nfirst typed row\n> keep this wrapped angle\n'"$rule"$'\n? for shortcuts'
    out=$(fm_composer_extract_selected_content "$caps" "$screen")
    [ "$out" = 'first typed row > keep this wrapped angle' ] \
      || fail "a non-agy separated shape must retain its content, got '$out'"
  done
  screen=$'transcript\n'"$rule"$'\n'"${ESC}[90mfirst typed row${ESC}[39m"$'\n> keep this wrapped angle\n'"$rule"$'\n? for shortcuts'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED" "$screen")
  [ "$out" = '> keep this wrapped angle' ] \
    || fail "ghost stripping must not move the separated prompt to a later row, got '$out'"
  pass "agy separated extraction removes only its first nonblank row's prompt, including wrapped drafts"
}

test_matrix_claude_titled_top_rule() {
  # A named Claude Code session draws its title into the composer's TOP rule
  # (issues #5601 and #5558; observed on herdr as
  # `─── Firstmate operational input 1790546042 ─`). The strict separator
  # predicate rejects that row, so the pair never opened, the closing rule
  # read as a lower unmatched separator, and a visibly empty composer read
  # `unknown` on every cursorless backend, refusing steers, exit, and relaunch.
  local rule title top bottom footer screen ansi typed claude_idle
  local scrollback short nonascii flush blank
  claude_idle=$(printf 'claude\tidle')
  rule='────────────────────────────────────────────────────────────'
  title=' Firstmate operational input 1790546042 '
  top="${rule}───${title}─"
  bottom="${rule}────────────────────────────────────────────"
  footer='  ⏵⏵ bypass permissions on (shift+tab to cycle)'
  screen="recap: earlier work"$'\n'"$top"$'\n❯'"$NBSP"$'\n'"$bottom"$'\n'"$footer"
  ansi="${ESC}[38;2;128;130;131mrecap: earlier work${ESC}[0m"$'\n'
  ansi+="${ESC}[0m${ESC}[38;2;121;129;134m${rule}─── ${ESC}[38;2;177;185;249m${title# }${ESC}[38;2;121;129;134m─${ESC}[0m"$'\n'
  ansi+="${ESC}[0m${ESC}[38;2;128;130;131m❯${NBSP}${ESC}[0m"$'\n'
  ansi+="${ESC}[0m${ESC}[38;2;121;129;134m${bottom}${ESC}[0m"$'\n'"$footer"
  assert_screen "titled claude idle on herdr" empty "$CAPS_STYLED" "$screen" "$claude_idle"
  assert_screen "titled claude idle on herdr (ansi)" empty "$CAPS_STYLED" "$ansi" "$claude_idle"
  assert_screen "titled claude idle styled without identity" empty "$CAPS_STYLED_NOID" "$ansi"
  assert_screen "titled claude idle unstyled" empty "$CAPS_PLAIN" "$screen"
  typed="$top"$'\n❯ fix the login bug\n'"$bottom"$'\n'"$footer"
  assert_screen "titled claude typed on herdr" pending "$CAPS_STYLED" "$typed" "$claude_idle"
  assert_screen "titled claude typed styled without identity" pending "$CAPS_STYLED_NOID" "$typed"
  assert_screen "titled claude typed on plain backends" unknown "$CAPS_PLAIN" "$typed"
  # The staleness rule still holds: a titled sandwich stranded in scrollback,
  # with transcript rows between it and a lower unmatched rule, stays unknown.
  scrollback="$top"$'\n❯'"$NBSP"$'\n'"$bottom"$'\nlater transcript output\n'"$bottom"$'\nmore output'
  assert_screen "titled sandwich in scrollback" unknown "$CAPS_STYLED_NOID" "$scrollback"
  # Width is proven, not assumed: a titled rule narrower than its closing rule
  # is not that composer's top edge.
  short="${rule}${title}─"$'\n❯'"$NBSP"$'\n'"$bottom"
  assert_screen "mismatched titled rule width" unknown "$CAPS_STYLED_NOID" "$short"
  # A non-ASCII title leaves residue and refuses rather than guessing width.
  nonascii="${rule}─── ✳ Firstmate operational input 179054604 ─"$'\n❯'"$NBSP"$'\n'"$bottom"
  assert_screen "non-ASCII titled rule" unknown "$CAPS_STYLED_NOID" "$nonascii"
  # The rule must open with the strict separator's dash run.
  flush=" Firstmate operational input 1790546042 ${rule}────"$'\n❯'"$NBSP"$'\n'"$bottom"
  assert_screen "title flush at the rule's start" unknown "$CAPS_STYLED_NOID" "$flush"
  # The strict blank-row posture is untouched: no glyph row, no proof.
  blank="$top"$'\n\n'"$bottom"
  assert_screen "titled rule over a blank row" unknown "$CAPS_STYLED_NOID" "$blank"
  # The untitled pair keeps its verdict alongside the new shape.
  assert_screen "untitled claude idle on herdr" empty "$CAPS_STYLED" \
    "$bottom"$'\n❯'"$NBSP"$'\n'"$bottom"$'\n'"$footer" "$claude_idle"
  pass "matrix: claude's titled top rule proves an idle composer empty and a draft pending (#5601, #5558)"
}

test_matrix_claude_reset_prefixed_glyph() {
  # A claude prompt row whose glyph follows a bare SGR reset: `ESC[m` `❯` U+00A0.
  local screen plain
  screen=$'pane transcript\n'"${ESC}[m❯${NBSP}"
  plain=$'pane transcript\n❯'"$NBSP"
  assert_screen "reset-prefixed claude glyph on herdr" empty "$CAPS_STYLED" "$screen"
  assert_screen "reset-prefixed claude glyph styled without identity" empty "$CAPS_STYLED_NOID" "$screen"
  assert_screen "reset-prefixed claude glyph unstyled" empty "$CAPS_PLAIN" "$plain"
  pass "matrix: a reset-prefixed claude prompt glyph reads empty in both locales"
}

test_strict_blank_row_divergence() {
  # THE STRICT POSTURE PIN (captain decision blank-row-injection-posture,
  # 2026-08-09): a blank or otherwise unidentified input row with no positive
  # container proof is `unknown`. Each case below read `empty` (or `pending`)
  # under the replaced permissive rule; if any of them drifts back, the
  # permissive posture has silently returned and away-mode injection would
  # again type escalations into unproven panes.
  local out
  out=$(fm_composer_classify_screen "$CAPS_STYLED" $'some output\nmore output\n')
  [ "$out" = unknown ] || fail "a blank unidentified row must be unknown (was permissive empty), got '$out'"
  # A dead shell's prompt row.
  out=$(fm_composer_classify_screen "$CAPS_STYLED" $'output\n$ ')
  [ "$out" = unknown ] || fail "a dead-shell prompt row must be unknown, got '$out'"
  # A bare busy-footer row is not a composer container.
  out=$(fm_composer_classify_screen "$CAPS_STYLED" $'Working...')
  [ "$out" = unknown ] || fail "a bare busy-footer row must be unknown (was permissive empty), got '$out'"
  # An unidentified free-text row carries no container proof either.
  out=$(fm_composer_classify_screen "$CAPS_STYLED" $'output\nhuman draft text')
  [ "$out" = unknown ] || fail "an unidentified text row must be unknown under strict, got '$out'"
  # A blank screen.
  out=$(fm_composer_classify_screen "$CAPS_PLAIN" $'\n\n')
  [ "$out" = unknown ] || fail "a blank screen must be unknown, got '$out'"
  pass "strict posture: blank and unidentified rows are unknown, never injectable empty"
}


test_contiguous_transcript_reanchors_on_live_prompt() {
  local screen
  screen=$'❯ hi\nHello!\n❯'
  assert_screen "contiguous transcript live prompt on cursorless styled backend" empty "$CAPS_STYLED_NOID" "$screen"
  assert_screen "contiguous transcript live prompt on cursorless plain backend" empty "$CAPS_PLAIN" "$screen"
  pass "fm_composer_classify_screen: a row-leading agent glyph reanchors the live composer"
}

test_lower_dead_shell_invalidates_cursorless_candidate() {
  local stale live
  stale=$'old transcript\n❯\nprocess exited\n$'
  assert_screen "stale composer above dead shell on herdr" unknown "$CAPS_STYLED" "$stale"
  assert_screen "stale composer above dead shell styled without identity" unknown "$CAPS_STYLED_NOID" "$stale"
  assert_screen "stale composer above dead shell unstyled" unknown "$CAPS_PLAIN" "$stale"

  live=$'transcript shell snippet\n$ echo old output\nmore transcript\n❯'
  assert_screen "shell transcript above live composer on herdr" empty "$CAPS_STYLED" "$live"
  assert_screen "shell transcript above live composer styled without identity" empty "$CAPS_STYLED_NOID" "$live"
  assert_screen "shell transcript above live composer unstyled" empty "$CAPS_PLAIN" "$live"
  pass "fm_composer_classify_screen: a lower dead shell invalidates stale composers"
}

test_cursorless_bare_wrap_region_classifies() {
  local activity status bounded ghost out
  activity=$'❯\nWorking on request...'
  assert_screen "cursorless activity below bare row on herdr" pending "$CAPS_STYLED" "$activity"
  assert_screen "cursorless activity below bare row styled without identity" pending "$CAPS_STYLED_NOID" "$activity"
  assert_screen "cursorless activity below bare row unstyled" unknown "$CAPS_PLAIN" "$activity"

  status=$'›\n\ncodex status line'
  assert_screen "blank-separated codex status on herdr" empty "$CAPS_STYLED" "$status"
  assert_screen "blank-separated codex status styled without identity" empty "$CAPS_STYLED_NOID" "$status"
  assert_screen "blank-separated codex status unstyled" empty "$CAPS_PLAIN" "$status"

  bounded=$'────────────────────────\n❯\n────────────────────────\nClaude 4.1'
  assert_screen "rule-bounded claude footer on herdr" empty "$CAPS_STYLED" "$bounded" probe-absent
  assert_screen "rule-bounded claude footer styled without identity" empty "$CAPS_STYLED_NOID" "$bounded"
  assert_screen "rule-bounded claude footer unstyled" empty "$CAPS_PLAIN" "$bounded"

  ghost=$'❯ '"${ESC}[2ma long rotating suggestion that${ESC}[0m"$'\n'"${ESC}[2mwraps onto the next line${ESC}[0m"
  out=$(fm_composer_classify_screen "$CAPS_STYLED" "$ghost")
  [ "$out" = empty ] || fail "cursorless ghost wrap on herdr should be empty, got '$out'"
  out=$(fm_composer_classify_screen "$CAPS_STYLED_NOID" "$ghost")
  [ "$out" = empty ] || fail "cursorless ghost wrap styled without identity should be empty, got '$out'"
  pass "fm_composer_classify_screen: cursorless bare wrap regions participate in verdicts"
}

test_cursorless_container_rejects_contiguous_lower_activity() {
  local box titled_box plain_box
  box=$'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\nWorking on request...'
  assert_screen "stale box above activity on herdr" unknown "$CAPS_STYLED" "$box"
  assert_screen "stale box above activity styled without identity" unknown "$CAPS_STYLED_NOID" "$box"
  assert_screen "stale box above activity unstyled" unknown "$CAPS_PLAIN" "$box"

  titled_box=$'╭────────────────────────╮\n│ ❯                      │\n╰─────── Status ─────────╯\n\nFooter status'
  plain_box=$'╭────────────────────────╮\n│ >                      │\n╰────────────────────────╯\n\nFooter status'
  assert_screen "blank-separated titled-box footer" empty "$CAPS_STYLED_NOID" "$titled_box"
  assert_screen "blank-separated plain-box footer" empty "$CAPS_PLAIN" "$plain_box"
  pass "fm_composer_classify_screen: cursorless containers reject only contiguous unclaimed activity"
}

test_bottom_most_candidate_wins() {
  # The one ranking rule: the live composer is bottom-anchored, so a stale
  # decorative box (codex's startup banner) can never outrank the real row
  # below it.
  local screen out
  screen=$'╭────────────────────────╮\n│ permissions: YOLO mode │\n╰────────────────────────╯\n❯'"$NBSP"
  assert_screen "banner above live claude row" empty "$CAPS_PLAIN" "$screen"
  out=$(fm_composer_classify_screen "$CAPS_PLAIN" $'╭────────────────────────╮\n│ permissions: YOLO mode │\n╰────────────────────────╯\n› Use /skills to list available skills')
  [ "$out" != pending ] || fail "a stale banner must never classify as pending composer text"
  screen=$'❯ old draft\n\n❯'
  assert_screen "blank-separated newer bare composer" empty "$CAPS_STYLED_NOID" "$screen"
  pass "fm_composer_classify_screen: the bottom-most candidate wins; stale banners cannot"
}

test_incomplete_lower_box_invalidates_stale_candidate() {
  local screen out
  screen=$'╭────────────────────────╮\n│ ❯                      │\n╰────────────────────────╯\nstartup complete\n╭────────────────────────╮\n│ ❯ clipped live draft  '
  out=$(fm_composer_classify_screen "$CAPS_PLAIN" "$screen")
  [ "$out" = unknown ] \
    || fail "an incomplete lower box must invalidate an earlier empty box, got '$out'"
  pass "fm_composer_classify_screen: incomplete lower structure invalidates stale boxes"
}

test_titled_bottom_requires_matching_width() {
  local screen out
  screen=$'╭────────────────────────╮\n│ ❯                      │\n╰─ Grok ─╯'
  out=$(fm_composer_classify_screen "$CAPS_STYLED" "$screen")
  [ "$out" = unknown ] \
    || fail "a short titled bottom must not prove an empty box, got '$out'"
  pass "fm_composer_classify_screen: titled bottoms retain full box geometry"
}


test_selected_content_is_composer_scoped_and_wrap_normalized() {
  local screen out
  screen=$'hello captain in transcript\n╭────────────────────╮\n│ unrelated          │\n│ draft               │\n╰────────────────────╯'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'unrelated draft' ] \
    || fail "box extraction should contain only normalized selected composer rows, got '$out'"
  screen=$'╭────────────────────╮\n│ ❯ '"${ESC}[2mType a message...${ESC}[0m"$'│\n╰────────────────────╯'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ -z "$out" ] \
    || fail "ghost agent-prompt placeholders should be excluded from extracted user content, got '$out'"
  screen=$'╭────────────────────╮\n│ > '"${ESC}[2mType a message...${ESC}[0m"$'│\n╰────────────────────╯'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ -z "$out" ] \
    || fail "ghost shell-prompt placeholders should be excluded from boxed user content, got '$out'"
  screen=$'╭────────────────────╮\n│ ❯ Type a message...│\n╰────────────────────╯'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'Type a message...' ] \
    || fail "surviving placeholder-like input should remain extracted user content, got '$out'"
  screen=$'❯ a legitimately long steer that\nwraps across the next bare row\n\ntranscript below the break'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'a legitimately long steer that wraps across the next bare row' ] \
    || fail "bare extraction should include only its contiguous wrap region, got '$out'"
  screen=$'❯ wrapped user content\ncontinuation preserves a mid-row ❯ glyph'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'wrapped user content continuation preserves a mid-row ❯ glyph' ] \
    || fail "bare extraction should preserve mid-row agent glyph bytes, got '$out'"
  screen=$'❯ stale composer\n$ live shell'
  if out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen"); then
    fail "a lower live shell must invalidate composer extraction, got '$out'"
  fi
  screen=$'╭──────────────────────────────╮\n│ > wrapped user content       │\n│ ❯ preserves its leading glyph│\n╰──────────────────────────────╯'
  out=$(fm_composer_extract_selected_content "$CAPS_STYLED_NOID" "$screen")
  [ "$out" = 'wrapped user content ❯ preserves its leading glyph' ] \
    || fail "box extraction should strip only its actual prompt-row glyph, got '$out'"
  pass "fm_composer_extract_selected_content: scopes user content and excludes furniture"
}

test_bare_shell_glyphs_are_unknown
test_stripped_unbordered_content_uses_plain_content
test_bare_shell_prompt_with_command_is_not_empty
test_bordered_shell_glyph_is_empty
test_agent_glyphs_are_empty_bordered_and_bare
test_empty_content_is_empty
test_idle_placeholder_is_empty
test_idle_placeholder_case_mode_is_explicit
test_real_text_is_pending
test_matrix_claude_bare_nbsp_row
test_matrix_claude_arrow_statusline_footer
test_composer_footer_demotion_needs_a_proven_pair
test_composer_footer_zone_is_shape_independent
test_composer_footer_zone_refuses_rather_than_allows
test_matrix_codex_dim_hint_row
test_matrix_herdr_halfblock_rule_bounds_bare_wrap
test_matrix_omp_status_row_bounds_bare_composer
test_matrix_omp_idle_followup_suggestion
test_matrix_omp_thinking_effort_hint
test_matrix_codex_idle_starfield_furniture
test_matrix_pi_separated_needs_identity
test_matrix_pi_dollar_status_footer_is_empty
test_matrix_agy_separated_needs_identity
test_matrix_agy_labelled_rule_and_hint_footer
test_agy_separated_content_extraction
test_matrix_claude_titled_top_rule
test_matrix_claude_reset_prefixed_glyph
test_strict_blank_row_divergence
test_contiguous_transcript_reanchors_on_live_prompt
test_lower_dead_shell_invalidates_cursorless_candidate
test_cursorless_bare_wrap_region_classifies
test_cursorless_container_rejects_contiguous_lower_activity
test_bottom_most_candidate_wins
test_incomplete_lower_box_invalidates_stale_candidate
test_titled_bottom_requires_matching_width
test_selected_content_is_composer_scoped_and_wrap_normalized

test_queued_enter_verdict_busy_pending_is_empty() {
  local out
  out=$(fm_composer_queued_enter_verdict pending busy)
  [ "$out" = empty ] || fail "busy + proven pending must be queued delivery (empty), got '$out'"
  pass "fm_composer_queued_enter_verdict: pending + busy returns empty (queued Enter)"
}

test_queued_enter_verdict_idle_pending_stays_pending() {
  local out
  out=$(fm_composer_queued_enter_verdict pending idle)
  [ "$out" = pending ] || fail "idle + proven pending must stay a genuine swallow, got '$out'"
  out=$(fm_composer_queued_enter_verdict pending unknown)
  [ "$out" = pending ] || fail "unknown busy is not proof of a queue, got '$out'"
  pass "fm_composer_queued_enter_verdict: pending + idle/unknown stays pending"
}

test_queued_enter_verdict_does_not_convert_other_states() {
  local state out
  for state in empty pending-unproven unknown send-failed future-state; do
    out=$(fm_composer_queued_enter_verdict "$state" busy)
    [ "$out" = "$state" ] || fail "busy must not convert '$state', got '$out'"
    out=$(fm_composer_queued_enter_verdict "$state" idle)
    [ "$out" = "$state" ] || fail "idle must not convert '$state', got '$out'"
  done
  pass "fm_composer_queued_enter_verdict: only proven pending is converted"
}

test_queued_enter_verdict_busy_pending_is_empty
test_queued_enter_verdict_idle_pending_stays_pending
test_queued_enter_verdict_does_not_convert_other_states

exit_picker_screen() {
  printf '%s\n' \
    'Background work is running' \
    '❯ 1. Exit and stop tasks' \
    'The following will stop when you exit:' \
    'shell · sleep 300' \
    '  2. Move to background and exit' \
    '  3. Stay' \
    'Enter to confirm · Esc to cancel'
}

test_background_exit_picker_stays_pending_and_blocks_retry() {
  local screen out rc sink
  screen=$(exit_picker_screen)
  out=$(fm_composer_blocking_dialog "$screen"); rc=$?
  [ "$rc" -eq 0 ] || fail "the recorded picker should match"
  [ "$out" = 'Claude background-task exit picker' ] || fail "dialog name was '$out'"
  fm_composer_blocking_dialog "$(printf '%s\n' "${screen/Enter to confirm · Esc/enter to confirm · esc}")" >/dev/null \
    || fail "the lowercase footer Claude Code 2.1.358 renders should match"
  ! fm_composer_blocking_dialog "${screen/Enter to confirm/enter to confirm}" >/dev/null \
    || fail "a footer no recorded version renders must not match"
  out=$(fm_composer_blocking_dialog 'Background work is running'); rc=$?
  [ "$rc" -eq 1 ] || fail "a heading alone must not match"
  [ -z "$out" ] || fail "a miss must print nothing, got '$out'"
  out=$(fm_composer_blocking_dialog "$(printf '%s\n' 'Background work is running' 'Exit and stop tasks')"); rc=$?
  [ "$rc" -eq 1 ] || fail "two of the three strings must not match"
  out=$(fm_composer_blocking_dialog "$(printf '%s\n' "$screen" '')"); rc=$?
  [ "$rc" -eq 0 ] || fail "blank rows below the footer should still match"
  sink=$(mktemp)
  FM_COMPOSER_DIALOG_SINK=$sink
  out=$(fm_composer_classify_screen 'styled=1' "$screen")
  [ "$out" = pending ] || fail "the selected row should stay pending, got '$out'"
  [ "$(cat "$sink")" = 'Claude background-task exit picker' ] || fail "classify should note the dialog, got '$(cat "$sink")'"
  unset FM_COMPOSER_DIALOG_SINK
  rm -f "$sink"
  fm_composer_dialog_sink_prepare || fail "the dialog sink could not be prepared"
  sink=$FM_COMPOSER_DIALOG_SINK
  fm_composer_classify_screen 'styled=1' "$screen" >/dev/null
  out=$(fm_composer_blocking_dialog_noted) || fail "a prepared sink should report the noted picker"
  [ "$out" = 'Claude background-task exit picker' ] || fail "noted dialog was '$out'"
  fm_composer_dialog_sink_release
  [ ! -e "$sink" ] || fail "the release should remove a sink that prepare created"
  [ -z "${FM_COMPOSER_DIALOG_SINK:-}" ] || fail "the release should unset a sink that prepare created"
  pass "the Claude background-task exit picker stays pending and receives no confirming Enter"
}

# The picker's own text, shown the way a worker pane shows it when it prints
# this repository's diff, verification note, or a test fixture: quoted above a
# normal composer. No picker is open, so the next Enter confirms nothing.
quoted_exit_picker_screen() {
  printf '%s\n' \
    '● Here is the fixture the test uses:' \
    "+    'Background work is running' \\" \
    "+    '❯ 1. Exit and stop tasks' \\" \
    "+    'Enter to confirm · Esc to cancel'" \
    '  The selected row is "❯ 1. Exit and stop tasks" and the footer is "Enter to confirm · Esc to cancel".' \
    'Background work is running' \
    '❯ 1. Exit and stop tasks' \
    'Enter to confirm · Esc to cancel' \
    \
    '╭──────────────╮' \
    '│ > next steer │' \
    '╰──────────────╯'
}

test_dialog_heading_and_footer_must_be_the_recorded_lines() {
  local screen out rc
  screen=$(printf '%s\n' \
    'The fixture mentions Background work is running in a sentence' \
    '❯ 1. Exit and stop tasks' \
    'Enter to confirm · Esc to cancel')
  out=$(fm_composer_blocking_dialog "$screen"); rc=$?
  [ "$rc" -eq 1 ] || fail "a heading buried in a sentence must not match"
  [ -z "$out" ] || fail "a miss must print nothing, got '$out'"
  screen=$(printf '%s\n' \
    'Background work is running' \
    '❯ 1. Exit and stop tasks' \
    'Enter to confirm the deployment')
  out=$(fm_composer_blocking_dialog "$screen"); rc=$?
  [ "$rc" -eq 1 ] || fail "a last line that only starts with the confirm words must not match"
  [ -z "$out" ] || fail "a miss must print nothing, got '$out'"
  pass "a buried heading or a different last line is not the exit picker"
}

test_dialog_note_skips_the_match_when_no_sink_is_set() {
  local screen out rc before after
  screen=$(exit_picker_screen)
  unset FM_COMPOSER_DIALOG_SINK
  out=$(fm_composer_note_blocking_dialog "$screen"); rc=$?
  [ "$rc" -eq 1 ] || fail "a note without a sink should return 1, got $rc"
  [ -z "$out" ] || fail "a note without a sink should print nothing, got '$out'"
  [ -z "${FM_COMPOSER_DIALOG_SINK:-}" ] || fail "a note without a sink must not create one"
  out=$(fm_composer_classify_screen 'styled=1' "$screen")
  [ "$out" = pending ] || fail "classify without a sink should stay pending, got '$out'"
  trap 'true' RETURN
  before=$(trap -p RETURN)
  fm_composer_dialog_sink_prepare || fail "the dialog sink could not be prepared"
  fm_composer_dialog_sink_release
  after=$(trap -p RETURN)
  trap - RETURN
  [ "$before" = "$after" ] || fail "release replaced the caller RETURN trap: $after"
  pass "a dialog note without a sink skips the match, and release leaves a caller RETURN trap"
}

test_quoted_exit_picker_text_is_not_a_dialog() {
  local screen out rc sink
  screen=$(quoted_exit_picker_screen)
  out=$(fm_composer_blocking_dialog "$screen"); rc=$?
  [ "$rc" -eq 1 ] || fail "picker text quoted above a normal composer must not match"
  [ -z "$out" ] || fail "a miss must print nothing, got '$out'"
  out=$(fm_composer_blocking_dialog "$(printf '%s\n' \
    'Background work is running' \
    "+    '❯ 1. Exit and stop tasks' \\" \
    'Enter to confirm · Esc to cancel')"); rc=$?
  [ "$rc" -eq 1 ] || fail "a selected row that is not alone on its row must not match"
  out=$(fm_composer_blocking_dialog "$(printf '%s\n' \
    '❯ 1. Exit and stop tasks' \
    'Background work is running' \
    'Enter to confirm · Esc to cancel')"); rc=$?
  [ "$rc" -eq 1 ] || fail "a selected row above the heading must not match"
  fm_composer_dialog_sink_prepare || fail "the dialog sink could not be prepared"
  sink=$FM_COMPOSER_DIALOG_SINK
  out=$(fm_composer_classify_screen 'styled=1' "$screen")
  [ ! -s "$sink" ] || fail "quoted picker text must not be noted as a dialog, got '$(cat "$sink")'"
  fm_composer_dialog_sink_release
  [ "$out" = pending ] || fail "quoted picker text must keep the ordinary pending verdict, got '$out'"
  pass "picker text quoted above a normal composer is not read as a live picker"
}

test_background_exit_picker_stays_pending_and_blocks_retry
test_dialog_heading_and_footer_must_be_the_recorded_lines
test_dialog_note_skips_the_match_when_no_sink_is_set
test_quoted_exit_picker_text_is_not_a_dialog
