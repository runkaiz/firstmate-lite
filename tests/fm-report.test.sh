#!/usr/bin/env bash
# tests/fm-report.test.sh - summary-first report reads, driven through bin/fm-report.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

REPORT="$ROOT/bin/fm-report.sh"
TMP_ROOT=$(fm_test_tmproot fm-report)
HOME_DIR="$TMP_ROOT/home"
mkdir -p "$HOME_DIR/data"
unset FM_HOME FM_DATA_OVERRIDE

write_report() {  # <task-id>: report body on stdin
  mkdir -p "$HOME_DIR/data/$1"
  cat > "$HOME_DIR/data/$1/report.md"
}

# Run fm-report for HOME_DIR, capturing OUT, ERR, and RC.
report() {
  RC=0
  FM_HOME="$HOME_DIR" "$REPORT" "$@" > "$TMP_ROOT/out" 2> "$TMP_ROOT/err" || RC=$?
  OUT=$(cat "$TMP_ROOT/out")
  ERR=$(cat "$TMP_ROOT/err")
}

ok() {
  report "$@"
  expect_code 0 "$RC" "fm-report $* ($ERR)"
}

refused() {  # <exit-code> <expected-error-text> <args...>
  local code=$1 want=$2
  shift 2
  report "$@"
  expect_code "$code" "$RC" "fm-report $*"
  assert_contains "$ERR" "$want" "fm-report $* should say why it refused"
  assert_equals "" "$OUT" "fm-report $* should print no report text"
}

# A realistic report: a short summary, then long supporting sections.
write_typical() {
  {
    printf '## Summary\n\n'
    printf 'Verdict: the fix is ready.\n'
    printf 'Decisions needed: none.\n\n'
    printf '## Evidence\n\n'
    seq 1 200 | sed 's/^/evidence line /'
    printf '\n### Timings\n\ntiming detail\n\n'
    printf '## Follow-ups\n\nfollow-up detail\n'
  } | write_report typical
}

test_default_prints_only_the_summary() {
  local total bytes
  write_typical
  ok typical
  total=$(wc -l < "$HOME_DIR/data/typical/report.md" | tr -d ' ')
  bytes=$(wc -c < "$HOME_DIR/data/typical/report.md" | tr -d ' ')
  assert_equals "## Summary

Verdict: the fix is ready.
Decisions needed: none.
[report: 4/$total lines, $bytes bytes; use --section <heading> or --full for more]" "$OUT" \
    "the default read is the summary plus one footer line"
  pass "the default read prints only the opening summary and a footer"
}

test_summary_only_report_has_no_footer() {
  printf '## Summary\n\nEverything is in the summary.\n\n' | write_report short
  ok short
  assert_equals "## Summary

Everything is in the summary." "$OUT" "a report that is all summary prints whole"
  pass "nothing is appended when nothing was left out"
}

test_summary_ends_at_level_one_heading() {
  printf '## Summary\n\nresult\n\n### Detail inside\n\nkept\n\n# Appendix\n\nleft out\n' | write_report levels
  ok levels
  assert_contains "$OUT" "### Detail inside" "a deeper heading stays in the summary"
  assert_contains "$OUT" "kept" "text under a deeper heading stays in the summary"
  assert_not_contains "$OUT" "Appendix" "a level 1 heading ends the summary"
  assert_not_contains "$OUT" "left out" "text after the summary is not printed"
  pass "the summary runs to the next level 1-2 heading"
}

test_fenced_headings_are_not_headings() {
  {
    printf '# Report\n\n'
    # shellcheck disable=SC2016 # Literal Markdown fences, not command substitution.
    printf '```markdown\n## Summary\n\nfenced decoy\n```\n\n'
    printf '## Summary\n\nreal result\n\n'
    printf '~~~~\n## Evidence\n```\nstill fenced\n~~~\n## Also fenced\n~~~~\n\n'
    printf 'after the fence\n\n'
    printf '## Evidence\n\nreal evidence\n'
  } | write_report fenced
  ok fenced
  assert_not_contains "$OUT" "fenced decoy" "a fenced Summary heading does not start the summary"
  assert_contains "$OUT" "real result" "the unfenced Summary heading starts the summary"
  assert_contains "$OUT" "still fenced" "a fenced heading does not end the summary"
  assert_contains "$OUT" "after the fence" "the summary continues after the fence closes"
  assert_not_contains "$OUT" "real evidence" "the unfenced heading ends the summary"
  ok fenced --section Evidence
  assert_equals "## Evidence

real evidence" "$OUT" "only the unfenced heading is a section"
  pass "headings inside fenced code blocks are ignored"
}

test_fallback_without_summary() {
  local bytes
  seq 1 40 | sed 's/^/line /' | write_report plain
  ok plain
  bytes=$(wc -c < "$HOME_DIR/data/plain/report.md" | tr -d ' ')
  assert_equals "$(seq 1 25 | sed 's/^/line /')
[report: 25/40 lines, $bytes bytes; use --section <heading> or --full for more]" "$OUT" \
    "a report without a Summary heading prints its first 25 lines"
  printf '### Summary\n\nwrong level\n' | write_report wrong-level
  ok wrong-level
  assert_equals "### Summary

wrong level" "$OUT" "a short report without a level 2 Summary prints whole, with no footer"
  pass "a report without a Summary heading falls back to its first lines"
}

test_section() {
  write_typical
  ok typical --section "Follow-ups"
  assert_equals "## Follow-ups

follow-up detail" "$OUT" "a section prints without a footer"
  ok typical --section "follow-ups"
  assert_contains "$OUT" "follow-up detail" "heading text matches case-insensitively"
  ok typical --section "### Timings"
  assert_equals "### Timings

timing detail" "$OUT" "a nested section ends at the next same-or-higher heading"
  ok typical --section Evidence
  assert_contains "$OUT" "evidence line 200" "a section keeps all of its own lines"
  assert_contains "$OUT" "timing detail" "a section keeps its deeper subsections"
  assert_not_contains "$OUT" "follow-up detail" "a section stops at the next same-level heading"
  pass "--section prints exactly one section"
}

test_section_refusals() {
  write_typical
  refused 1 'no section "Missing"' typical --section Missing
  assert_contains "$ERR" "## Follow-ups" "a missing section lists the report's headings"
  refused 1 'no section "# Evidence"' typical --section "# Evidence"
  printf '## Notes\n\nfirst\n\n## Notes\n\nsecond\n\n### Notes\n\nthird\n' | write_report repeated
  refused 1 'matches 3 headings' repeated --section Notes
  refused 1 'matches 2 headings' repeated --section "## Notes"
  ok repeated --section "### Notes"
  assert_equals "### Notes

third" "$OUT" "# marks pin the level of a repeated heading"
  refused 2 "--section needs a heading" typical --section
  refused 2 "--section needs a heading" typical --section "## "
  pass "a missing or ambiguous section is refused"
}

test_lines() {
  local bytes
  seq 1 40 | sed 's/^/line /' | write_report plain
  bytes=$(wc -c < "$HOME_DIR/data/plain/report.md" | tr -d ' ')
  ok plain --lines 3
  assert_equals "line 1
line 2
line 3
[report: 3/40 lines, $bytes bytes; use --section <heading> or --full for more]" "$OUT" \
    "--lines prints the first lines and a footer"
  ok plain --lines 008
  assert_contains "$OUT" "[report: 8/40 lines" "leading zeros are decimal"
  ok plain --lines 400
  assert_equals "$(seq 1 40 | sed 's/^/line /')" "$OUT" "a count past the end prints the whole report without a footer"
  refused 2 "positive integer" plain --lines 0
  refused 2 "positive integer" plain --lines -3
  refused 2 "positive integer" plain --lines 1.5
  refused 2 "positive integer" plain --lines abc
  refused 2 "positive integer" plain --lines ""
  refused 2 "--lines needs a count" plain --lines
  pass "--lines prints a validated number of leading lines"
}

test_full() {
  write_typical
  FM_HOME="$HOME_DIR" "$REPORT" typical --full > "$TMP_ROOT/full" || fail "fm-report --full failed"
  cmp -s "$TMP_ROOT/full" "$HOME_DIR/data/typical/report.md" || fail "--full must print the report byte for byte"
  refused 2 "mutually exclusive" typical --full --lines 3
  refused 2 "mutually exclusive" typical --section Evidence --full
  pass "--full prints the complete report verbatim"
}

test_missing_report() {
  mkdir -p "$HOME_DIR/data/no-report"
  refused 1 "no report for 'no-report'" no-report
  refused 1 "no report for 'never-existed'" never-existed
  : > "$HOME_DIR/data/no-report/report.md"
  refused 1 "is empty" no-report
  mkdir -p "$HOME_DIR/data/dir-report/report.md"
  refused 1 "not a regular file" dir-report
  pass "a missing, empty, or non-file report is refused"
}

test_invalid_task_ids() {
  local id
  printf '## Summary\n\noutside\n' > "$HOME_DIR/report.md"
  for id in .. . ../data/typical 'typical/../typical' /etc .hidden 'a b' 'a;b' 'a*'; do
    refused 1 "invalid task id" "$id"
    refused 1 "invalid task id" "$id" --full
  done
  refused 2 "unknown option" -typical
  refused 2 "expected a task id"
  refused 2 "expected one task id" typical other
  refused 2 "unknown option" typical --bogus
  pass "a task id cannot name another path"
}

test_symlinks_refused() {
  write_typical
  mkdir -p "$HOME_DIR/data/linked-file" "$TMP_ROOT/outside"
  printf '## Summary\n\nsecret outside the home\n' > "$TMP_ROOT/outside/report.md"
  ln -s "$TMP_ROOT/outside/report.md" "$HOME_DIR/data/linked-file/report.md"
  refused 1 "is a symlink" linked-file
  refused 1 "is a symlink" linked-file --full
  refused 1 "is a symlink" linked-file --lines 2
  refused 1 "is a symlink" linked-file --section Summary
  ln -s "$TMP_ROOT/outside" "$HOME_DIR/data/linked-dir"
  refused 1 "is a symlink" linked-dir --full
  mkdir -p "$HOME_DIR/data/dangling"
  ln -s "$TMP_ROOT/nowhere" "$HOME_DIR/data/dangling/report.md"
  refused 1 "is a symlink" dangling
  pass "a symlinked report or task directory is refused"
}

test_home_addressing() {
  write_typical
  RC=0
  ERR=$(env -u FM_HOME "$REPORT" typical 2>&1) || RC=$?
  expect_code 1 "$RC" "fm-report without FM_HOME"
  assert_contains "$ERR" "FM_HOME is not set" "a missing home is refused, not guessed"
  RC=0
  ERR=$(FM_HOME="$TMP_ROOT/absent" "$REPORT" typical 2>&1) || RC=$?
  expect_code 1 "$RC" "fm-report with a missing home"
  assert_contains "$ERR" "is not a directory" "a home that does not exist is refused"
  mkdir -p "$TMP_ROOT/elsewhere/typical"
  printf '## Summary\n\nrelocated data\n' > "$TMP_ROOT/elsewhere/typical/report.md"
  OUT=$(FM_HOME="$HOME_DIR" FM_DATA_OVERRIDE="$TMP_ROOT/elsewhere" "$REPORT" typical) || fail "relocated data read failed"
  assert_contains "$OUT" "relocated data" "FM_DATA_OVERRIDE relocates the data directory"
  OUT=$(env -u FM_HOME "$REPORT" --help) || fail "--help must not need a home"
  assert_contains "$OUT" "fm-report.sh <task-id>" "--help prints the usage"
  pass "reports are read only from the explicitly named home"
}

test_default_prints_only_the_summary
test_summary_only_report_has_no_footer
test_summary_ends_at_level_one_heading
test_fenced_headings_are_not_headings
test_fallback_without_summary
test_section
test_section_refusals
test_lines
test_full
test_missing_report
test_invalid_task_ids
test_symlinks_refused
test_home_addressing
