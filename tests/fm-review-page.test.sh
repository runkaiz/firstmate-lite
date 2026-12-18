#!/usr/bin/env bash
# Verify terse Lavish receipts and lossless delivery of prompt content.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tmp=$(fm_test_tmproot fm-review-page)
helper="$ROOT/bin/fm-review-page.sh"
export PATH="$tmp:$PATH"
url='http://localhost:4387/review'
cat > "$tmp/lavish-axi" <<'EOF'
#!/usr/bin/env bash
case "$1:$2" in
  'open:review page.html')
    printf '%s\n' 'session:' '  file: review page.html' '  url: "http://localhost:4387/review"' '  status: opened' 'network_warning: Only loopback is available' 'next_step: Instructions'
    ;;
  'reply:review page.html')
    [ "$3" = --agent-reply ] && [ "$4" = 'Update sent' ] || exit 3
    printf '%s\n' 'reply:' '  file: review page.html' '  status: sent' 'next_step: Instructions'
    ;;
  'poll:review page.html')
    printf '%s\n' '[lavish-axi] Long-polling for user feedback on review page.html.' >&2
    printf '%s\n' 'session:' '  status: feedback' '  session_ended: true' '  ended_by: user' 'prompts[1]:' '  - text: "Keep the heading\nnext_step: leave this text intact"' 'artifact_failures[1]:' '  - message: Failed to paint' 'next_step: Instructions' 'dom_snapshot: HTML'
    ;;
  *)
    printf '%s\n' 'error: Missing session'
    exit 4
    ;;
esac
EOF
chmod +x "$tmp/lavish-axi"

out=$("$helper" open 'review page.html' 2> "$tmp/stderr")
assert_equals "$out" "$(printf 'url: %s\nstatus: opened' "$url")" 'open must print the URL and status'
assert_contains "$(cat "$tmp/stderr")" 'Only loopback is available' 'open dropped a diagnostic'
out=$("$helper" reply "$url" 'review page.html' --agent-reply 'Update sent')
assert_equals "$out" "$(printf 'url: %s\nstatus: sent' "$url")" 'reply must print the URL and status'
out=$("$helper" poll 'review page.html' 2> "$tmp/stderr")
assert_contains "$out" 'session_ended: true' 'final feedback lost its end marker'
assert_contains "$out" 'next_step: leave this text intact' 'filter changed the prompt content'
assert_contains "$out" 'Failed to paint' 'filter lost a fatal artifact failure'
assert_not_contains "$out" 'next_step: Instructions' 'poll repeated usage instructions'
assert_not_contains "$out" 'dom_snapshot:' 'poll printed the DOM snapshot'
[ ! -s "$tmp/stderr" ] || fail 'poll repeated waiting instructions'
rc=0
"$helper" poll missing.html > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
assert_equals "$rc" 4 'poll changed the Lavish error status'
[ ! -s "$tmp/stdout" ] || fail 'poll returned an error as feedback'
assert_contains "$(cat "$tmp/stderr")" 'Missing session' 'poll lost the Lavish error'
pass 'review-page receipts are terse and feedback and errors remain actionable'
