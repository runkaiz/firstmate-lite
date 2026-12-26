#!/usr/bin/env bash
# Behavior tests for bin/fm-hold-reason-lib.sh and the shown-field decoder in
# bin/fm-tasks-axi-lib.sh, run on a Perl that has neither JSON::PP nor File::Find.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh disable=SC1091
. "$ROOT/bin/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh disable=SC1091
. "$ROOT/bin/fm-hold-reason-lib.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
TMP_ROOT=$(fm_test_tmproot fm-hold-reason)
fm_test_minimal_perl "$TMP_ROOT/minimal-perl"

markdown_row() { printf -- '- [ ] call - Title (hold: %s) (hold-kind: captain)\n' "$1"; }
toon_table() { printf 'tasks[1]{id,hold_reason,title}:\n  call,%s,"a, \\"b\\""\ncount: 1\n' "$1"; }
toon_task() { printf 'task:\n  id: call\n  hold_reason: %s\n  body: "fm-hold-v1:YQ=="\n' "$1"; }

# Every form must agree on whether a stored reason decodes and to what.
assert_every_form() {  # <label> <stored> <shown>
  local label=$1 stored=$2 shown=$3 json value
  assert_equals "$(markdown_row "$shown")" "$(markdown_row "$stored" | fm_hold_reason_decode_stream markdown)" \
    "markdown: $label"
  assert_equals "$(toon_table "$shown")" "$(toon_table "$stored" | fm_hold_reason_decode_stream)" "table: $label"
  assert_equals "$(toon_task "$shown")" "$(toon_task "$stored" | fm_hold_reason_decode_stream toon)" "task: $label"
  case "$shown" in \"*) value=$shown ;; *) value="\"$shown\"" ;; esac
  json=$(printf '{"records":[{"id":"call","hold_reason":"%s","title":"%s"},{"hold_reason":null},{"id":"raw"}]}\n' \
    "$stored" "$stored" | fm_hold_reason_decode_stream json) || fail "json failed: $label"
  printf '%s' "$json" | jq -e --argjson value "$value" --arg stored "$stored" \
    '.records == [{id: "call", hold_reason: $value, title: $stored}, {hold_reason: null}, {id: "raw"}]' >/dev/null \
    || fail "json: $label: $json"
}

test_marked_reasons_decode() {
  local reason
  while IFS= read -r reason; do
    # printf interprets the escapes, so the table stays ASCII with exact bytes.
    # shellcheck disable=SC2059
    reason=$(printf "$reason"; printf x)
    reason=${reason%x}
    assert_every_form "$reason" "$(fm_hold_reason_encode "$reason")" "$(jq -cn --arg value "$reason" '$value')"
  done <<'REASONS'
caf\xc3\xa9 \xe2\x80\x94 \xf0\x9f\x98\x80
say "yes" or 'no' \\slash /path
first (north)\nsecond (south)\r\n\tthird\n\n
bell\x07 and escape\x1b
\xef\xbf\xbd is a real character
\xef\xb7\x8f \xef\xb7\xb0 \xef\xbf\xbd \xf4\x8f\xbf\xbd
fm-hold-v1:bm9ydGg=
REASONS
  assert_every_form 'empty payload' 'fm-hold-v1:' '""'
  pass "Unicode, quoted, multiline and parenthesized reasons decode identically in every form"
}

test_undecodable_reasons_keep_their_stored_text() {
  local stored
  # In order: invalid UTF-8, an encoded surrogate, overlong UTF-8, missing
  # padding, non-canonical bits, trailing bytes after padding, not base64, the
  # empty marker, and a marker that is not at the start.
  for stored in 'fm-hold-v1:/w==' 'fm-hold-v1:7aCA' 'fm-hold-v1:wK8=' 'fm-hold-v1:bm9ydGg' 'fm-hold-v1:Zh==' \
    'fm-hold-v1:bm9ydGg=$' 'fm-hold-v1:bm9ydGg=bm9y' 'fm-hold-v1:!!' '-' 'see fm-hold-v1:bm9ydGg='; do
    assert_every_form "$stored" "$stored" "$stored"
  done
  pass "invalid UTF-8, malformed base64, empty markers and trailing bytes keep the stored text"
}

test_noncharacter_reasons_keep_their_stored_text() {
  local plane point payload stored
  local points=(64976 65007)
  for ((plane = 0; plane <= 16; plane++)); do
    points+=("$((plane * 0x10000 + 0xfffe))" "$((plane * 0x10000 + 0xffff))")
  done
  for point in "${points[@]}"; do
    payload=$(jq -nr --argjson point "$point" '[97, $point, 98] | implode | @base64') \
      || fail "could not construct the noncharacter fixture for $point"
    stored="fm-hold-v1:$payload"
    assert_every_form "$(printf 'U+%04X' "$point")" "$stored" "$stored"
  done
  pass "Unicode noncharacters keep the stored reason in every form"
}

test_streams_pass_other_bytes_through() {
  local format
  printf 'note \xff caf\xc3\xa9\r\n- [ ] a - T \xfe (hold: plain) end\n  hold_reason: fm-hold-v1:YQ==\nno newline \xff' \
    > "$TMP_ROOT/bytes"
  for format in markdown toon; do
    fm_hold_reason_decode_stream "$format" < "$TMP_ROOT/bytes" > "$TMP_ROOT/bytes.out" || fail "$format rejected raw bytes"
    cmp -s "$TMP_ROOT/bytes" "$TMP_ROOT/bytes.out" || fail "$format changed bytes outside a hold reason"
  done
  printf 'tasks[1]{id,hold_reason}:\n  \xff,fm-hold-v1:YQ==' | fm_hold_reason_decode_stream > "$TMP_ROOT/bytes.out"
  printf 'tasks[1]{id,hold_reason}:\n  \xff,"a"' > "$TMP_ROOT/bytes"
  cmp -s "$TMP_ROOT/bytes" "$TMP_ROOT/bytes.out" || fail "a decoded row changed its neighboring bytes"
  if printf '' | fm_hold_reason_decode_stream json; then fail "an empty snapshot decoded successfully"; fi
  pass "bytes outside a hold reason, including invalid UTF-8, pass through unchanged"
}

# A manual home does not require Python, so its listing must not start it.
test_manual_markdown_needs_no_python() {
  local bin="$TMP_ROOT/manual-bin" out
  mkdir -p "$bin"
  ln -s "$(command -v perl)" "$bin/perl"
  out=$(markdown_row 'fm-hold-v1:Y2Fmw6k=' | PATH="$bin" fm_hold_reason_decode_stream markdown) \
    || fail "the manual decoder needed more than perl"
  assert_equals "$(markdown_row '"café"')" "$out" "the manual decoder lost the reason"
  printf -- '- [ ] call - \xff (hold:\xc2\xa0\xe2\x80\x83fm-hold-v1:YQ==) \xfe\n* other (hold:\xe3\x80\x80fm-hold-v1:Yg==)' \
    | PATH="$bin" fm_hold_reason_decode_stream markdown > "$TMP_ROOT/manual.got" \
    || fail "the manual decoder rejected Unicode whitespace"
  printf -- '- [ ] call - \xff (hold:\xc2\xa0\xe2\x80\x83"a") \xfe\n* other (hold:\xe3\x80\x80"b")' \
    > "$TMP_ROOT/manual.want"
  cmp -s "$TMP_ROOT/manual.want" "$TMP_ROOT/manual.got" || fail "the manual decoder changed neighboring bytes or missed a reason"
  pass "hand-kept Markdown decodes with only perl on PATH"
}

test_unknown_format_uses_toon() {
  assert_equals "$(toon_table '"a"')" "$(toon_table 'fm-hold-v1:YQ==' | fm_hold_reason_decode_stream old-format)" \
    "an unrecognized format must decode a TOON table"
  assert_equals "$(toon_task '"a"')" "$(toon_task 'fm-hold-v1:YQ==' | fm_hold_reason_decode_stream old-format)" \
    "an unrecognized format must decode a TOON task"
  pass "unrecognized format names keep the TOON fallback"
}

test_shown_strings_decode_to_exact_bytes() {
  local bad
  printf '%s' '"caf\u00e9 \ud83d\ude00 \"q\" \\ (x)\nnext\n"' | fm_queue_json_string_decode > "$TMP_ROOT/shown" \
    || fail "a valid shown string was refused"
  printf 'caf\xc3\xa9 \xf0\x9f\x98\x80 "q" \\ (x)\nnext\n' > "$TMP_ROOT/shown.want"
  cmp -s "$TMP_ROOT/shown.want" "$TMP_ROOT/shown" || fail "a shown string lost bytes"
  for bad in '"\xff"' '"\\ud800"' '"a" b' '"a' '{}' ''; do
    # shellcheck disable=SC2059
    if printf "$bad" | fm_queue_json_string_decode > "$TMP_ROOT/shown" 2>/dev/null; then
      fail "a malformed shown string decoded: $bad"
    fi
    [ ! -s "$TMP_ROOT/shown" ] || fail "a malformed shown string produced output: $bad"
  done
  pass "shown strings decode to exact UTF-8 bytes and malformed ones are refused"
}

test_marked_reasons_decode
test_undecodable_reasons_keep_their_stored_text
test_noncharacter_reasons_keep_their_stored_text
test_streams_pass_other_bytes_through
test_manual_markdown_needs_no_python
test_unknown_format_uses_toon
test_shown_strings_decode_to_exact_bytes
